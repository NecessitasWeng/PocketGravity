import SwiftUI
import UIKit
import Combine

/// Kettu-inspired full-screen Session Thread View (100% iOS 15.0+ native):
/// - Smart auto-scroll that pauses when user scrolls up and floats a "Jump to bottom" button
/// - Per-session persistent drafts (text + picked attachments survive session switching)
/// - Full queue editing (send now / edit / move to front / remove)
/// - Small-screen scrollable `ask_user` dock & explicit Stop button on approval/question docks
/// - Expandable real disk-based Diffs + inline 1-tap Undo on recent file mutations
/// - Jump-to-message support from Global Search
struct ChatView: View {
    @ObservedObject var engine: AgentEngine
    var onBack: () -> Void = {}
    var scrollTargetMessageID: UUID? = nil
    var onClearScrollTarget: (() -> Void)? = nil

    @State private var inputText = ""
    @State private var composerHeight: CGFloat = 38
    @State private var showSessionDrawer = false
    @State private var showPhotoPicker = false
    @State private var showWorkspaceSheet = false
    @State private var isPlanExpanded = false
    @State private var lastAutoScrollTime: TimeInterval = 0
    @State private var exportedToast = false

    // Smart scroll tracking (iOS 15 native: pauses forced scroll when user scrolls up)
    @State private var isNearBottom: Bool = true

    // Windowed rendering for silky 60fps scrolling on long threads
    @State private var visibleWindowCount: Int = 30

    // Needs-You inline reply states
    @State private var showApprovalReplyField = false
    @State private var approvalReplyText = ""
    @State private var questionReplyText = ""

    // Queue item editor sheet
    @State private var editingQueuedItem: QueuedPrompt? = nil
    @State private var editingQueuedDraft: String = ""

    private var activeDraftAttachments: [MessageAttachment] {
        engine.draft(for: engine.activeSessionID).attachments
    }

