import SwiftUI

/// Kettu-inspired Overview / Multi-Workspace Inbox (iOS 15.0+ native):
/// Solid monochrome active filter pills, "Needs you" section with fox-orange glyphs,
/// active plan steps, and recent activity across all workspaces.
struct OverviewView: View {
    @ObservedObject var engine: AgentEngine

    let onOpenSession: (UUID) -> Void
    let onOpenSettings: () -> Void
    let onOpenSearch: () -> Void

    private enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case approvals = "待确认"
        case questions = "提问"
        case plans = "计划"
        case sessions = "会话"
        var id: String { rawValue }
    }

    @State private var activeFilter: FilterTab = .all

    private var approvalCount: Int { engine.pendingApproval != nil ? 1 : 0 }
    private var questionCount: Int { engine.pendingQuestion != nil ? 1 : 0 }
    private var allPlanPairs: [(session: ConversationSession, step: PlanStep)] {
        engine.sessions.flatMap { s in
            s.planSteps.map { (session: s, step: $0) }
        }
    }
    private var sortedSessions: [ConversationSession] {
        engine.sessions.sorted { $0.updatedAt > $1.updatedAt }
    }
    private var totalBadgeCount: Int {
        approvalCount + questionCount + allPlanPairs.count + sortedSessions.count
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            filterPillsBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if shouldShowNeedsYou {
                        needsYouSection
                    }

                    if shouldShowPlans {
                        plansSection
                    }

                    if shouldShowSessions {
                        sessionsSection
                    }

                    if !shouldShowNeedsYou && !shouldShowPlans && !shouldShowSessions {
                        emptyStateView
                    }

                    Color.clear.frame(height: 120)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }
        }
        .background(PGTheme.canvasBackground.ignoresSafeArea())
    }

    private var shouldShowNeedsYou: Bool {
        let hasApproval = engine.pendingApproval != nil && (activeFilter == .all || activeFilter == .approvals)
        let hasQuestion = engine.pendingQuestion != nil && (activeFilter == .all || activeFilter == .questions)
        return hasApproval || hasQuestion
    }

    private var shouldShowPlans: Bool {
        !allPlanPairs.isEmpty && (activeFilter == .all || activeFilter == .plans)
    }

    private var shouldShowSessions: Bool {
        !sortedSessions.isEmpty && (activeFilter == .all || activeFilter == .sessions)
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

    // MARK: - Filter Pills (Kettu Screen 2 Exact Pattern)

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
        case .all: return totalBadgeCount
        case .approvals: return approvalCount
        case .questions: return questionCount
        case .plans: return allPlanPairs.count
        case .sessions: return sortedSessions.count
        }
    }

    // MARK: - Needs You Section

    private var needsYouSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(PGTheme.limitWarn)
                    .frame(width: 7, height: 7)
                Text("待你处理")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Text("\(engine.needsUserAttentionCount)")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(PGTheme.faintText)
            }
            .padding(.bottom, 2)

            if let approval = engine.pendingApproval, activeFilter == .all || activeFilter == .approvals {
                inboxRow(
                    icon: "sparkle",
                    iconColor: PGTheme.foxOrange,
                    title: "\(approval.toolName) · \(approval.displayTitle)",
                    subtitleTag: "需授权",
                    subtitleColor: PGTheme.dangerStrong,
                    subtitleBody: approval.diffSummary ?? engine.activeSession.title,
                    timeText: "现在",
                    workspaceTag: engine.activeWorkspaceName,
                    isMonospacedTitle: true,
                    action: { onOpenSession(engine.activeSessionID) }
                )
            }

            if let q = engine.pendingQuestion, activeFilter == .all || activeFilter == .questions {
                inboxRow(
                    icon: "questionmark.bubble.fill",
                    iconColor: PGTheme.controlBlue,
                    title: q.question,
                    subtitleTag: "提问",
                    subtitleColor: PGTheme.attentionText,
                    subtitleBody: q.options.isEmpty ? engine.activeSession.title : "\(q.options.count) 个预设选项",
                    timeText: "现在",
                    workspaceTag: engine.activeWorkspaceName,
                    isMonospacedTitle: false,
                    action: { onOpenSession(engine.activeSessionID) }
                )
            }
        }
    }

    // MARK: - Active Plan Steps Section

    private var plansSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(PGTheme.controlBlue)
                    .frame(width: 7, height: 7)
                Text("任务执行计划")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Text("\(allPlanPairs.count)")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(PGTheme.faintText)
            }
            .padding(.bottom, 2)

            ForEach(Array(allPlanPairs.enumerated()), id: \.offset) { _, pair in
                let step = pair.step
                inboxRow(
                    icon: planIcon(step.status),
                    iconColor: planColor(step.status),
                    title: step.title,
                    subtitleTag: planStatusLabel(step.status),
                    subtitleColor: planColor(step.status),
                    subtitleBody: pair.session.title,
                    timeText: KettuRelativeTime.string(from: pair.session.updatedAt),
                    workspaceTag: pair.session.workspaceName,
                    isMonospacedTitle: false,
                    action: { onOpenSession(pair.session.id) }
                )
            }
        }
    }

    // MARK: - Recent Sessions Stream

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(PGTheme.strongBorder)
                    .frame(width: 7, height: 7)
                Text("近期会话")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Text("\(sortedSessions.count)")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(PGTheme.faintText)
            }
            .padding(.bottom, 2)

            ForEach(sortedSessions) { session in
                let isRunningHere = engine.isRunning && session.id == engine.activeSessionID
                let toolCount = session.messages.reduce(0) { $0 + $1.toolCalls.count }
                inboxRow(
                    icon: isRunningHere ? "sun.max.fill" : "bubble.left.and.bubble.right",
                    iconColor: isRunningHere ? PGTheme.foxOrange : PGTheme.tertiaryText,
                    title: session.title,
                    subtitleTag: isRunningHere ? "运行中" : session.mode.displayName,
                    subtitleColor: isRunningHere ? PGTheme.attentionText : PGTheme.secondaryText,
                    subtitleBody: toolCount > 0 ? "已调用 \(toolCount) 次工具 · \(session.previewText)" : session.previewText,
                    timeText: KettuRelativeTime.string(from: session.updatedAt),
                    workspaceTag: session.workspaceName,
                    isMonospacedTitle: false,
                    action: { onOpenSession(session.id) }
                )
            }
        }
    }

    // MARK: - Reusable Borderless Kettu Inbox Row

    private func inboxRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitleTag: String,
        subtitleColor: Color,
        subtitleBody: String,
        timeText: String,
        workspaceTag: String,
        isMonospacedTitle: Bool,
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
                            .font(isMonospacedTitle
                                  ? .system(size: 14.5, weight: .medium, design: .monospaced)
                                  : .system(size: 15, weight: .medium))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(1)
                        Spacer()
                        Text(timeText)
                            .font(.system(size: 11.5))
                            .foregroundColor(PGTheme.faintText)
                    }

                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Text(subtitleTag)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(subtitleColor)
                            Text("·")
                                .foregroundColor(PGTheme.faintText)
                            Text(subtitleBody)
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
            Text("当前分类暂无待办")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(PGTheme.secondaryText)
            Text("所有 Agent 审批请求、追问与执行计划都会自动汇总在这里。")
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
