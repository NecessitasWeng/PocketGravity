import SwiftUI
import UIKit

struct ChatView: View {
    @ObservedObject var engine: AgentEngine

    @State private var inputText = ""
    @State private var composerHeight: CGFloat = 38
    @State private var pendingAttachments: [MessageAttachment] = []
    @State private var showSessionDrawer = false
    @State private var showPhotoPicker = false
    @State private var isPlanExpanded = true
    @State private var lastAutoScrollTime: TimeInterval = 0

    var body: some View {
        let visibleMessages = engine.activeSession.messages.filter { $0.role == .user || $0.role == .assistant }
        NavigationView {
            VStack(spacing: 0) {
                // Live Focus + Plan Checklist Header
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
                                .padding(.top, 28)
                                .padding(.horizontal, 16)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                ForEach(visibleMessages) { msg in
                                    MessageRowView(
                                        message: msg,
                                        isLastAssistant: msg.id == visibleMessages.last?.id && msg.role == .assistant && !engine.isRunning,
                                        onRegenerate: { engine.regenerateLastResponse() }
                                    )
                                    .equatable()
                                    .id(msg.id)
                                }
                                Color.clear.frame(height: 8).id("BOTTOM_ANCHOR")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                    }
                    .background(PGTheme.canvasBackground)
                    .onTapGesture {
                        dismissKeyboard()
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

                // Interactive Tool Approval Gate (when Ask mode is enabled)
                if let approval = engine.pendingApproval {
                    approvalBar(approval)
                }

                // Bottom Composer
                composerBar
            }
            .background(PGTheme.canvasBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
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
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Live Focus & Plan Bar

    private var liveStatusBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if engine.isRunning {
                    ProgressView()
                        .scaleEffect(0.8)
                    if engine.currentStepIndex > 0 {
                        Text("步 \(engine.currentStepIndex)/\(engine.settings.maxAgentSteps)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(PGTheme.accentIndigo.opacity(0.18))
                            .foregroundColor(PGTheme.accentIndigo)
                            .cornerRadius(4)
                    }
                    Text(engine.liveFocusText.isEmpty ? "Agent 运行中..." : engine.liveFocusText)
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
                    .opacity(0.18)
                    .frame(width: 72, height: 72)
                Image(systemName: "sparkles")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(PGTheme.brandGradient)
            }

            VStack(spacing: 6) {
                Text("PocketGravity Agent")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(PGTheme.primaryText)
                Text("适配 iOS 15 · 自主联网调研 · 工作区文件 · JS 沙盒 · SKILL.md 技能引擎")
                    .font(.caption)
                    .foregroundColor(PGTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }

            let enabledSkillsCount = engine.skills.filter { $0.isEnabled }.count
            HStack(spacing: 8) {
                statusPill(icon: "key.fill", text: engine.activeProfile.authMode.shortBadge, color: PGTheme.accentIndigo)
                statusPill(icon: "puzzlepiece.extension.fill", text: "\(enabledSkillsCount) 个技能已启用", color: PGTheme.accentCyan)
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

    // MARK: - Tool Approval Bar

    private func approvalBar(_ approval: PendingToolApproval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundColor(PGTheme.accentAmber)
                Text("请求执行敏感工具：\(approval.displayTitle) (`\(approval.toolName)`)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.primaryText)
                Spacer()
            }

            ScrollView {
                Text(approval.argumentsPretty)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(PGTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 80)
            .padding(8)
            .background(PGTheme.elevatedSurface)
            .cornerRadius(8)

            HStack(spacing: 10) {
                Button(action: { engine.resolveToolApproval(approved: false) }) {
                    Text("拒绝")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(PGTheme.accentRose.opacity(0.16))
                        .foregroundColor(PGTheme.accentRose)
                        .cornerRadius(9)
                }

                Button(action: { engine.resolveToolApproval(approved: true) }) {
                    Text("允许执行")
                        .font(.system(size: 14, weight: .semibold))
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
        .overlay(
            Rectangle()
                .fill(PGTheme.accentAmber.opacity(0.45))
                .frame(height: 1.5),
            alignment: .top
        )
    }

    // MARK: - Bottom Composer

    private var composerBar: some View {
        VStack(spacing: 6) {
            if !pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pendingAttachments) { att in
                            ZStack(alignment: .topTrailing) {
                                if let uiImg = AttachmentStore.shared.cachedImage(for: att) {
                                    Image(uiImage: uiImg)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 54, height: 54)
                                        .clipped()
                                        .cornerRadius(8)
                                }
                                Button(action: {
                                    pendingAttachments.removeAll { $0.id == att.id }
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundColor(.white)
                                        .background(Circle().fill(Color.black.opacity(0.65)))
                                }
                                .offset(x: 5, y: -5)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                // Attach photo button
                Button(action: { showPhotoPicker = true }) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 19))
                        .foregroundColor(PGTheme.secondaryText)
                        .frame(width: 34, height: 36)
                }

                // Quick policy toggle pill
                Button(action: {
                    engine.settings.approvalPolicy = engine.settings.approvalPolicy == .autoExecute ? .askBeforeMutate : .autoExecute
                    engine.saveSettings()
                }) {
                    Text(engine.settings.approvalPolicy.shortLabel)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(engine.settings.approvalPolicy == .autoExecute ? PGTheme.accentCyan : PGTheme.accentAmber)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(PGTheme.elevatedSurface)
                        .cornerRadius(7)
                }
                .padding(.bottom, 5)

                // Multiline Growing Input
                ZStack(alignment: .topLeading) {
                    if inputText.isEmpty {
                        Text(engine.activeSession.mode == .agent ? "下达任务给 Agent（可联网/读技能/写文件）..." : "输入消息...")
                            .font(.body)
                            .foregroundColor(PGTheme.secondaryText.opacity(0.65))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                    GrowingTextView(text: $inputText, calculatedHeight: $composerHeight)
                        .frame(height: composerHeight)
                }
                .padding(.horizontal, 6)
                .background(PGTheme.elevatedSurface)
                .cornerRadius(16)

                // Send or Stop Button
                if engine.isRunning {
                    Button(action: { engine.stopGenerating() }) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(PGTheme.accentRose)
                    }
                } else {
                    let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty
                    Button(action: sendMessage) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(canSend ? AnyShapeStyle(PGTheme.brandGradient) : AnyShapeStyle(PGTheme.secondaryText.opacity(0.4)))
                    }
                    .disabled(!canSend)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(PGTheme.cardBackground)
        .overlay(
            Rectangle()
                .fill(PGTheme.subtleBorder)
                .frame(height: 1),
            alignment: .top
        )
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
}

// MARK: - Message Row View

private struct MessageRowView: View, Equatable {
    let message: ChatMessage
    let isLastAssistant: Bool
    let onRegenerate: () -> Void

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
            Spacer(minLength: 36)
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
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PGTheme.brandGradient)
                        .cornerRadius(16)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var assistantCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(PGTheme.brandGradient)
                Text("PocketGravity")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                if message.isStreaming {
                    ProgressView().scaleEffect(0.65)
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

            // Tool Execution Cards
            if !message.toolCalls.isEmpty {
                VStack(spacing: 6) {
                    ForEach(message.toolCalls) { tc in
                        ToolCallCardView(record: tc)
                    }
                }
            }

            // Rendered Markdown Content
            if !message.content.isEmpty {
                MarkdownRendererView(text: message.content, isStreaming: message.isStreaming)
            } else if message.isStreaming && message.toolCalls.isEmpty && message.reasoning.isEmpty {
                Text("正在等待模型响应...")
                    .font(.caption)
                    .foregroundColor(PGTheme.secondaryText)
            }

            // Action Footer
            if !message.isStreaming && !message.content.isEmpty {
                HStack(spacing: 14) {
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

// MARK: - Tool Call Accordion Card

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
                        Text(record.displayTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(PGTheme.primaryText)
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