    var body: some View {
        let visibleMessages = engine.activeSession.messages.filter { $0.role == .user || $0.role == .assistant }
        let hiddenCount = max(0, visibleMessages.count - visibleWindowCount)
        let displayedMessages = hiddenCount > 0 ? Array(visibleMessages.suffix(visibleWindowCount)) : visibleMessages
        let undoableIDs = Set(engine.recentFileChanges.filter { !$0.undone }.map { $0.id })

        VStack(spacing: 0) {
            // Minimal Floating Kettu Session Top Bar
            sessionTopBar

            // Background-running sibling session strip (when user browses another thread while Agent works!)
            if let running = engine.runningSession, running.id != engine.activeSessionID {
                backgroundRunStrip(running)
            }

            // Quiet Collapsible Plan Strip
            if !engine.activeSession.planSteps.isEmpty {
                compactPlanStrip
            }

            // Quiet Error Notice Banner
            if let err = engine.bannerError, !err.isEmpty {
                errorNoticeBanner(err, canRetry: !engine.isRunning && !visibleMessages.isEmpty)
            }

            // Bubbleless Editorial Thread Feed + Smart Jump-to-Bottom Pill
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView(showsIndicators: false) {
                        if visibleMessages.isEmpty {
                            emptySessionHero
                                .padding(.top, 34)
                                .padding(.horizontal, 20)
                                .padding(.bottom, 20)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 18) {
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
                                            .clipShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        Spacer()
                                    }
                                }

                                ForEach(displayedMessages) { msg in
                                    MessageRowView(
                                        message: msg,
                                        isLastAssistant: msg.id == visibleMessages.last?.id && msg.role == .assistant && !engine.isRunning,
                                        undoableChangeIDs: undoableIDs,
                                        onRegenerate: { engine.regenerateLastResponse() },
                                        onFork: { engine.forkSession(fromMessageID: msg.id) },
                                        onUndoChange: { changeID in engine.undoFileChange(id: changeID) }
                                    )
                                    .equatable()
                                    .id(msg.id)
                                }

                                // Inline Bottom Live Thinking Status
                                if engine.isRunning && engine.pendingApproval == nil && engine.pendingQuestion == nil {
                                    inlineThinkingRow
                                        .id("INLINE_THINKING")
                                }

                                Color.clear
                                    .frame(height: 12)
                                    .id("BOTTOM_ANCHOR")
                                    .onAppear { isNearBottom = true }
                                    .onDisappear { isNearBottom = false }
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, 10)
                            .padding(.bottom, 8)
                        }
                    }
                    .background(PGTheme.canvasBackground)
                    .onTapGesture {
                        dismissKeyboard()
                    }
                    .onAppear {
                        syncDraftFromEngine()
                        handleScrollTargetIfNeeded(proxy: proxy, visibleMessages: visibleMessages)
                    }
                    .onChange(of: engine.activeSessionID) { _ in
                        visibleWindowCount = 30
                        isNearBottom = true
                        syncDraftFromEngine()
                    }
                    .onChange(of: scrollTargetMessageID) { _ in
                        handleScrollTargetIfNeeded(proxy: proxy, visibleMessages: visibleMessages)
                    }
                    .onChange(of: visibleMessages.count) { _ in
                        if isNearBottom {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: visibleMessages.last?.content) { _ in
                        if engine.isRunning && isNearBottom {
                            let now = ProcessInfo.processInfo.systemUptime
                            if now - lastAutoScrollTime >= 0.14 {
                                lastAutoScrollTime = now
                                proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                            }
                        }
                    }

                    // Floating "Jump to bottom" circular pill when user scrolled up
                    if !isNearBottom && !displayedMessages.isEmpty {
                        Button(action: {
                            isNearBottom = true
                            withAnimation(.easeOut(duration: 0.22)) {
                                proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                            }
                        }) {
                            KettuCircleIcon(systemName: "arrow.down", size: 36, iconSize: 14)
                                .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 3)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.opacity)
                    }
                }
            }

            // Bottom Dock: Needs-You Approval / Question Dock OR Nested Tray Composer
            if let approval = engine.pendingApproval {
                approvalDock(approval)
            } else if let question = engine.pendingQuestion {
                questionDock(question)
            } else {
                composerTrayBar
            }
        }
        .background(PGTheme.canvasBackground.ignoresSafeArea())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.startLocation.x < 28 && value.translation.width > 75 && abs(value.translation.height) < 80 {
                        onBack()
                    }
                }
        )
        .onChange(of: inputText) { newText in
            engine.updateDraftText(newText, for: engine.activeSessionID)
        }
        .onChange(of: engine.pendingApproval?.id) { _ in
            showApprovalReplyField = false
            approvalReplyText = ""
        }
        .onChange(of: engine.pendingQuestion?.id) { _ in
            questionReplyText = ""
        }
        .sheet(isPresented: $showSessionDrawer) {
            SessionDrawerView(engine: engine)
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPickerView { attachment in
                engine.addDraftAttachment(attachment, for: engine.activeSessionID)
            }
        }
        .sheet(isPresented: $showWorkspaceSheet) {
            WorkspaceQuickSheet(engine: engine)
        }
        .sheet(item: $editingQueuedItem) { item in
            NavigationView {
                Form {
                    Section(header: Text("编辑待发消息")) {
                        TextEditor(text: $editingQueuedDraft)
                            .frame(minHeight: 140)
                            .font(.system(size: 15))
                    }
                }
                .navigationTitle("编辑队列消息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("取消") { editingQueuedItem = nil }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("保存") {
                            engine.updateQueuedFollowUp(item.id, newText: editingQueuedDraft)
                            editingQueuedItem = nil
                        }
                        .disabled(editingQueuedDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationViewStyle(.stack)
        }
    }

    private func syncDraftFromEngine() {
        let saved = engine.draft(for: engine.activeSessionID).text
        if inputText != saved {
            inputText = saved
            composerHeight = saved.isEmpty ? 38 : min(110, max(38, CGFloat(saved.components(separatedBy: "\n").count * 22 + 16)))
        }
    }

    private func handleScrollTargetIfNeeded(proxy: ScrollViewProxy, visibleMessages: [ChatMessage]) {
        guard let targetID = scrollTargetMessageID else { return }
        if let idx = visibleMessages.firstIndex(where: { $0.id == targetID }) {
            let needed = visibleMessages.count - idx + 5
            if needed > visibleWindowCount {
                visibleWindowCount = needed
            }
            isNearBottom = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.easeOut(duration: 0.24)) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
                onClearScrollTarget?()
            }
        } else {
            onClearScrollTarget?()
        }
    }

    // MARK: - Background Running Sibling Session Strip

    private func backgroundRunStrip(_ running: ConversationSession) -> some View {
        let rt = engine.runtime(for: running.id)
        let isWaiting = rt.pendingApproval != nil || rt.pendingQuestion != nil
        return Button(action: {
            engine.selectSession(running.id)
        }) {
            HStack(spacing: 8) {
                if isWaiting {
                    Image(systemName: "sparkle")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(PGTheme.foxOrange)
                } else {
                    ProgressView().scaleEffect(0.62)
                }
                Text(isWaiting
                     ? "「\(running.title)」等待你确认"
                     : "后台运行中：\(running.title)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(isWaiting ? PGTheme.attentionText : PGTheme.secondaryText)
                    .lineLimit(1)
                Spacer()
                Text("切换查看")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(PGTheme.controlBlue)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(isWaiting ? PGTheme.attentionTint : PGTheme.elevatedSurface)
            .overlay(
                Rectangle()
                    .fill(PGTheme.subtleBorder)
                    .frame(height: 0.6),
                alignment: .bottom
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Minimal Floating Kettu Top Bar (< | Title + Subtitle | ...)

    private var sessionTopBar: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                KettuCircleIcon(systemName: "chevron.left", size: 36, iconSize: 15)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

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
                    Section(header: Text("上下文")) {
                        Button(action: { engine.compactCurrentSession() }) {
                            let suffix = engine.lastContextUsagePercent > 0 ? " (\(engine.lastContextUsagePercent)%)" : ""
                            Label("压缩历史上下文\(suffix)", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                    }
                }
            } label: {
                VStack(spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(engine.activeSession.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(PGTheme.faintText)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: engine.pinnedWorkspaceForActiveSession != nil ? "lock.fill" : "arrow.triangle.branch")
                            .font(.system(size: 9))
                        let wsDisplay = engine.pinnedWorkspaceForActiveSession ?? engine.activeWorkspaceName
                        let effortTag = engine.activeProfile.reasoningEffort == .off ? "" : " · \(engine.activeProfile.reasoningEffort.shortLabel)"
                        Text("\(wsDisplay) · \(engine.activeProfile.model)\(effortTag)")
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                    }
                    .foregroundColor(PGTheme.tertiaryText)
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button(action: { showWorkspaceSheet = true }) {
                    Label("工作区文件速览 (\(engine.currentWorkspaceFiles.count))", systemImage: "folder")
                }
                Button(action: { showSessionDrawer = true }) {
                    Label("切换历史会话", systemImage: "list.bullet")
                }
                Button(action: { engine.createNewSession() }) {
                    Label("新建会话", systemImage: "square.and.pencil")
                }
                if !engine.isRunning && engine.canCompactSession {
                    Button(action: { engine.compactCurrentSession() }) {
                        Label("压缩上下文 (/compact)", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                }
                Divider()
                Button(action: {
                    UIPasteboard.general.string = engine.exportActiveSessionMarkdown()
                    exportedToast = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { exportedToast = false }
                }) {
                    Label(exportedToast ? "已复制 Markdown" : "复制完整对话 Markdown", systemImage: "doc.on.doc")
                }
            } label: {
                KettuCircleIcon(systemName: "ellipsis", size: 36, iconSize: 15)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(PGTheme.canvasBackground)
    }

    // MARK: - Quiet Collapsible Plan Strip

    private var compactPlanStrip: some View {
        let doneCount = engine.activeSession.planSteps.filter { $0.status == .done }.count
        return VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isPlanExpanded.toggle()
                }
            }) {
                HStack(spacing: 7) {
                    Image(systemName: "checklist")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(PGTheme.tertiaryText)
                    Text("任务计划")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(PGTheme.secondaryText)
                    Text("\(doneCount)/\(engine.activeSession.planSteps.count)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(PGTheme.faintText)
                    Spacer()
                    Image(systemName: isPlanExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(PGTheme.faintText)
                }
            }
            .buttonStyle(.plain)

            if isPlanExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(engine.activeSession.planSteps) { step in
                        HStack(spacing: 7) {
                            planStatusIcon(step.status)
                                .font(.system(size: 11.5))
                            Text(step.title)
                                .font(.system(size: 12.5))
                                .foregroundColor(step.status == .done ? PGTheme.faintText : PGTheme.secondaryText)
                                .strikethrough(step.status == .done)
                            Spacer()
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(PGTheme.canvasBackground)
        .overlay(
            Rectangle()
                .fill(PGTheme.subtleBorder)
                .frame(height: 0.6),
            alignment: .bottom
        )
    }

    @ViewBuilder
    private func planStatusIcon(_ status: PlanStepStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle").foregroundColor(PGTheme.faintText)
        case .inProgress:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundColor(PGTheme.controlBlue)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundColor(PGTheme.accentEmerald)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundColor(PGTheme.dangerStrong)
        }
    }

    // MARK: - Quiet Error Notice Banner

    private func errorNoticeBanner(_ err: String, canRetry: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 14))
                .foregroundColor(PGTheme.dangerStrong)
            Text(err)
                .font(.system(size: 12.5))
                .foregroundColor(PGTheme.primaryText)
                .lineLimit(3)
            Spacer()
            if canRetry {
                Button(action: { engine.retryLastOperation() }) {
                    Text("重试")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PGTheme.primaryButtonInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(PGTheme.primaryButtonBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Button(action: { engine.bannerError = nil }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PGTheme.faintText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(PGTheme.dangerTint)
        .cornerRadius(12)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - Inline Bottom Live Thinking Status

    private var inlineThinkingRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.grid.3x3.fill")
                .font(.system(size: 11))
                .foregroundColor(PGTheme.foxOrange)

            Text(engine.liveFocusText.isEmpty ? "Thinking" : engine.liveFocusText)
                .font(.system(size: 13))
                .foregroundColor(PGTheme.tertiaryText)
                .lineLimit(1)

            if engine.currentStepIndex > 1 {
                Text("· 步 \(engine.currentStepIndex)/\(engine.settings.maxAgentSteps)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(PGTheme.faintText)
            }

            if let started = engine.activeRunStartedAt {
                Text("·").foregroundColor(PGTheme.faintText)
                ThinkingElapsedBadge(startedAt: started)
            }

            Spacer()
        }
        .padding(.top, 2)
    }

    // MARK: - Empty Session Hero

    private var emptySessionHero: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(engine.activeProfile.name)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(PGTheme.primaryText)

                let enabledSkills = engine.skills.filter { $0.isEnabled }.count
                Text("\(engine.activeProfile.model) · \(engine.activeWorkspaceName) · \(enabledSkills) 个技能就绪")
                    .font(.system(size: 13.5))
                    .foregroundColor(PGTheme.tertiaryText)
            }

            VStack(spacing: 8) {
                quickSuggestionRow(
                    icon: "globe",
                    title: "深度联网调研并写入报告",
                    prompt: "请联网搜索最近一周 AI Agent 领域最值得关注的 3 个新进展，抓取正文核验后在工作区生成结构化 report.md 并总结要点。"
                )
                quickSuggestionRow(
                    icon: "chart.bar.xaxis",
                    title: "JS 精确运算 + 手机端 HTML 图表",
                    prompt: "用 JavaScript 沙盒计算每月定投 3000 元、年化 8%、15 年复利曲线，并生成简洁适配手机竖屏的单文件 compound.html 保存到工作区。"
                )
                quickSuggestionRow(
                    icon: "puzzlepiece.extension",
                    title: "盘点当前工作区与已接入 Skills",
                    prompt: "请列出当前工作区文件，并简述已启用的 SKILL.md 技能各自适合处理的任务。"
                )
            }
        }
    }

    private func quickSuggestionRow(icon: String, title: String, prompt: String) -> some View {
        Button(action: { engine.sendUserMessage(text: prompt) }) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(PGTheme.secondaryText)
                    .frame(width: 30, height: 30)
                    .background(PGTheme.elevatedSurface)
                    .cornerRadius(8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(PGTheme.primaryText)
                    Text(prompt)
                        .font(.system(size: 12.5))
                        .foregroundColor(PGTheme.tertiaryText)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PGTheme.faintText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(PGTheme.cardBackground)
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(PGTheme.subtleBorder, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Kettu Warm-Ringed Approval Dock (Real Expandable Diff + Reply Instead + Explicit Stop)

    private func approvalDock(_ approval: PendingToolApproval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Text("确认 \(approval.displayTitle)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(PGTheme.primaryText)
                    .lineLimit(1)

                Spacer()

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showApprovalReplyField.toggle()
                    }
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 11.5))
                        Text(showApprovalReplyField ? "收起" : "改口回复")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(PGTheme.secondaryText)
                }
                .buttonStyle(.plain)

                // Explicit Stop Task button so user can always abort while waiting for approval
                Button(action: { engine.stopGenerating(for: approval.sessionID) }) {
                    HStack(spacing: 3) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 12))
                        Text("终止")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(PGTheme.dangerStrong)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(PGTheme.dangerTint)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            if let count = approval.matchCount, count > 1 {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(PGTheme.accentAmber)
                    Text("注意：该编辑将在文件中实际匹配并替换 \(count) 处位置，下方为真实行号差异。")
                        .font(.system(size: 11.5))
                        .foregroundColor(PGTheme.accentAmber)
                }
            }

            if let diff = approval.diffPreview, !diff.isEmpty {
                DiffPreviewView(
                    diffText: diff,
                    fullDiffText: approval.fullDiffPreview,
                    summary: approval.diffSummary,
                    maxHeight: 150
                )
            } else {
                ScrollView {
                    Text(approval.argumentsPretty)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(PGTheme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 88)
                .padding(10)
                .background(PGTheme.codeBackground)
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(PGTheme.subtleBorder, lineWidth: 0.6)
                )
            }

            if showApprovalReplyField {
                HStack(spacing: 8) {
                    TextField("告诉 Agent 改为怎么处理...", text: $approvalReplyText)
                        .font(.system(size: 14))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(PGTheme.composerCard)
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(PGTheme.hairlineBorder, lineWidth: 0.7)
                        )

                    Button(action: {
                        let feedback = approvalReplyText
                        approvalReplyText = ""
                        showApprovalReplyField = false
                        dismissKeyboard()
                        engine.resolveToolApproval(approved: false, customFeedback: feedback, for: approval.sessionID)
                    }) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(PGTheme.onInkFill)
                            .frame(width: 34, height: 34)
                            .background(PGTheme.inkFill)
                            .clipShape(Circle())
                    }
                    .disabled(approvalReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 8) {
                Button(action: { engine.resolveToolApproval(approved: true, for: approval.sessionID) }) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                        Text("允许执行")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundColor(PGTheme.primaryButtonInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(PGTheme.primaryButtonBg)
                    .cornerRadius(14)
                }
                .buttonStyle(.plain)

                Button(action: { engine.resolveToolApproval(approved: false, for: approval.sessionID) }) {
                    HStack(spacing: 6) {
                        Image(systemName: "clock")
                            .font(.system(size: 13, weight: .medium))
                        Text("暂不执行")
                            .font(.system(size: 14.5, weight: .medium))
                    }
                    .foregroundColor(PGTheme.primaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(PGTheme.elevatedSurface)
                    .cornerRadius(14)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(PGTheme.composerTray)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(PGTheme.attentionRing, lineWidth: 1.1)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Small-Screen Safe Scrollable Question Dock (ask_user + Explicit Stop)

    private func questionDock(_ question: PendingAgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.attentionText)
                Text("Agent 向你提问")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(PGTheme.primaryText)
                Spacer()
                Button(action: {
                    engine.answerPendingQuestion("跳过此问题，请按最佳默认方案继续", for: question.sessionID)
                }) {
                    Text("跳过")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(PGTheme.tertiaryText)
                }
                .buttonStyle(.plain)

                Button(action: { engine.stopGenerating(for: question.sessionID) }) {
                    HStack(spacing: 3) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 12))
                        Text("终止")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(PGTheme.dangerStrong)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(PGTheme.dangerTint)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            // Height-capped internal scroll so long questions & many options never overflow small iPhones
            ScrollView(showsIndicators: true) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(question.question)
                        .font(.system(size: 14.5))
                        .foregroundColor(PGTheme.proseText)
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)

                    if !question.options.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(question.options, id: \.self) { opt in
                                Button(action: {
                                    questionReplyText = ""
                                    dismissKeyboard()
                                    engine.answerPendingQuestion(opt, for: question.sessionID)
                                }) {
                                    HStack(spacing: 8) {
                                        Text(opt)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundColor(PGTheme.primaryText)
                                            .multilineTextAlignment(.leading)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(PGTheme.faintText)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(PGTheme.composerCard)
                                    .cornerRadius(12)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(PGTheme.subtleBorder, lineWidth: 0.7)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 220)

            HStack(spacing: 8) {
                TextField("或输入自定义回答...", text: $questionReplyText)
                    .font(.system(size: 14.5))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(PGTheme.composerCard)
                    .cornerRadius(14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(PGTheme.hairlineBorder, lineWidth: 0.7)
                    )

                let canReply = !questionReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(action: {
                    let ans = questionReplyText
                    questionReplyText = ""
                    dismissKeyboard()
                    engine.answerPendingQuestion(ans, for: question.sessionID)
                }) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(PGTheme.onInkFill)
                        .frame(width: 34, height: 34)
                        .background(canReply ? PGTheme.inkFill : PGTheme.strongBorder)
                        .clipShape(Circle())
                }
                .disabled(!canReply)
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(PGTheme.composerTray)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(PGTheme.attentionRing, lineWidth: 1.1)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Kettu Nested Two-Layer Tray Composer (Editable Queue + Per-Session Drafts)

    private struct SlashCommandOption: Identifiable {
        let id: String
        let command: String
        let title: String
        let icon: String
    }

    private static let allSlashCommands: [SlashCommandOption] = [
        SlashCommandOption(id: "compact", command: "/compact", title: "压缩历史上下文", icon: "arrow.down.right.and.arrow.up.left"),
        SlashCommandOption(id: "new", command: "/new", title: "新建对话", icon: "square.and.pencil"),
        SlashCommandOption(id: "undo", command: "/undo", title: "撤销上次文件修改", icon: "arrow.uturn.backward"),
        SlashCommandOption(id: "auto", command: "/auto", title: "切换自动执行 (Auto)", icon: "bolt.fill"),
        SlashCommandOption(id: "ask", command: "/ask", title: "切换写入前确认 (Ask)", icon: "shield.fill"),
        SlashCommandOption(id: "workspace", command: "/workspace", title: "打开工作区文件", icon: "folder"),
        SlashCommandOption(id: "export", command: "/export", title: "复制对话 Markdown", icon: "doc.on.doc")
    ]

    private var matchingSlashCommands: [SlashCommandOption] {
        let trimmed = inputText.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/"), !trimmed.contains("\n"), !trimmed.contains(" ") else { return [] }
        let lower = trimmed.lowercased()
        if lower == "/" { return Self.allSlashCommands }
        return Self.allSlashCommands.filter { $0.command.hasPrefix(lower) }
    }

    private var composerTrayBar: some View {
        let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !activeDraftAttachments.isEmpty
        let slashMatches = matchingSlashCommands

        return VStack(spacing: 8) {
            // Kettu-style Floating Slash Command Suggestions
            if !slashMatches.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(slashMatches) { item in
                            Button(action: {
                                executeSlashCommand(item.command)
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(PGTheme.controlBlue)
                                    Text(item.command)
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundColor(PGTheme.primaryText)
                                    Text(item.title)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(PGTheme.tertiaryText)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(PGTheme.cardBackground)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(PGTheme.hairlineBorder, lineWidth: 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            // Tucked Queued Prompts Tab with full edit / reorder / send-now / delete actions
            if !engine.queuedPrompts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "list.bullet.indent")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("待发队列 \(engine.queuedPrompts.count)")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(PGTheme.secondaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(PGTheme.elevatedSurface)
                        .clipShape(Capsule())

                        ForEach(Array(engine.queuedPrompts.enumerated()), id: \.element.id) { idx, item in
                            Menu {
                                Button(action: { engine.sendQueuedFollowUpNow(item.id) }) {
                                    Label("立即引导发送", systemImage: "paperplane.fill")
                                }
                                Button(action: {
                                    editingQueuedDraft = item.text
                                    editingQueuedItem = item
                                }) {
                                    Label("编辑消息", systemImage: "pencil")
                                }
                                if idx > 0 {
                                    Button(action: { engine.moveQueuedFollowUpToFront(item.id) }) {
                                        Label("移至队首", systemImage: "arrow.up.to.line")
                                    }
                                }
                                Divider()
                                Button(role: .destructive, action: { engine.removeQueuedFollowUp(item.id) }) {
                                    Label("删除", systemImage: "trash")
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text("\(idx + 1).")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundColor(PGTheme.faintText)
                                    Text(item.text.isEmpty ? "[图片]" : item.text)
                                        .font(.system(size: 12))
                                        .foregroundColor(PGTheme.primaryText)
                                        .lineLimit(1)
                                        .frame(maxWidth: 150, alignment: .leading)
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 10))
                                        .foregroundColor(PGTheme.faintText)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PGTheme.cardBackground)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(PGTheme.subtleBorder, lineWidth: 0.7)
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            // Outer Tray
            VStack(spacing: 8) {
                // Inner Composer Card
                VStack(alignment: .leading, spacing: 6) {
                    if !activeDraftAttachments.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(activeDraftAttachments) { att in
                                    ZStack(alignment: .topTrailing) {
                                        if let uiImg = AttachmentStore.shared.cachedImage(for: att) {
                                            Image(uiImage: uiImg)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 50, height: 50)
                                                .clipped()
                                                .cornerRadius(10)
                                        }
                                        Button(action: {
                                            engine.removeDraftAttachment(att.id, for: engine.activeSessionID)
                                        }) {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 15))
                                                .foregroundColor(.white)
                                                .background(Circle().fill(Color.black.opacity(0.65)))
                                        }
                                        .offset(x: 4, y: -4)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                        }
                    }

                    ZStack(alignment: .topLeading) {
                        if inputText.isEmpty {
                            Text(engine.isRunning
                                 ? "运行中可继续输入：排队或立即引导..."
                                 : (engine.globalIsRunning
                                    ? "另一会话运行中，发送将自动排入本会话队列..."
                                    : (engine.activeSession.mode == .agent ? "向 \(engine.activeProfile.name) 下达任务..." : "输入消息...")))
                                .font(.system(size: 15.5))
                                .foregroundColor(PGTheme.faintText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                        GrowingTextView(text: $inputText, calculatedHeight: $composerHeight)
                            .frame(height: composerHeight)
                            .padding(.horizontal, 4)
                    }
                    .padding(.vertical, 2)
                }
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(PGTheme.composerCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(PGTheme.hairlineBorder, lineWidth: 0.6)
                )

                // Tray Bottom Control Bar
                HStack(spacing: 8) {
                    Button(action: { showPhotoPicker = true }) {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(PGTheme.secondaryText)
                            .frame(width: 30, height: 30)
                            .background(PGTheme.composerCard)
                            .clipShape(Circle())
                            .overlay(
                                Circle()
                                    .stroke(PGTheme.subtleBorder, lineWidth: 0.6)
                            )
                    }
                    .buttonStyle(.plain)

                    Button(action: { showWorkspaceSheet = true }) {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 12, weight: .medium))
                            if !engine.currentWorkspaceFiles.isEmpty {
                                Text("\(engine.currentWorkspaceFiles.count)")
                                    .font(.system(size: 11.5, design: .monospaced))
                            }
                        }
                        .foregroundColor(PGTheme.secondaryText)
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(PGTheme.composerCard)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(PGTheme.subtleBorder, lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        let next: ApprovalPolicy = engine.settings.approvalPolicy == .autoExecute ? .askBeforeMutate : .autoExecute
                        engine.settings.approvalPolicy = next
                        engine.saveSettings()
                        if engine.globalIsRunning && next == .askBeforeMutate {
                            engine.showToast("已切换至 Ask 模式，将在下一次写入/敏感操作立即生效")
                        }
                    }) {
                        let isAuto = engine.settings.approvalPolicy == .autoExecute
                        Text(engine.settings.approvalPolicy.shortLabel)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isAuto ? PGTheme.accentViolet : PGTheme.accentAmber)
                            .padding(.horizontal, 9)
                            .frame(height: 30)
                            .background(isAuto ? PGTheme.violetTint : PGTheme.warningTint)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    if engine.lastContextUsagePercent > 0 || engine.canCompactSession {
                        let pct = engine.lastContextUsagePercent
                        Button(action: {
                            if !engine.isRunning && engine.canCompactSession {
                                engine.compactCurrentSession()
                            }
                        }) {
                            HStack(spacing: 5) {
                                KettuRingGauge(percent: max(pct, 6), size: 14, lineWidth: 2.1)
                                Text(pct > 0 ? "\(pct)%" : "压缩")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(
                                        pct >= 90 ? PGTheme.dangerStrong
                                        : (pct >= 70 ? PGTheme.accentAmber : PGTheme.secondaryText)
                                    )
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                        }
                        .disabled(engine.isRunning || !engine.canCompactSession)
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    if engine.isRunning {
                        if canSend {
                            Button(action: enqueueDraft) {
                                Text("排队")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(PGTheme.secondaryText)
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .background(PGTheme.composerCard)
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(PGTheme.hairlineBorder, lineWidth: 0.6)
                                    )
                            }
                            .buttonStyle(.plain)

                            Button(action: steerDraft) {
                                Text("引导")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(PGTheme.primaryButtonInk)
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .background(PGTheme.primaryButtonBg)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button(action: { engine.stopGenerating(for: engine.activeSessionID) }) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(PGTheme.onInkFill)
                                .frame(width: 32, height: 32)
                                .background(PGTheme.inkFill)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: sendMessage) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(canSend ? PGTheme.onInkFill : PGTheme.faintText)
                                .frame(width: 32, height: 32)
                                .background(canSend ? PGTheme.inkFill : PGTheme.elevatedSurface)
                                .clipShape(Circle())
                        }
                        .disabled(!canSend)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(PGTheme.composerTray)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .stroke(PGTheme.subtleBorder, lineWidth: 0.7)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .padding(.top, 4)
        .background(PGTheme.canvasBackground)
    }

    private func sendMessage() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeDraftAttachments.isEmpty, handleSlashCommandIfMatched(trimmed) {
            return
        }
        let sid = engine.activeSessionID
        let text = inputText
        let atts = activeDraftAttachments
        inputText = ""
        composerHeight = 38
        engine.clearDraft(for: sid)
        isNearBottom = true
        dismissKeyboard()
        engine.sendUserMessage(text: text, attachments: atts, in: sid)
    }

    @discardableResult
    private func handleSlashCommandIfMatched(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        let known = ["/compact", "/new", "/undo", "/auto", "/ask", "/workspace", "/export"]
        guard known.contains(lower) else { return false }
        executeSlashCommand(lower)
        return true
    }

    private func executeSlashCommand(_ command: String) {
        let sid = engine.activeSessionID
        inputText = ""
        composerHeight = 38
        engine.clearDraft(for: sid)
        dismissKeyboard()

        switch command {
        case "/compact":
            if engine.canCompactSession {
                engine.compactCurrentSession()
            } else {
                engine.showToast("当前对话轮次较少，暂无需压缩")
            }
        case "/new":
            engine.createNewSession()
            engine.showToast("已新建对话")
        case "/undo":
            if let latest = engine.recentFileChanges.first(where: { $0.workspace == engine.activeWorkspaceName && !$0.undone }) {
                engine.undoFileChange(latest)
            } else {
                engine.showToast("当前工作区暂无可撤销的文件修改")
            }
        case "/auto":
            engine.settings.approvalPolicy = .autoExecute
            engine.saveSettings()
            engine.showToast("已切换为 Auto 自动执行模式")
        case "/ask":
            engine.settings.approvalPolicy = .askBeforeMutate
            engine.saveSettings()
            engine.showToast("已切换为 Ask 写入前确认模式")
        case "/workspace":
            showWorkspaceSheet = true
        case "/export":
            UIPasteboard.general.string = engine.exportActiveSessionMarkdown()
            engine.showToast("已复制完整对话 Markdown")
        default:
            break
        }
    }

    private func enqueueDraft() {
        let sid = engine.activeSessionID
        let text = inputText
        let atts = activeDraftAttachments
        inputText = ""
        composerHeight = 38
        engine.clearDraft(for: sid)
        engine.enqueueFollowUp(text: text, attachments: atts, in: sid)
    }

    private func steerDraft() {
        let sid = engine.activeSessionID
        let text = inputText
        let atts = activeDraftAttachments
        inputText = ""
        composerHeight = 38
        engine.clearDraft(for: sid)
        isNearBottom = true
        dismissKeyboard()
        engine.steerRunningTurn(text: text, attachments: atts, in: sid)
    }
}

// MARK: - Isolated Elapsed Thinking Timer (Zero Parent Redraws)

private struct ThinkingElapsedBadge: View {
    let startedAt: Date
    @State private var now: Date = Date()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Text(formattedElapsed)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundColor(PGTheme.faintText)
            .onReceive(timer) { tick in
                now = tick
            }
    }

    private var formattedElapsed: String {
        let secs = max(0, Int(now.timeIntervalSince(startedAt)))
        if secs < 60 {
            return "\(secs)s"
        }
        return String(format: "%dm %02ds", secs / 60, secs % 60)
    }
}

// MARK: - Bubbleless Message Row View

private struct MessageRowView: View, Equatable {
    let message: ChatMessage
    let isLastAssistant: Bool
    let undoableChangeIDs: Set<UUID>
    let onRegenerate: () -> Void
    let onFork: () -> Void
    let onUndoChange: (UUID) -> Void

    @State private var showReasoning = false
    @State private var copied = false

    static func == (lhs: MessageRowView, rhs: MessageRowView) -> Bool {
        lhs.message == rhs.message
            && lhs.isLastAssistant == rhs.isLastAssistant
            && lhs.undoableChangeIDs == rhs.undoableChangeIDs
    }

    var body: some View {
        if message.role == .user {
            userBubble
        } else {
            assistantEditorialTurn
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 48)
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
                                    .cornerRadius(12)
                            }
                        }
                    }
                }
                if !message.content.isEmpty {
                    Text(message.content)
                        .font(.system(size: 15.5))
                        .foregroundColor(PGTheme.userBubbleText)
                        .lineSpacing(2.5)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(PGTheme.userBubbleBackground)
                        )
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var assistantEditorialTurn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !message.reasoning.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showReasoning.toggle()
                        }
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: showReasoning ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(PGTheme.faintText)
                            Image(systemName: "brain")
                                .font(.system(size: 11.5))
                                .foregroundColor(PGTheme.tertiaryText)
                            Text("思考过程 · \(message.reasoning.count) 字")
                                .font(.system(size: 13))
                                .foregroundColor(PGTheme.tertiaryText)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)

                    if showReasoning {
                        Text(message.reasoning)
                            .font(.system(size: 13))
                            .foregroundColor(PGTheme.secondaryText)
                            .lineSpacing(3)
                            .padding(.leading, 12)
                            .overlay(
                                Rectangle()
                                    .fill(PGTheme.subtleBorder)
                                    .frame(width: 1.5),
                                alignment: .leading
                            )
                            .padding(.leading, 4)
                            .textSelection(.enabled)
                    }
                }
            }

            if !message.toolCalls.isEmpty {
                TurnToolsGroupView(
                    toolCalls: message.toolCalls,
                    undoableChangeIDs: undoableChangeIDs,
                    onUndoChange: onUndoChange
                )
            }

            if !message.content.isEmpty {
                MarkdownRendererView(text: message.content, isStreaming: message.isStreaming)
            }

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
                        .font(.system(size: 12))
                        .foregroundColor(copied ? PGTheme.accentEmerald : PGTheme.faintText)
                    }
                    .buttonStyle(.plain)

                    Button(action: onFork) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.branch")
                            Text("分支")
                        }
                        .font(.system(size: 12))
                        .foregroundColor(PGTheme.faintText)
                    }
                    .buttonStyle(.plain)

                    if isLastAssistant {
                        Button(action: onRegenerate) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                Text("重写")
                            }
                            .font(.system(size: 12))
                            .foregroundColor(PGTheme.faintText)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
    }
}

