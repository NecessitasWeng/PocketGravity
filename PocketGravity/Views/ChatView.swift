import SwiftUI
import UIKit
import Combine

struct ChatView: View {
    @ObservedObject var engine: AgentEngine

    @State private var inputText = ""
    @State private var composerHeight: CGFloat = 38
    @State private var pendingAttachments: [MessageAttachment] = []
    @State private var showSessionDrawer = false
    @State private var showPhotoPicker = false
    @State private var showWorkspaceSheet = false
    @State private var isPlanExpanded = true
    @State private var lastAutoScrollTime: TimeInterval = 0

    // Windowed rendering for smooth scrolling on long threads (iOS 15 / older iPhones)
    @State private var visibleWindowCount: Int = 30

    // Needs-You inline reply states
    @State private var showApprovalReplyField = false
    @State private var approvalReplyText = ""
    @State private var questionReplyText = ""

    var body: some View {
        let visibleMessages = engine.activeSession.messages.filter { $0.role == .user || $0.role == .assistant }
        let hiddenCount = max(0, visibleMessages.count - visibleWindowCount)
        let displayedMessages = hiddenCount > 0 ? Array(visibleMessages.suffix(visibleWindowCount)) : visibleMessages

        NavigationView {
            VStack(spacing: 0) {
                // Live Focus + Elapsed Timer + Plan Checklist Header
                if engine.isRunning || !engine.activeSession.planSteps.isEmpty {
                    liveStatusBar
                }

                // Error Banner
                if let err = engine.bannerError, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(PGTheme.accentAmber)
                        Text(err)
                            .font(.caption)
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(3)
                        Spacer()
                        if !engine.isRunning && !visibleMessages.isEmpty {
                            Button(action: {
                                engine.retryLastOperation()
                            }) {
                                Text("重试")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(PGTheme.accentIndigo.opacity(0.2))
                                    .foregroundColor(PGTheme.accentIndigo)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                        Button(action: { engine.bannerError = nil }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(PGTheme.secondaryText)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(PGTheme.accentRose.opacity(0.14))
                }

                // Main Message Feed
                ScrollViewReader { proxy in
                    ScrollView {
                        if visibleMessages.isEmpty {
                            emptyHeroView
                                .padding(.top, 26)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 16)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                if hiddenCount > 0 {
                                    HStack {
                                        Spacer()
                                        Button(action: {
                                            withAnimation(.easeOut(duration: 0.18)) {
                                                visibleWindowCount += 40
                                            }
                                        }) {
                                            HStack(spacing: 5) {
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .font(.system(size: 11))
                                                Text("加载更早消息（还有 \(hiddenCount) 条）")
                                                    .font(.system(size: 12, weight: .medium))
                                            }
                                            .foregroundColor(PGTheme.secondaryText)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(PGTheme.elevatedSurface)
                                            .cornerRadius(999)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 999)
                                                    .stroke(PGTheme.subtleBorder, lineWidth: 1)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        Spacer()
                                    }
                                    .padding(.bottom, 2)
                                }

                                ForEach(displayedMessages) { msg in
                                    MessageRowView(
                                        message: msg,
                                        isLastAssistant: msg.id == visibleMessages.last?.id && msg.role == .assistant && !engine.isRunning,
                                        onRegenerate: { engine.regenerateLastResponse() },
                                        onFork: { engine.forkSession(fromMessageID: msg.id) }
                                    )
                                    .equatable()
                                    .id(msg.id)
                                }
                                Color.clear.frame(height: 10).id("BOTTOM_ANCHOR")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                    }
                    .background(PGTheme.canvasBackground)
                    .onTapGesture {
                        dismissKeyboard()
                    }
                    .onChange(of: engine.activeSessionID) { _ in
                        visibleWindowCount = 30
                    }
                    .onChange(of: visibleMessages.count) { _ in
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                        }
                    }
                    .onChange(of: visibleMessages.last?.content) { _ in
                        if engine.isRunning {
                            let now = ProcessInfo.processInfo.systemUptime
                            if now - lastAutoScrollTime >= 0.14 {
                                lastAutoScrollTime = now
                                proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                            }
                        }
                    }
                }

                // Needs-You Interactive Cards (Approval Gate & Agent Question)
                if let approval = engine.pendingApproval {
                    approvalBar(approval)
                } else if let question = engine.pendingQuestion {
                    questionBar(question)
                }

                // Floating Frosted Bottom Composer
                composerBar
            }
            .background(PGTheme.canvasBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: engine.pendingApproval?.id) { _ in
                showApprovalReplyField = false
                approvalReplyText = ""
            }
            .onChange(of: engine.pendingQuestion?.id) { _ in
                questionReplyText = ""
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { showSessionDrawer = true }) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 16, weight: .semibold))
                    }
                }

                ToolbarItem(placement: .principal) {
                    Menu {
                        Section(header: Text("运行模式")) {
                            ForEach(AgentMode.allCases) { mode in
                                Button(action: { engine.setActiveMode(mode) }) {
                                    Label(mode.displayName, systemImage: engine.activeSession.mode == mode ? "checkmark" : mode.iconName)
                                }
                            }
                        }

                        Section(header: Text("思考程度 (Reasoning)")) {
                            ForEach(ReasoningEffort.allCases) { effort in
                                Button(action: { engine.setActiveReasoningEffort(effort) }) {
                                    Label(effort.displayName, systemImage: engine.activeProfile.reasoningEffort == effort ? "checkmark" : "brain")
                                }
                            }
                        }

                        Section(header: Text("切换模型配置")) {
                            ForEach(engine.profiles) { profile in
                                Button(action: { engine.selectProfile(profile.id) }) {
                                    Label("\(profile.name) · \(profile.model)", systemImage: profile.id == engine.activeProfile.id ? "checkmark" : "cpu")
                                }
                            }
                        }

                        Section(header: Text("切换工作区")) {
                            ForEach(engine.workspaces, id: \.self) { ws in
                                Button(action: { engine.switchWorkspace(to: ws) }) {
                                    Label(ws, systemImage: ws == engine.activeWorkspaceName ? "checkmark" : "folder")
                                }
                            }
                        }

                        if !engine.isRunning && engine.canCompactSession {
                            Section(header: Text("上下文管理")) {
                                Button(action: { engine.compactCurrentSession() }) {
                                    let usageSuffix = engine.lastContextUsagePercent > 0 ? " (约 \(engine.lastContextUsagePercent)%)" : ""
                                    Label("压缩历史上下文 (/compact)\(usageSuffix)", systemImage: "arrow.down.right.and.arrow.up.left")
                                }
                            }
                        }
                    } label: {
                        VStack(spacing: 1) {
                            HStack(spacing: 5) {
                                Image(systemName: engine.activeSession.mode.iconName)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(PGTheme.accentCyan)
                                Text(engine.activeProfile.model)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(PGTheme.primaryText)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(PGTheme.secondaryText)
                            }
                            let effortTag = engine.activeProfile.reasoningEffort == .off ? "" : " · 思考:\(engine.activeProfile.reasoningEffort.shortLabel)"
                            Text("\(engine.activeSession.mode.displayName)\(effortTag) · \(engine.activeWorkspaceName)")
                                .font(.system(size: 10))
                                .foregroundColor(PGTheme.secondaryText)
                        }
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { engine.createNewSession() }) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 16, weight: .medium))
                    }
                }
            }
            .sheet(isPresented: $showSessionDrawer) {
                SessionDrawerView(engine: engine)
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoPickerView { attachment in
                    pendingAttachments.append(attachment)
                }
            }
            .sheet(isPresented: $showWorkspaceSheet) {
                WorkspaceQuickSheet(engine: engine)
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Live Focus & Plan Bar

    private var liveStatusBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if engine.isRunning {
                    ProgressView()
                        .scaleEffect(0.78)
                    if engine.currentStepIndex > 0 {
                        Text("步 \(engine.currentStepIndex)/\(engine.settings.maxAgentSteps)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(PGTheme.accentIndigo.opacity(0.18))
                            .foregroundColor(PGTheme.accentIndigo)
                            .cornerRadius(4)
                    }
                    Text(engine.liveFocusText.isEmpty ? "Agent 思考中..." : engine.liveFocusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(PGTheme.accentCyan)
                        .lineLimit(1)
                } else {
                    Image(systemName: "checklist")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PGTheme.accentIndigo)
                    Text("任务执行计划")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PGTheme.primaryText)
                }

                Spacer()

                if engine.isRunning, let started = engine.activeRunStartedAt {
                    ThinkingElapsedBadge(startedAt: started)
                }

                if !engine.activeSession.planSteps.isEmpty {
                    let doneCount = engine.activeSession.planSteps.filter { $0.status == .done }.count
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isPlanExpanded.toggle()
                        }
                    }) {
                        HStack(spacing: 4) {
                            Text("\(doneCount)/\(engine.activeSession.planSteps.count)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            Image(systemName: isPlanExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10))
                        }
                        .foregroundColor(PGTheme.secondaryText)
                    }
                }
            }

            if isPlanExpanded && !engine.activeSession.planSteps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(engine.activeSession.planSteps) { step in
                        HStack(spacing: 7) {
                            planStatusIcon(step.status)
                                .font(.system(size: 12))
                            Text(step.title)
                                .font(.system(size: 12))
                                .foregroundColor(step.status == .done ? PGTheme.secondaryText : PGTheme.primaryText)
                                .strikethrough(step.status == .done)
                            Spacer()
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(PGTheme.cardBackground)
        .overlay(
            Rectangle()
                .fill(PGTheme.subtleBorder)
                .frame(height: 1),
            alignment: .bottom
        )
    }

    @ViewBuilder
    private func planStatusIcon(_ status: PlanStepStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle").foregroundColor(PGTheme.secondaryText)
        case .inProgress:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundColor(PGTheme.accentCyan)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundColor(PGTheme.accentEmerald)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundColor(PGTheme.accentRose)
        }
    }

    // MARK: - Empty Hero State

    private var emptyHeroView: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(PGTheme.brandGradient)
                    .opacity(0.15)
                    .frame(width: 68, height: 68)
                Image(systemName: "sparkles")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(PGTheme.brandGradient)
            }

            VStack(spacing: 6) {
                Text("PocketGravity Workbench")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(PGTheme.primaryText)
                Text("iOS 15 自主 Agent 工作台 · 红绿 Diff 审阅 · 排队引导 · 分支探索 · SKILL.md 技能引擎")
                    .font(.caption)
                    .foregroundColor(PGTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }

            let enabledSkillsCount = engine.skills.filter { $0.isEnabled }.count
            HStack(spacing: 8) {
                statusPill(icon: "key.fill", text: engine.activeProfile.authMode.shortBadge, color: PGTheme.accentIndigo)
                statusPill(icon: "puzzlepiece.extension.fill", text: "\(enabledSkillsCount) 技能", color: PGTheme.accentCyan)
                statusPill(icon: "folder.fill", text: engine.activeWorkspaceName, color: PGTheme.accentEmerald)
            }

            VStack(spacing: 10) {
                quickPromptCard(
                    icon: "globe",
                    title: "深度联网调研并保存报告",
                    prompt: "请联网搜索最近一周 AI Agent 领域最值得关注的 3 个新进展，分别抓取正文核验后，在工作区写一份结构化的 report.md 报告并总结给我。"
                )
                quickPromptCard(
                    icon: "chart.bar.xaxis",
                    title: "JS 精确运算 + HTML 可视化看板",
                    prompt: "帮我用 JavaScript 沙盒计算：每月定投 3000 元、年化 8%、坚持 15 年的复利增长曲线，并生成一个美观的手机端单文件 HTML 图表保存到工作区 compound.html。"
                )
                quickPromptCard(
                    icon: "puzzlepiece.extension",
                    title: "检视当前已接入的 Skills 与工作区",
                    prompt: "请列出当前工作区的所有文件，并说明你现在接入了哪些可用 Skills 以及各自能帮我做什么。"
                )
            }
            .padding(.top, 4)
        }
    }

    private func statusPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundColor(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.12))
        .cornerRadius(999)
    }

    private func quickPromptCard(icon: String, title: String, prompt: String) -> some View {
        Button(action: {
            engine.sendUserMessage(text: prompt)
        }) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                    .foregroundColor(PGTheme.accentCyan)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(PGTheme.primaryText)
                    Text(prompt)
                        .font(.caption)
                        .foregroundColor(PGTheme.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundColor(PGTheme.secondaryText)
            }
            .padding(12)
            .background(PGTheme.cardBackground)
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(PGTheme.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Needs-You: Tool Approval Gate (with Diff Preview + Reply Instead)

    private func approvalBar(_ approval: PendingToolApproval) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(PGTheme.accentAmber)
                Text("待确认：\(approval.displayTitle)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(PGTheme.primaryText)
                    .lineLimit(1)
                Spacer()
                Text(approval.toolName)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(PGTheme.accentAmber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PGTheme.accentAmber.opacity(0.14))
                    .cornerRadius(5)
            }

            if let diff = approval.diffPreview, !diff.isEmpty {
                DiffPreviewView(diffText: diff, summary: approval.diffSummary, maxHeight: 155)
            } else {
                ScrollView {
                    Text(approval.argumentsPretty)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(PGTheme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90)
                .padding(8)
                .background(PGTheme.elevatedSurface)
                .cornerRadius(8)
            }

            if showApprovalReplyField {
                HStack(spacing: 8) {
                    TextField("告诉 Agent 改为怎么处理...", text: $approvalReplyText)
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(PGTheme.elevatedSurface)
                        .cornerRadius(8)

                    Button(action: {
                        let feedback = approvalReplyText
                        approvalReplyText = ""
                        showApprovalReplyField = false
                        dismissKeyboard()
                        engine.resolveToolApproval(approved: false, customFeedback: feedback)
                    }) {
                        Text("发送")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(PGTheme.accentIndigo)
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                    .disabled(approvalReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            HStack(spacing: 8) {
                Button(action: {
                    engine.resolveToolApproval(approved: false)
                }) {
                    Text("拒绝")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(PGTheme.accentRose.opacity(0.15))
                        .foregroundColor(PGTheme.accentRose)
                        .cornerRadius(9)
                }

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showApprovalReplyField.toggle()
                    }
                }) {
                    Text(showApprovalReplyField ? "收起" : "改口回复")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(PGTheme.elevatedSurface)
                        .foregroundColor(PGTheme.primaryText)
                        .cornerRadius(9)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(PGTheme.subtleBorder, lineWidth: 1)
                        )
                }

                Button(action: {
                    engine.resolveToolApproval(approved: true)
                }) {
                    Text("允许执行")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(PGTheme.accentEmerald)
                        .foregroundColor(.white)
                        .cornerRadius(9)
                }
            }
        }
        .padding(12)
        .background(PGTheme.cardBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(PGTheme.accentAmber.opacity(0.45), lineWidth: 1.2)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    // MARK: - Needs-You: Interactive Agent Question Card (ask_user)

    private func questionBar(_ question: PendingAgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(PGTheme.accentAmber)
                Text("Agent 向你提问")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.accentAmber)
                Spacer()
                Button(action: {
                    engine.answerPendingQuestion("跳过此问题，请你按最佳默认方案继续")
                }) {
                    Text("跳过")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(PGTheme.secondaryText)
                }
                .buttonStyle(.plain)
            }

            Text(question.question)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(PGTheme.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            if !question.options.isEmpty {
                VStack(spacing: 6) {
                    ForEach(question.options, id: \.self) { opt in
                        Button(action: {
                            questionReplyText = ""
                            dismissKeyboard()
                            engine.answerPendingQuestion(opt)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(PGTheme.accentCyan)
                                Text(opt)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(PGTheme.primaryText)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(PGTheme.elevatedSurface)
                            .cornerRadius(9)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(PGTheme.subtleBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("或输入自定义回答...", text: $questionReplyText)
                    .font(.system(size: 13.5))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(PGTheme.elevatedSurface)
                    .cornerRadius(9)

                Button(action: {
                    let answer = questionReplyText
                    questionReplyText = ""
                    dismissKeyboard()
                    engine.answerPendingQuestion(answer)
                }) {
                    Text("回复")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(PGTheme.accentIndigo)
                        .foregroundColor(.white)
                        .cornerRadius(9)
                }
                .disabled(questionReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(PGTheme.cardBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(PGTheme.accentAmber.opacity(0.45), lineWidth: 1.2)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    // MARK: - Floating Frosted Desktop-Grade Composer

    private var composerBar: some View {
        let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty

        return VStack(spacing: 6) {
            // Queued Follow-Up Strip
            if !engine.queuedPrompts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "list.bullet.indent")
                                .font(.system(size: 10, weight: .bold))
                            Text("待发队列 (\(engine.queuedPrompts.count))")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundColor(PGTheme.accentCyan)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(PGTheme.accentCyan.opacity(0.14))
                        .cornerRadius(999)

                        ForEach(engine.queuedPrompts) { item in
                            HStack(spacing: 5) {
                                Text(item.text.isEmpty ? "[图片]" : item.text)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(PGTheme.primaryText)
                                    .lineLimit(1)
                                    .frame(maxWidth: 150, alignment: .leading)
                                Button(action: {
                                    engine.removeQueuedFollowUp(item.id)
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(PGTheme.secondaryText)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(PGTheme.elevatedSurface)
                            .cornerRadius(999)
                            .overlay(
                                RoundedRectangle(cornerRadius: 999)
                                    .stroke(PGTheme.subtleBorder, lineWidth: 1)
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            // Main Frosted Floating Card
            VStack(spacing: 6) {
                // Pending Image Attachment Thumbnails
                if !pendingAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(pendingAttachments) { att in
                                ZStack(alignment: .topTrailing) {
                                    if let uiImg = AttachmentStore.shared.cachedImage(for: att) {
                                        Image(uiImage: uiImg)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 52, height: 52)
                                            .clipped()
                                            .cornerRadius(8)
                                    }
                                    Button(action: {
                                        pendingAttachments.removeAll { $0.id == att.id }
                                    }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 15))
                                            .foregroundColor(.white)
                                            .background(Circle().fill(Color.black.opacity(0.65)))
                                    }
                                    .offset(x: 5, y: -5)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                    }
                }

                // Input Row (ALWAYS unlocked — supports Queue & Steer while running)
                HStack(alignment: .bottom, spacing: 8) {
                    ZStack(alignment: .topLeading) {
                        if inputText.isEmpty {
                            Text(engine.isRunning
                                 ? "运行中可继续输入：点「排队」或「引导」..."
                                 : (engine.activeSession.mode == .agent ? "下达任务给 Agent（可联网/读技能/写文件）..." : "输入消息..."))
                                .font(.system(size: 15))
                                .foregroundColor(PGTheme.secondaryText.opacity(0.65))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                        GrowingTextView(text: $inputText, calculatedHeight: $composerHeight)
                            .frame(height: composerHeight)
                    }
                    .padding(.horizontal, 4)

                    if engine.isRunning {
                        if canSend {
                            HStack(spacing: 5) {
                                Button(action: enqueueDraft) {
                                    Text("排队")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(PGTheme.accentCyan)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 7)
                                        .background(PGTheme.accentCyan.opacity(0.15))
                                        .cornerRadius(9)
                                }
                                .buttonStyle(.plain)

                                Button(action: steerDraft) {
                                    Text("引导")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 7)
                                        .background(PGTheme.accentIndigo)
                                        .cornerRadius(9)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.bottom, 3)
                        }

                        Button(action: { engine.stopGenerating() }) {
                            Image(systemName: "stop.circle.fill")
                                .font(.system(size: 30))
                                .foregroundColor(PGTheme.accentRose)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: sendMessage) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 31))
                                .foregroundStyle(canSend ? AnyShapeStyle(PGTheme.brandGradient) : AnyShapeStyle(PGTheme.secondaryText.opacity(0.38)))
                        }
                        .disabled(!canSend)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)

                // Compact Workbench Utility Row inside Composer
                HStack(spacing: 8) {
                    // Photo Picker
                    Button(action: { showPhotoPicker = true }) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(PGTheme.secondaryText)
                            .frame(width: 28, height: 26)
                            .background(PGTheme.elevatedSurface.opacity(0.85))
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)

                    // In-Thread Workspace Quick Drawer
                    Button(action: { showWorkspaceSheet = true }) {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 12, weight: .semibold))
                            Text(engine.currentWorkspaceFiles.isEmpty ? "工作区" : "\(engine.currentWorkspaceFiles.count)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                        .foregroundColor(PGTheme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(PGTheme.elevatedSurface.opacity(0.85))
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)

                    // Auto / Ask Approval Policy Pill
                    Button(action: {
                        engine.settings.approvalPolicy = engine.settings.approvalPolicy == .autoExecute ? .askBeforeMutate : .autoExecute
                        engine.saveSettings()
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: engine.settings.approvalPolicy == .autoExecute ? "bolt.fill" : "shield.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(engine.settings.approvalPolicy.shortLabel)
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundColor(engine.settings.approvalPolicy == .autoExecute ? PGTheme.accentCyan : PGTheme.accentAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            (engine.settings.approvalPolicy == .autoExecute ? PGTheme.accentCyan : PGTheme.accentAmber).opacity(0.13)
                        )
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)

                    // Active Reasoning Effort Badge
                    if engine.activeProfile.reasoningEffort != .off {
                        HStack(spacing: 3) {
                            Image(systemName: "brain")
                                .font(.system(size: 9.5))
                            Text(engine.activeProfile.reasoningEffort.shortLabel)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        }
                        .foregroundColor(PGTheme.accentIndigo)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(PGTheme.accentIndigo.opacity(0.13))
                        .cornerRadius(7)
                    }

                    Spacer()

                    // Context Usage Pill (tap to /compact when eligible)
                    if engine.lastContextUsagePercent > 0 || engine.canCompactSession {
                        let pct = engine.lastContextUsagePercent
                        let pctColor: Color = pct >= 85 ? PGTheme.accentRose : (pct >= 70 ? PGTheme.accentAmber : PGTheme.secondaryText)
                        Button(action: {
                            if !engine.isRunning && engine.canCompactSession {
                                engine.compactCurrentSession()
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(pct > 0 ? "\(pct)%" : "压缩")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            }
                            .foregroundColor(pctColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(pct >= 70 ? pctColor.opacity(0.14) : PGTheme.elevatedSurface.opacity(0.85))
                            .cornerRadius(7)
                        }
                        .disabled(engine.isRunning || !engine.canCompactSession)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(PGTheme.cardBackground.opacity(0.82))
            )
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(PGTheme.subtleBorder, lineWidth: 1)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .padding(.top, 4)
        .background(PGTheme.canvasBackground)
    }

    private func sendMessage() {
        let text = inputText
        let atts = pendingAttachments
        inputText = ""
        composerHeight = 38
        pendingAttachments = []
        dismissKeyboard()
        engine.sendUserMessage(text: text, attachments: atts)
    }

    private func enqueueDraft() {
        let text = inputText
        let atts = pendingAttachments
        inputText = ""
        composerHeight = 38
        pendingAttachments = []
        engine.enqueueFollowUp(text: text, attachments: atts)
    }

    private func steerDraft() {
        let text = inputText
        let atts = pendingAttachments
        inputText = ""
        composerHeight = 38
        pendingAttachments = []
        dismissKeyboard()
        engine.steerRunningTurn(text: text, attachments: atts)
    }
}

// MARK: - Isolated Elapsed Thinking Timer (Zero Parent Redraws)

private struct ThinkingElapsedBadge: View {
    let startedAt: Date
    @State private var now: Date = Date()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Text(formattedElapsed)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundColor(PGTheme.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(PGTheme.elevatedSurface)
            .cornerRadius(5)
            .onReceive(timer) { tick in
                now = tick
            }
    }

    private var formattedElapsed: String {
        let secs = max(0, Int(now.timeIntervalSince(startedAt)))
        if secs < 60 {
            return "\(secs)s"
        }
        return String(format: "%dm%02ds", secs / 60, secs % 60)
    }
}

// MARK: - Message Row View

private struct MessageRowView: View, Equatable {
    let message: ChatMessage
    let isLastAssistant: Bool
    let onRegenerate: () -> Void
    let onFork: () -> Void

    @State private var showReasoning = false
    @State private var copied = false

    static func == (lhs: MessageRowView, rhs: MessageRowView) -> Bool {
        lhs.message == rhs.message && lhs.isLastAssistant == rhs.isLastAssistant
    }

    var body: some View {
        if message.role == .user {
            userBubble
        } else {
            assistantCard
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { att in
                            if let uiImg = AttachmentStore.shared.cachedImage(for: att) {
                                Image(uiImage: uiImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 110, height: 110)
                                    .clipped()
                                    .cornerRadius(10)
                            }
                        }
                    }
                }
                if !message.content.isEmpty {
                    Text(message.content)
                        .font(.body)
                        .foregroundColor(PGTheme.userBubbleText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PGTheme.userBubbleBackground)
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(PGTheme.subtleBorder, lineWidth: 1)
                        )
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var assistantCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Editorial Header
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(PGTheme.brandGradient)
                Text("PocketGravity")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                if message.isStreaming {
                    ProgressView().scaleEffect(0.62)
                }
                Spacer()
            }

            // Reasoning / Thinking Accordion
            if !message.reasoning.isEmpty {
                DisclosureGroup(isExpanded: $showReasoning) {
                    Text(message.reasoning)
                        .font(.system(size: 12.5))
                        .foregroundColor(PGTheme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                        .textSelection(.enabled)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain")
                            .font(.system(size: 12))
                            .foregroundColor(PGTheme.accentIndigo)
                        Text("思考过程 (\(message.reasoning.count) 字)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(PGTheme.secondaryText)
                    }
                }
                .padding(10)
                .background(PGTheme.elevatedSurface)
                .cornerRadius(10)
            }

            // Collapsed Turn Tool Summary Group (Auto-expands while running, collapses on finish)
            if !message.toolCalls.isEmpty {
                TurnToolsGroupView(toolCalls: message.toolCalls)
            }

            // Rendered Markdown Content
            if !message.content.isEmpty {
                MarkdownRendererView(text: message.content, isStreaming: message.isStreaming)
            } else if message.isStreaming && message.toolCalls.isEmpty && message.reasoning.isEmpty {
                Text("正在等待模型响应...")
                    .font(.caption)
                    .foregroundColor(PGTheme.secondaryText)
            }

            // Action Footer (Copy · Branch/Fork · Regenerate)
            if !message.isStreaming && !message.content.isEmpty {
                HStack(spacing: 16) {
                    Button(action: {
                        UIPasteboard.general.string = message.content
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? "已复制" : "复制")
                        }
                        .font(.caption)
                        .foregroundColor(copied ? PGTheme.accentEmerald : PGTheme.secondaryText)
                    }
                    .buttonStyle(.plain)

                    Button(action: onFork) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.branch")
                            Text("分支")
                        }
                        .font(.caption)
                        .foregroundColor(PGTheme.secondaryText)
                    }
                    .buttonStyle(.plain)

                    if isLastAssistant {
                        Button(action: onRegenerate) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                Text("重新生成")
                            }
                            .font(.caption)
                            .foregroundColor(PGTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(13)
        .background(PGTheme.cardBackground)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(PGTheme.subtleBorder, lineWidth: 1)
        )
    }
}

// MARK: - Collapsed Turn Tools Summary Group

private struct TurnToolsGroupView: View {
    let toolCalls: [ToolCallRecord]
    @State private var userExpanded: Bool = false

    private var hasActiveTool: Bool {
        toolCalls.contains { $0.status == .running || $0.status == .awaitingApproval }
    }

    private var isExpanded: Bool {
        userExpanded || hasActiveTool
    }

    private var hasFailure: Bool {
        toolCalls.contains { $0.status == .failed || $0.status == .rejected || $0.isError }
    }

    private var summaryDiffBadge: String? {
        let summaries = toolCalls.compactMap { $0.diffSummary }
        guard !summaries.isEmpty else { return nil }
        if summaries.count == 1 { return summaries[0] }
        return "\(summaries.count) 处变更"
    }

    private var totalDurationText: String? {
        let total = toolCalls.reduce(0.0) { acc, item in
            guard let end = item.finishedAt else { return acc }
            return acc + max(0, end.timeIntervalSince(item.startedAt))
        }
        guard total > 0 else { return nil }
        if total < 1.0 {
            return String(format: "%.0fms", total * 1000)
        }
        return String(format: "%.1fs", total)
    }

    private var summaryHeadline: String {
        if let active = toolCalls.last(where: { $0.status == .running || $0.status == .awaitingApproval }) {
            return "正在\(active.displayTitle)..."
        }
        if toolCalls.count == 1, let first = toolCalls.first {
            return first.displayTitle
        }
        return "执行了 \(toolCalls.count) 个工具"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.18)) {
                    userExpanded.toggle()
                }
            }) {
                HStack(spacing: 7) {
                    if hasActiveTool {
                        ProgressView().scaleEffect(0.62)
                    } else if hasFailure {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(PGTheme.accentRose)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(PGTheme.accentEmerald)
                    }

                    Text(summaryHeadline)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PGTheme.primaryText)
                        .lineLimit(1)

                    if let diffBadge = summaryDiffBadge {
                        Text(diffBadge)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(PGTheme.accentEmerald)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(PGTheme.accentEmerald.opacity(0.13))
                            .cornerRadius(4)
                    }

                    Spacer()

                    if let dur = totalDurationText {
                        Text(dur)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(PGTheme.secondaryText)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(PGTheme.secondaryText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(PGTheme.elevatedSurface)
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(PGTheme.subtleBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(spacing: 6) {
                    ForEach(toolCalls) { tc in
                        ToolCallCardView(record: tc)
                    }
                }
                .padding(.leading, 4)
            }
        }
    }
}

// MARK: - Tool Call Accordion Card (with Inline Diff Preview)

private struct ToolCallCardView: View {
    let record: ToolCallRecord
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expanded.toggle()
                }
            }) {
                HStack(spacing: 8) {
                    Image(systemName: record.iconName)
                        .font(.system(size: 13))
                        .foregroundColor(statusColor)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(record.displayTitle)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(PGTheme.primaryText)
                            if let summary = record.diffSummary {
                                Text(summary)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(PGTheme.accentEmerald)
                            }
                        }
                        Text(record.toolName)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(PGTheme.secondaryText)
                    }

                    Spacer()

                    if let dur = record.durationText {
                        Text(dur)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(PGTheme.secondaryText)
                    }

                    statusBadge

                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(PGTheme.secondaryText)
                }
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let diff = record.diffPreview, !diff.isEmpty {
                        DiffPreviewView(diffText: diff, summary: record.diffSummary, maxHeight: 170)
                    }

                    Text("参数")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PGTheme.secondaryText)
                    Text(AgentToolRegistry.shared.prettyJSON(record.argumentsJSON))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(PGTheme.primaryText)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PGTheme.canvasBackground)
                        .cornerRadius(6)

                    if !record.output.isEmpty {
                        Text("返回结果")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(PGTheme.secondaryText)
                        ScrollView {
                            Text(String(record.output.prefix(2500)))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(record.isError ? PGTheme.accentRose : PGTheme.primaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        .padding(8)
                        .background(PGTheme.canvasBackground)
                        .cornerRadius(6)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(10)
        .background(PGTheme.elevatedSurface)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(statusColor.opacity(0.28), lineWidth: 1)
        )
    }

    private var statusColor: Color {
        switch record.status {
        case .running: return PGTheme.accentCyan
        case .awaitingApproval: return PGTheme.accentAmber
        case .completed: return PGTheme.accentEmerald
        case .failed, .rejected: return PGTheme.accentRose
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch record.status {
        case .running:
            ProgressView().scaleEffect(0.65)
        case .awaitingApproval:
            Text("待确认")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(PGTheme.accentAmber)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(PGTheme.accentEmerald)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(PGTheme.accentRose)
        case .rejected:
            Text("已拒绝")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(PGTheme.accentRose)
        }
    }
}
