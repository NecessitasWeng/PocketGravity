import SwiftUI

/// Kettu-inspired Task Management Center (iOS 15.0+ native):
/// Prioritizes actionable Agent states in clear operational order:
/// 1. 待你处理 (Needs You — approvals & questions across any session)
/// 2. 运行中 (Running — active run with live focus & stop shortcut)
/// 3. 异常与中断 (Failed / Interrupted — with 1-tap Retry right from Overview)
/// 4. 最近完成 (Recently Completed runs)
/// 5. 任务计划 & 最近文件变更（支持一键撤销）
struct OverviewView: View {
    @ObservedObject var engine: AgentEngine

    let onOpenSession: (UUID, UUID?) -> Void
    let onOpenSettings: () -> Void
    let onOpenSearch: () -> Void

    private enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case attention = "待处理"
        case running = "运行中"
        case failed = "异常"
        case plans = "计划"
        case changes = "变更"
        var id: String { rawValue }
    }

    @State private var activeFilter: FilterTab = .all

    private var attentionSessions: [ConversationSession] { engine.attentionSessions }
    private var runningSession: ConversationSession? { engine.runningSession }
    private var failedSessions: [ConversationSession] { engine.failedSessions }
    private var completedSessions: [ConversationSession] { engine.recentlyCompletedSessions }
    private var activeChanges: [FileChangeRecord] {
        engine.recentFileChanges.filter { !$0.undone }
    }
    private var activePlanPairs: [(session: ConversationSession, step: PlanStep)] {
        engine.sessions.flatMap { s in
            s.planSteps.filter { $0.status != .done || activeFilter == .plans }.map { (session: s, step: $0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            filterPillsBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    if showAttention {
                        needsYouSection
                    }

                    if showRunning, let running = runningSession {
                        runningSection(running)
                    }

                    if showFailed {
                        failedSection
                    }

                    if showPlans {
                        plansSection
                    }

                    if showCompleted {
                        recentlyCompletedSection
                    }

                    if showChanges {
                        recentFileChangesSection
                    }

                    if !showAttention && !(showRunning && runningSession != nil) && !showFailed && !showPlans && !showCompleted && !showChanges {
                        emptyStateView
                    }

                    Color.clear.frame(height: 124)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }
        }
        .background(PGTheme.canvasBackground.ignoresSafeArea())
    }

    private var showAttention: Bool {
        !attentionSessions.isEmpty && (activeFilter == .all || activeFilter == .attention)
    }

    private var showRunning: Bool {
        runningSession != nil && (activeFilter == .all || activeFilter == .running)
    }

    private var showFailed: Bool {
        !failedSessions.isEmpty && (activeFilter == .all || activeFilter == .failed)
    }

    private var showPlans: Bool {
        !activePlanPairs.isEmpty && (activeFilter == .plans || (activeFilter == .all && activePlanPairs.contains { $0.step.status != .done }))
    }

    private var showCompleted: Bool {
        !completedSessions.isEmpty && activeFilter == .all
    }

    private var showChanges: Bool {
        !activeChanges.isEmpty && (activeFilter == .changes || activeFilter == .all)
    }

    // MARK: - Top Chrome

    private var topBar: some View {
        HStack {
            Button(action: onOpenSettings) {
                Image(systemName: "person.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(PGTheme.onInkFill)
                    .frame(width: 36, height: 36)
                    .background(PGTheme.inkFill)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("总览")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(PGTheme.primaryText)

            Spacer()

            Button(action: onOpenSearch) {
                KettuCircleIcon(systemName: "magnifyingglass", size: 36, iconSize: 14)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    // MARK: - Filter Pills

    private var filterPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FilterTab.allCases) { tab in
                    let isSelected = activeFilter == tab
                    let count = countForTab(tab)
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeFilter = tab
                        }
                    }) {
                        HStack(spacing: 5) {
                            Text(tab.rawValue)
                                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                            Text("\(count)")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .opacity(isSelected ? 0.8 : 0.65)
                        }
                        .foregroundColor(isSelected ? PGTheme.onInkFill : PGTheme.secondaryText)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(isSelected ? PGTheme.inkFill : PGTheme.elevatedSurface)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private func countForTab(_ tab: FilterTab) -> Int {
        switch tab {
        case .all:
            return attentionSessions.count + (runningSession != nil ? 1 : 0) + failedSessions.count + completedSessions.count
        case .attention:
            return attentionSessions.count
        case .running:
            return runningSession != nil ? 1 : 0
        case .failed:
            return failedSessions.count
        case .plans:
            return engine.sessions.reduce(0) { $0 + $1.planSteps.count }
        case .changes:
            return activeChanges.count
        }
    }

    // MARK: - 1. Needs You Section

    private var needsYouSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(dotColor: PGTheme.attentionDot, title: "待你处理", count: attentionSessions.count)

            ForEach(attentionSessions) { session in
                let rt = engine.runtime(for: session.id)
                if let approval = rt.pendingApproval {
                    taskRow(
                        icon: "sparkle",
                        iconColor: PGTheme.foxOrange,
                        title: "\(session.title) · \(approval.displayTitle)",
                        tag: "待审批",
                        tagColor: PGTheme.attentionText,
                        detail: approval.diffSummary ?? approval.toolName,
                        timeText: "现在",
                        workspaceTag: rt.pinnedWorkspace ?? session.workspaceName,
                        action: { onOpenSession(session.id, nil) }
                    )
                } else if let q = rt.pendingQuestion {
                    taskRow(
                        icon: "questionmark.bubble.fill",
                        iconColor: PGTheme.controlBlue,
                        title: "\(session.title) · 等待回答",
                        tag: "提问",
                        tagColor: PGTheme.attentionText,
                        detail: q.question,
                        timeText: "现在",
                        workspaceTag: rt.pinnedWorkspace ?? session.workspaceName,
                        action: { onOpenSession(session.id, nil) }
                    )
                }
            }
        }
    }

    // MARK: - 2. Running Section

    private func runningSection(_ session: ConversationSession) -> some View {
        let rt = engine.runtime(for: session.id)
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(dotColor: PGTheme.foxOrange, title: "运行中", count: 1)

            HStack(spacing: 10) {
                Button(action: { onOpenSession(session.id, nil) }) {
                    HStack(alignment: .top, spacing: 11) {
                        ProgressView()
                            .scaleEffect(0.72)
                            .frame(width: 24, height: 24)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(session.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(PGTheme.primaryText)
                                    .lineLimit(1)
                                if rt.currentStepIndex > 0 {
                                    Text("步 \(rt.currentStepIndex)/\(engine.settings.maxAgentSteps)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(PGTheme.tertiaryText)
                                }
                                Spacer()
                            }

                            Text(rt.liveFocusText.isEmpty ? "Agent 正在执行任务..." : rt.liveFocusText)
                                .font(.system(size: 12.5))
                                .foregroundColor(PGTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: { engine.stopGenerating(for: session.id) }) {
                    Text("停止")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PGTheme.dangerStrong)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(PGTheme.dangerTint)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 10)
            .overlay(
                Rectangle()
                    .fill(PGTheme.subtleBorder)
                    .frame(height: 0.6),
                alignment: .bottom
            )
        }
    }

    // MARK: - 3. Failed / Interrupted Section (with 1-tap Retry)

    private var failedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(dotColor: PGTheme.dangerStrong, title: "异常与中断", count: failedSessions.count)

            ForEach(failedSessions) { session in
                let err = engine.runtime(for: session.id).bannerError ?? "执行中断"
                HStack(spacing: 10) {
                    Button(action: { onOpenSession(session.id, nil) }) {
                        HStack(alignment: .top, spacing: 11) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(PGTheme.dangerStrong)
                                .frame(width: 24, height: 24)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(PGTheme.primaryText)
                                    .lineLimit(1)
                                Text(err)
                                    .font(.system(size: 12.5))
                                    .foregroundColor(PGTheme.dangerStrong)
                                    .lineLimit(2)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        onOpenSession(session.id, nil)
                        engine.retryLastOperation(for: session.id)
                    }) {
                        Text("重试")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(PGTheme.primaryButtonInk)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(PGTheme.primaryButtonBg)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 9)
                .overlay(
                    Rectangle()
                        .fill(PGTheme.subtleBorder)
                        .frame(height: 0.6),
                    alignment: .bottom
                )
            }
        }
    }

    // MARK: - 4. Active Plans Section

    private var plansSection: some View {
        let items = activeFilter == .plans
            ? activePlanPairs
            : activePlanPairs.filter { $0.step.status != .done }
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(dotColor: PGTheme.controlBlue, title: "任务执行计划", count: items.count)

            ForEach(Array(items.enumerated()), id: \.offset) { _, pair in
                taskRow(
                    icon: planIcon(pair.step.status),
                    iconColor: planColor(pair.step.status),
                    title: pair.step.title,
                    tag: planStatusLabel(pair.step.status),
                    tagColor: planColor(pair.step.status),
                    detail: pair.session.title,
                    timeText: KettuRelativeTime.string(from: pair.session.updatedAt),
                    workspaceTag: pair.session.workspaceName,
                    action: { onOpenSession(pair.session.id, nil) }
                )
            }
        }
    }

    // MARK: - 5. Recently Completed Section

    private var recentlyCompletedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(dotColor: PGTheme.accentEmerald, title: "最近完成", count: completedSessions.count)

            ForEach(completedSessions.prefix(8)) { session in
                let rt = engine.runtime(for: session.id)
                taskRow(
                    icon: "checkmark.circle.fill",
                    iconColor: PGTheme.accentEmerald,
                    title: session.title,
                    tag: "已完成",
                    tagColor: PGTheme.accentEmerald,
                    detail: rt.lastCompletedSummary ?? session.previewText,
                    timeText: KettuRelativeTime.string(from: rt.lastCompletedAt ?? session.updatedAt),
                    workspaceTag: session.workspaceName,
                    action: { onOpenSession(session.id, nil) }
                )
            }
        }
    }

    // MARK: - 6. Recent File Mutations (with 1-tap Undo)

    private var recentFileChangesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(dotColor: PGTheme.accentViolet, title: "近期文件变更", count: activeChanges.count)

            ForEach(activeChanges.prefix(12)) { rec in
                HStack(spacing: 10) {
                    Image(systemName: rec.toolName == "delete_file" ? "trash" : "doc.text.fill")
                        .font(.system(size: 13.5))
                        .foregroundColor(rec.toolName == "delete_file" ? PGTheme.dangerStrong : PGTheme.secondaryText)
                        .frame(width: 24, height: 24)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(rec.relativePath)
                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                                .foregroundColor(PGTheme.primaryText)
                                .lineLimit(1)
                            if let diff = rec.diffSummary {
                                Text(diff)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(PGTheme.accentEmerald)
                            }
                        }
                        Text("\(rec.workspace) · \(rec.toolName) · \(KettuRelativeTime.string(from: rec.timestamp))")
                            .font(.system(size: 12))
                            .foregroundColor(PGTheme.tertiaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    Button(action: { engine.undoFileChange(rec) }) {
                        Text("撤销")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(PGTheme.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PGTheme.elevatedSurface)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 8)
                .overlay(
                    Rectangle()
                        .fill(PGTheme.subtleBorder)
                        .frame(height: 0.6),
                    alignment: .bottom
                )
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(dotColor: Color, title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(PGTheme.secondaryText)
            Text("\(count)")
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundColor(PGTheme.faintText)
        }
        .padding(.bottom, 2)
    }

    private func taskRow(
        icon: String,
        iconColor: Color,
        title: String,
        tag: String,
        tagColor: Color,
        detail: String,
        timeText: String,
        workspaceTag: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(iconColor)
                    .frame(width: 24, height: 24)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(1)
                        Spacer()
                        Text(timeText)
                            .font(.system(size: 11.5))
                            .foregroundColor(PGTheme.faintText)
                    }

                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Text(tag)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(tagColor)
                            Text("·")
                                .foregroundColor(PGTheme.faintText)
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundColor(PGTheme.tertiaryText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        HStack(spacing: 3) {
                            Image(systemName: "folder")
                                .font(.system(size: 9.5))
                            Text(workspaceTag)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(PGTheme.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(PGTheme.elevatedSurface)
                        .cornerRadius(6)
                    }
                }
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .overlay(
                Rectangle()
                    .fill(PGTheme.subtleBorder)
                    .frame(height: 0.6),
                alignment: .bottom
            )
        }
        .buttonStyle(.plain)
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(PGTheme.faintText)
            Text("当前暂无待处理任务")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(PGTheme.secondaryText)
            Text("审批请求、Agent 追问、运行状态、异常中断与可撤销的文件变更都会集中汇总于此。")
                .font(.caption)
                .foregroundColor(PGTheme.tertiaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    private func planIcon(_ status: PlanStepStatus) -> String {
        switch status {
        case .pending: return "circle"
        case .inProgress: return "arrow.triangle.2.circlepath.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func planColor(_ status: PlanStepStatus) -> Color {
        switch status {
        case .pending: return PGTheme.faintText
        case .inProgress: return PGTheme.controlBlue
        case .done: return PGTheme.accentEmerald
        case .failed: return PGTheme.dangerStrong
        }
    }

    private func planStatusLabel(_ status: PlanStepStatus) -> String {
        switch status {
        case .pending: return "待执行"
        case .inProgress: return "进行中"
        case .done: return "已完成"
        case .failed: return "失败"
        }
    }
}