// MARK: - Borderless Inline Collapsed Tool Summary + Thread Rail

private struct TurnToolsGroupView: View {
    let toolCalls: [ToolCallRecord]
    let undoableChangeIDs: Set<UUID>
    let onUndoChange: (UUID) -> Void
    @State private var userExpanded: Bool = false

    private var hasActiveTool: Bool {
        toolCalls.contains { $0.status == .running || $0.status == .awaitingApproval }
    }

    private var isExpanded: Bool {
        userExpanded || hasActiveTool
    }

    private var uniqueIcons: [String] {
        var seen: [String] = []
        for tc in toolCalls {
            if !seen.contains(tc.iconName) {
                seen.append(tc.iconName)
            }
            if seen.count >= 3 { break }
        }
        return seen
    }

    private var summaryDiff: String? {
        let diffs = toolCalls.compactMap { $0.diffSummary }
        guard !diffs.isEmpty else { return nil }
        return diffs.count == 1 ? diffs[0] : "\(diffs.count) 处修改"
    }

    private var totalDurationText: String? {
        let total = toolCalls.reduce(0.0) { acc, item in
            guard let end = item.finishedAt else { return acc }
            return acc + max(0, end.timeIntervalSince(item.startedAt))
        }
        guard total > 0 else { return nil }
        if total < 1.0 { return String(format: "%.0fms", total * 1000) }
        return String(format: "%.1fs", total)
    }

    private var summaryHeadline: String {
        if let active = toolCalls.last(where: { $0.status == .running || $0.status == .awaitingApproval }) {
            return "正在\(active.displayTitle)..."
        }
        let editedCount = toolCalls.filter { $0.toolName == "edit_file" || $0.toolName == "write_file" || $0.toolName == "delete_file" }.count
        let otherCount = toolCalls.count - editedCount
        if editedCount > 0 && otherCount > 0 {
            return "变更了 \(editedCount) 个文件，调用了 \(otherCount) 个工具"
        }
        if editedCount > 0 {
            return "变更了 \(editedCount) 个文件"
        }
        if toolCalls.count == 1, let first = toolCalls.first {
            return first.displayTitle
        }
        return "调用了 \(toolCalls.count) 个工具"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.16)) {
                    userExpanded.toggle()
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(PGTheme.faintText)

                    HStack(spacing: 3) {
                        ForEach(uniqueIcons, id: \.self) { icon in
                            Image(systemName: icon)
                                .font(.system(size: 11.5))
                                .foregroundColor(hasActiveTool ? PGTheme.foxOrange : PGTheme.tertiaryText)
                        }
                    }

                    Text(summaryHeadline)
                        .font(.system(size: 13))
                        .foregroundColor(PGTheme.secondaryText)
                        .lineLimit(1)

                    if let diff = summaryDiff {
                        diffTokens(diff)
                    }

                    if let dur = totalDurationText {
                        Text(dur)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(PGTheme.faintText)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(toolCalls) { tc in
                        ToolCallRailRow(
                            record: tc,
                            canUndo: tc.fileChangeID.map { undoableChangeIDs.contains($0) } ?? false,
                            onUndo: {
                                if let cid = tc.fileChangeID {
                                    onUndoChange(cid)
                                }
                            }
                        )
                    }
                }
                .padding(.leading, 12)
                .overlay(
                    Rectangle()
                        .fill(PGTheme.threadRail.opacity(0.45))
                        .frame(width: 1.5),
                    alignment: .leading
                )
                .padding(.leading, 4)
            }
        }
    }

    @ViewBuilder
    private func diffTokens(_ summary: String) -> some View {
        let parts = summary.split(separator: " ").map(String.init)
        HStack(spacing: 4) {
            ForEach(parts, id: \.self) { part in
                Text(part)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(
                        part.hasPrefix("+") ? PGTheme.accentEmerald
                        : (part.hasPrefix("-") ? PGTheme.dangerStrong : PGTheme.tertiaryText)
                    )
            }
        }
    }
}

// MARK: - Individual Tool Step Row on the Thread Rail (with Real Expandable Diff & Undo)

private struct ToolCallRailRow: View {
    let record: ToolCallRecord
    let canUndo: Bool
    let onUndo: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                }) {
                    HStack(spacing: 7) {
                        statusDot

                        Text(record.displayTitle)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(1)

                        Text(record.toolName)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(PGTheme.faintText)
                            .lineLimit(1)

                        Spacer()

                        if let dur = record.durationText {
                            Text(dur)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(PGTheme.faintText)
                        }

                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5))
                            .foregroundColor(PGTheme.faintText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if canUndo && record.status == .completed && !record.isError {
                    Button(action: onUndo) {
                        Text("撤销")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(PGTheme.secondaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(PGTheme.elevatedSurface)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let diff = record.diffPreview, !diff.isEmpty {
                        DiffPreviewView(
                            diffText: diff,
                            fullDiffText: record.fullDiffPreview,
                            summary: record.diffSummary,
                            maxHeight: 170
                        )
                    }

                    Text(AgentToolRegistry.shared.prettyJSON(record.argumentsJSON))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(PGTheme.secondaryText)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PGTheme.codeBackground)
                        .cornerRadius(10)

                    if !record.output.isEmpty {
                        ScrollView {
                            Text(String(record.output.prefix(2500)))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(record.isError ? PGTheme.dangerStrong : PGTheme.codeText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 150)
                        .padding(9)
                        .background(PGTheme.codeBackground)
                        .cornerRadius(10)
                    }
                }
            } else if let diff = record.diffPreview, !diff.isEmpty {
                DiffPreviewView(
                    diffText: diff,
                    fullDiffText: record.fullDiffPreview,
                    summary: record.diffSummary,
                    maxHeight: 110
                )
            }
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        switch record.status {
        case .running:
            ProgressView().scaleEffect(0.58).frame(width: 12, height: 12)
        case .awaitingApproval:
            Circle().fill(PGTheme.attentionDot).frame(width: 7, height: 7)
        case .completed:
            Circle().fill(PGTheme.accentEmerald).frame(width: 7, height: 7)
        case .failed, .rejected:
            Circle().fill(PGTheme.dangerStrong).frame(width: 7, height: 7)
        }
    }
}
