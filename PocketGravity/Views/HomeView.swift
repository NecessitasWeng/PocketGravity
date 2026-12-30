import SwiftUI
import UIKit

/// Kettu-inspired Home hub (iOS 15.0+ native):
/// - Single-pass grouped Workspaces & Sessions (zero redundant filtering/sorting per workspace)
/// - Multi-session aware live status badges (shows which exact session is running, waiting, or has draft/queue)
/// - Debounced 250ms background GlobalSearchSheet locating exact messages & opening matched Skills directly
struct HomeView: View {
    @ObservedObject var engine: AgentEngine
    @ObservedObject private var usageTracker = UsageTracker.shared

    let onOpenSession: (UUID, UUID?) -> Void
    let onCreateSession: (String?) -> Void
    let onOpenSettings: () -> Void
    let onOpenUsage: () -> Void
    let onOpenSearch: () -> Void
    let onOpenOverview: () -> Void

    @State private var selectedWorkspaceFilter: String? = nil
    @State private var collapsedWorkspaces: Set<String> = []
    @State private var showNewWorkspaceAlert = false
    @State private var newWorkspaceDraft = ""
    @State private var renamingSession: ConversationSession? = nil
    @State private var renameDraft = ""

    private var displayedWorkspaces: [String] {
        if let filter = selectedWorkspaceFilter, engine.workspaces.contains(filter) {
            return [filter]
        }
        return engine.workspaces
    }

    /// Single-pass pre-grouped & sorted sessions map by workspace name.
    private func buildSessionsByWorkspace() -> [String: [ConversationSession]] {
        let sorted = engine.sessions.sorted { $0.updatedAt > $1.updatedAt }
        return Dictionary(grouping: sorted, by: { $0.workspaceName })
    }

    var body: some View {
        let groupedSessions = buildSessionsByWorkspace()

        VStack(spacing: 0) {
            topChromeBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    greetingHeader
                    agentsStripSection
                    workspacesTreeSection(groupedSessions: groupedSessions)

                    // Clearance for the floating glass dock & optional status bar
                    Color.clear.frame(height: 124)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }
        }
        .background(PGTheme.canvasBackground.ignoresSafeArea())
        .sheet(isPresented: $showNewWorkspaceAlert) {
            newWorkspaceSheet
        }
        .sheet(item: $renamingSession) { session in
            renameSessionSheet(session)
        }
    }

    // MARK: - Top Floating Chrome

    private var topChromeBar: some View {
        HStack(spacing: 10) {
            Button(action: onOpenSettings) {
                Image(systemName: "person.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(PGTheme.onInkFill)
                    .frame(width: 36, height: 36)
                    .background(PGTheme.inkFill)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)

            Menu {
                Button(action: { selectedWorkspaceFilter = nil }) {
                    Label("全部工作区", systemImage: selectedWorkspaceFilter == nil ? "checkmark" : "square.stack.3d.up")
                }
                Divider()
                ForEach(engine.workspaces, id: \.self) { ws in
                    Button(action: { selectedWorkspaceFilter = ws }) {
                        Label(ws, systemImage: selectedWorkspaceFilter == ws ? "checkmark" : "folder")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 12, weight: .semibold))
                    Text(selectedWorkspaceFilter ?? "全部")
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(PGTheme.tertiaryText)
                }
                .foregroundColor(PGTheme.primaryText)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    Capsule()
                        .fill(PGTheme.cardBackground.opacity(0.78))
                )
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(PGTheme.hairlineBorder, lineWidth: 0.6)
                )
            }

            Spacer()

            Button(action: onOpenOverview) {
                KettuCircleIcon(
                    systemName: "tray.full",
                    size: 36,
                    iconSize: 14,
                    badgeCount: engine.globalNeedsUserAttentionCount + engine.failedSessions.count
                )
            }
            .buttonStyle(.plain)

            Button(action: onOpenSearch) {
                KettuCircleIcon(systemName: "magnifyingglass", size: 36, iconSize: 14)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - Editorial Greeting & Live Telemetry Strip

    private var greetingHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(KettuRelativeTime.greeting())
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(PGTheme.primaryText)

            HStack(spacing: 8) {
                if let attID = engine.attentionSessionID, engine.globalNeedsUserAttentionCount > 0 {
                    Button(action: { onOpenSession(attID, nil) }) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(PGTheme.foxOrange)
                            Text("\(engine.globalNeedsUserAttentionCount) 待你确认")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(PGTheme.attentionText)
                        }
                    }
                    .buttonStyle(.plain)

                    Text("·").foregroundColor(PGTheme.faintText)
                }

                if let runID = engine.activeRunningSessionID {
                    Button(action: { onOpenSession(runID, nil) }) {
                        HStack(spacing: 4) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(PGTheme.foxOrange)
                            Text("1 运行中")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(PGTheme.primaryText)
                        }
                    }
                    .buttonStyle(.plain)

                    Text("·").foregroundColor(PGTheme.faintText)
                }

                Text("\(engine.sessions.count) 个会话")
                    .font(.system(size: 13.5))
                    .foregroundColor(PGTheme.tertiaryText)

                if usageTracker.todayRecord.totalTokens > 0 {
                    Text("·").foregroundColor(PGTheme.faintText)
                    Button(action: onOpenUsage) {
                        Text("今日 \(UsageTracker.formatTokenCount(usageTracker.todayRecord.totalTokens))")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundColor(PGTheme.tertiaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Horizontal Agents Squircle Row

    private var agentsStripSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                HStack(spacing: 6) {
                    Text("Agents")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(PGTheme.secondaryText)
                    Text("\(engine.profiles.count)")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(PGTheme.faintText)
                }
                Spacer()
                Button(action: onOpenSettings) {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(PGTheme.tertiaryText)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(engine.profiles.enumerated()), id: \.element.id) { index, profile in
                        let isActive = profile.id == engine.activeProfile.id
                        let tint = PGTheme.presetColor(for: index)

                        Button(action: {
                            if isActive {
                                onCreateSession(selectedWorkspaceFilter)
                            } else {
                                engine.selectProfile(profile.id)
                            }
                        }) {
                            VStack(spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(tint.opacity(0.18))
                                        .frame(width: 60, height: 60)
                                        .overlay(
                                            Image(systemName: agentSymbol(for: profile, index: index))
                                                .font(.system(size: 23, weight: .semibold))
                                                .foregroundColor(tint)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .stroke(isActive ? tint.opacity(0.75) : PGTheme.subtleBorder, lineWidth: isActive ? 1.6 : 0.7)
                                        )

                                    if isActive {
                                        Circle()
                                            .fill(engine.globalNeedsUserAttentionCount > 0 ? PGTheme.attentionDot : PGTheme.onlineGreen)
                                            .frame(width: 11, height: 11)
                                            .overlay(
                                                Circle()
                                                    .stroke(PGTheme.canvasBackground, lineWidth: 2)
                                            )
                                            .offset(x: 3, y: -3)
                                    }
                                }

                                Text(profile.name)
                                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                                    .foregroundColor(isActive ? PGTheme.primaryText : PGTheme.secondaryText)
                                    .lineLimit(1)
                                    .frame(width: 68)

                                Text(profile.model)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(PGTheme.faintText)
                                    .lineLimit(1)
                                    .frame(width: 68)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 3)
            }
        }
    }

    private func agentSymbol(for profile: ProviderProfile, index: Int) -> String {
        let lower = (profile.name + " " + profile.model).lowercased()
        if lower.contains("deepseek") { return "waveform.path.ecg" }
        if lower.contains("ollama") || lower.contains("local") { return "desktopcomputer" }
        if lower.contains("openrouter") { return "arrow.triangle.branch" }
        if lower.contains("kimi") || lower.contains("moon") { return "moon.stars.fill" }
        let symbols = ["sparkles", "cpu.fill", "bolt.fill", "brain", "wand.and.stars", "globe"]
        return symbols[abs(index) % symbols.count]
    }

    // MARK: - Grouped Workspaces & Sessions Tree

    private func workspacesTreeSection(groupedSessions: [String: [ConversationSession]]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Text("工作区")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(PGTheme.secondaryText)
                    Text("\(displayedWorkspaces.count)")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(PGTheme.faintText)
                }
                Spacer()
                Menu {
                    Button(action: {
                        newWorkspaceDraft = ""
                        showNewWorkspaceAlert = true
                    }) {
                        Label("新建工作区", systemImage: "folder.badge.plus")
                    }
                    Button(action: { collapsedWorkspaces.removeAll() }) {
                        Label("展开全部工作区", systemImage: "chevron.down.circle")
                    }
                    Button(action: { collapsedWorkspaces = Set(engine.workspaces) }) {
                        Label("收起全部工作区", systemImage: "chevron.up.circle")
                    }
                    Divider()
                    Button(action: onOpenUsage) {
                        Label("Token 用量统计", systemImage: "chart.bar.fill")
                    }
                    Button(action: onOpenSettings) {
                        Label("设置与模型配置", systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(PGTheme.tertiaryText)
                        .frame(width: 28, height: 28)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "iphone")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(PGTheme.tertiaryText)
                Text("本机工作台")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Text("\(engine.sessions.count)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(PGTheme.faintText)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(PGTheme.onlineGreen)
                        .frame(width: 6, height: 6)
                    Text("Online")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(PGTheme.onlineGreen)
                }
            }
            .padding(.bottom, 2)

            VStack(spacing: 4) {
                ForEach(Array(displayedWorkspaces.enumerated()), id: \.element) { idx, ws in
                    workspaceGroupBlock(workspace: ws, wsSessions: groupedSessions[ws] ?? [], colorIndex: idx)
                }
            }
        }
    }

    private func workspaceGroupBlock(workspace: String, wsSessions: [ConversationSession], colorIndex: Int) -> some View {
        let isCollapsed = collapsedWorkspaces.contains(workspace)
        let latestSession = wsSessions.first
        let waitingSession = wsSessions.first(where: {
            let rt = engine.runtime(for: $0.id)
            return rt.pendingApproval != nil || rt.pendingQuestion != nil
        })
        let runningSessionInWS = wsSessions.first(where: { engine.runtime(for: $0.id).isRunning })
        let folderTint = colorIndex == 0 ? PGTheme.folderBlue : PGTheme.presetColor(for: colorIndex)

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if isCollapsed {
                            collapsedWorkspaces.remove(workspace)
                        } else {
                            collapsedWorkspaces.insert(workspace)
                        }
                    }
                }) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(folderTint.opacity(0.14))
                                .frame(width: 32, height: 32)
                            Image(systemName: isCollapsed ? "folder" : "folder.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(folderTint)
                        }
                        .overlay(alignment: .topTrailing) {
                            if waitingSession != nil {
                                Circle()
                                    .fill(PGTheme.attentionDot)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 2, y: -2)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(workspace)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundColor(PGTheme.primaryText)
                                    .lineLimit(1)
                                Spacer()
                                if let latest = latestSession {
                                    Text(KettuRelativeTime.string(from: latest.updatedAt))
                                        .font(.system(size: 12))
                                        .foregroundColor(PGTheme.faintText)
                                }
                            }

                            if let wsWait = waitingSession {
                                let rt = engine.runtime(for: wsWait.id)
                                let detail = rt.pendingApproval?.displayTitle ?? rt.pendingQuestion?.question ?? wsWait.title
                                Text("等待确认 · \(detail)")
                                    .font(.system(size: 13))
                                    .foregroundColor(PGTheme.attentionText)
                                    .lineLimit(1)
                            } else if let wsRun = runningSessionInWS {
                                let rt = engine.runtime(for: wsRun.id)
                                HStack(spacing: 4) {
                                    Image(systemName: "sparkle")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(PGTheme.foxOrange)
                                    Text(rt.liveFocusText.isEmpty ? "Agent 运行中..." : rt.liveFocusText)
                                        .font(.system(size: 13))
                                        .foregroundColor(PGTheme.secondaryText)
                                        .lineLimit(1)
                                }
                            } else if let latest = latestSession {
                                Text("\(wsSessions.count) 个会话 · \(latest.previewText)")
                                    .font(.system(size: 13))
                                    .foregroundColor(PGTheme.tertiaryText)
                                    .lineLimit(1)
                            } else {
                                Text("暂无会话")
                                    .font(.system(size: 13))
                                    .foregroundColor(PGTheme.faintText)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: { onCreateSession(workspace) }) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(PGTheme.tertiaryText)
                        .frame(width: 28, height: 28)
                        .background(PGTheme.elevatedSurface)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 8)

            if !isCollapsed && !wsSessions.isEmpty {
                VStack(spacing: 2) {
                    ForEach(wsSessions) { session in
                        sessionChildRow(session)
                    }
                }
                .padding(.leading, 22)
                .overlay(
                    Rectangle()
                        .fill(PGTheme.subtleBorder)
                        .frame(width: 1),
                    alignment: .leading
                )
                .padding(.leading, 15)
                .padding(.bottom, 6)
            }
        }
    }

    private func sessionChildRow(_ session: ConversationSession) -> some View {
        let rt = engine.runtime(for: session.id)
        let draft = engine.draft(for: session.id)
        let hasDraft = !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty
        let isWaiting = rt.pendingApproval != nil || rt.pendingQuestion != nil
        let isCurrent = session.id == engine.activeSessionID

        return Button(action: {
            onOpenSession(session.id, nil)
        }) {
            HStack(spacing: 10) {
                if isWaiting {
                    Circle()
                        .fill(PGTheme.attentionDot)
                        .frame(width: 7, height: 7)
                } else if rt.isRunning {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else if rt.bannerError?.isEmpty == false {
                    Circle()
                        .fill(PGTheme.dangerStrong)
                        .frame(width: 7, height: 7)
                } else {
                    Circle()
                        .fill(isCurrent ? PGTheme.controlBlue : PGTheme.strongBorder)
                        .frame(width: 6, height: 6)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(session.title)
                            .font(.system(size: 14.5, weight: (isCurrent || rt.isRunning || isWaiting) ? .semibold : .regular))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(1)

                        if !rt.queuedPrompts.isEmpty {
                            Text("队列 \(rt.queuedPrompts.count)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(PGTheme.controlBlue)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PGTheme.primaryButtonBg)
                                .clipShape(Capsule())
                        } else if hasDraft {
                            Text("草稿")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(PGTheme.accentAmber)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PGTheme.warningTint)
                                .clipShape(Capsule())
                        }

                        Spacer()
                        Text(KettuRelativeTime.string(from: session.updatedAt))
                            .font(.system(size: 11.5))
                            .foregroundColor(PGTheme.faintText)
                    }

                    if let approval = rt.pendingApproval {
                        Text("待确认 · \(approval.displayTitle)")
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.attentionText)
                            .lineLimit(1)
                    } else if let q = rt.pendingQuestion {
                        Text("Agent 提问 · \(q.question)")
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.attentionText)
                            .lineLimit(1)
                    } else if rt.isRunning {
                        Text(rt.liveFocusText.isEmpty ? "正在思考..." : rt.liveFocusText)
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.secondaryText)
                            .lineLimit(1)
                    } else if let err = rt.bannerError, !err.isEmpty {
                        Text("中断 · \(err)")
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.dangerStrong)
                            .lineLimit(1)
                    } else {
                        Text(session.previewText)
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.tertiaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCurrent ? PGTheme.selectedFill.opacity(0.65) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: {
                renameDraft = session.title
                renamingSession = session
            }) {
                Label("重命名会话", systemImage: "pencil")
            }
            Button(role: .destructive, action: {
                engine.deleteSession(session.id)
            }) {
                Label("删除会话", systemImage: "trash")
            }
        }
    }

    // MARK: - Sheets

    private var newWorkspaceSheet: some View {
        NavigationView {
            Form {
                Section(header: Text("工作区名称")) {
                    TextField("例如：Research、Notes、Scripts", text: $newWorkspaceDraft)
                }
            }
            .navigationTitle("新建工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { showNewWorkspaceAlert = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("创建") {
                        engine.createWorkspace(named: newWorkspaceDraft)
                        showNewWorkspaceAlert = false
                    }
                    .disabled(newWorkspaceDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func renameSessionSheet(_ session: ConversationSession) -> some View {
        NavigationView {
            Form {
                Section(header: Text("会话名称")) {
                    TextField("输入新名称", text: $renameDraft)
                }
            }
            .navigationTitle("重命名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { renamingSession = nil }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        engine.renameSession(session.id, newTitle: renameDraft)
                        renamingSession = nil
                    }
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Debounced Background Global Search Sheet (Jump to Exact Message + Open Skills)

struct SearchSessionHit: Identifiable {
    var id: String { "\(sessionID.uuidString)-\(matchedMessageID?.uuidString ?? "title")" }
    let sessionID: UUID
    let title: String
    let workspaceName: String
    let updatedAt: Date
    let snippet: String
    let matchedMessageID: UUID?
}

struct GlobalSearchSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var engine: AgentEngine
    let onSelectSession: (UUID, UUID?) -> Void

    @State private var query = ""
    @State private var isSearching = false
    @State private var sessionHits: [SearchSessionHit] = []
    @State private var skillHits: [AgentSkill] = []
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var editingSkill: AgentSkill? = nil

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(PGTheme.tertiaryText)
                    TextField("搜索对话内容、工作区或技能...", text: $query)
                        .font(.system(size: 15))
                        .disableAutocorrection(true)
                    if isSearching {
                        ProgressView().scaleEffect(0.7)
                    } else if !query.isEmpty {
                        Button(action: { query = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(PGTheme.faintText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(PGTheme.elevatedSurface)
                .cornerRadius(12)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !sessionHits.isEmpty {
                            Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "近期对话" : "匹配对话 (\(sessionHits.count))")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(PGTheme.tertiaryText)
                                .padding(.horizontal, 16)
                                .padding(.top, 4)

                            ForEach(sessionHits) { hit in
                                Button(action: {
                                    presentationMode.wrappedValue.dismiss()
                                    onSelectSession(hit.sessionID, hit.matchedMessageID)
                                }) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(hit.title)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundColor(PGTheme.primaryText)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(KettuRelativeTime.string(from: hit.updatedAt))
                                                .font(.system(size: 11.5))
                                                .foregroundColor(PGTheme.faintText)
                                        }
                                        HStack(spacing: 5) {
                                            Text(hit.workspaceName)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(PGTheme.secondaryText)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(PGTheme.elevatedSurface)
                                                .cornerRadius(5)
                                            Text(hit.snippet)
                                                .font(.system(size: 13))
                                                .foregroundColor(PGTheme.tertiaryText)
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().padding(.leading, 16)
                            }
                        }

                        if !skillHits.isEmpty {
                            Text("匹配技能 (\(skillHits.count))")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(PGTheme.tertiaryText)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)

                            ForEach(skillHits) { sk in
                                Button(action: {
                                    editingSkill = sk
                                }) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "puzzlepiece.extension.fill")
                                            .foregroundColor(sk.isEnabled ? PGTheme.controlBlue : PGTheme.faintText)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(sk.name)
                                                    .font(.system(size: 14.5, weight: .medium))
                                                    .foregroundColor(PGTheme.primaryText)
                                                if !sk.isEnabled {
                                                    Text("未启用")
                                                        .font(.system(size: 10))
                                                        .foregroundColor(PGTheme.faintText)
                                                }
                                            }
                                            Text(sk.summary)
                                                .font(.system(size: 12.5))
                                                .foregroundColor(PGTheme.tertiaryText)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11))
                                            .foregroundColor(PGTheme.faintText)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !isSearching && sessionHits.isEmpty && skillHits.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.title2)
                                    .foregroundColor(PGTheme.faintText)
                                Text("没有找到相关记录")
                                    .font(.subheadline)
                                    .foregroundColor(PGTheme.tertiaryText)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                        }
                    }
                }
            }
            .background(PGTheme.canvasBackground.ignoresSafeArea())
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .sheet(item: $editingSkill) { sk in
                SkillEditorSheet(skill: sk) { updated in
                    engine.saveSkill(updated)
                    triggerSearch(query, immediate: true)
                }
            }
            .onAppear {
                triggerSearch(query, immediate: true)
            }
            .onChange(of: query) { newQuery in
                triggerSearch(newQuery, immediate: false)
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
        .navigationViewStyle(.stack)
    }

    private func triggerSearch(_ rawQuery: String, immediate: Bool) {
        searchTask?.cancel()
        let sessionsSnapshot = engine.sessions
        let skillsSnapshot = engine.skills
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            isSearching = false
            sessionHits = sessionsSnapshot
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(12)
                .map { s in
                    SearchSessionHit(
                        sessionID: s.id,
                        title: s.title,
                        workspaceName: s.workspaceName,
                        updatedAt: s.updatedAt,
                        snippet: s.previewText,
                        matchedMessageID: nil
                    )
                }
            skillHits = []
            return
        }

        isSearching = true
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard !Task.isCancelled else { return }

            let result = await Task.detached(priority: .userInitiated) { () -> ([SearchSessionHit], [AgentSkill]) in
                let needle = trimmed.lowercased()
                var hits: [SearchSessionHit] = []

                for s in sessionsSnapshot.sorted(by: { $0.updatedAt > $1.updatedAt }) {
                    let titleHit = s.title.lowercased().contains(needle) || s.workspaceName.lowercased().contains(needle)
                    var matchedMsg: ChatMessage? = nil
                    for msg in s.messages.reversed() where msg.role == .user || msg.role == .assistant {
                        if msg.content.lowercased().contains(needle) {
                            matchedMsg = msg
                            break
                        }
                    }

                    if let msg = matchedMsg {
                        let snippet = Self.makeExcerpt(content: msg.content, needle: needle)
                        hits.append(SearchSessionHit(
                            sessionID: s.id,
                            title: s.title,
                            workspaceName: s.workspaceName,
                            updatedAt: s.updatedAt,
                            snippet: snippet,
                            matchedMessageID: msg.id
                        ))
                    } else if titleHit {
                        hits.append(SearchSessionHit(
                            sessionID: s.id,
                            title: s.title,
                            workspaceName: s.workspaceName,
                            updatedAt: s.updatedAt,
                            snippet: s.previewText,
                            matchedMessageID: nil
                        ))
                    }
                    if hits.count >= 40 { break }
                }

                let skHits = skillsSnapshot.filter {
                    $0.name.lowercased().contains(needle)
                    || $0.summary.lowercased().contains(needle)
                    || $0.effectiveSlug.lowercased().contains(needle)
                }
                return (hits, skHits)
            }.value

            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.sessionHits = result.0
                self.skillHits = result.1
                self.isSearching = false
            }
        }
    }

    private nonisolated static func makeExcerpt(content: String, needle: String) -> String {
        let singleLine = content.replacingOccurrences(of: "\n", with: " ")
        guard let range = singleLine.range(of: needle, options: [.caseInsensitive]) else {
            return String(singleLine.prefix(80))
        }
        let start = singleLine.index(range.lowerBound, offsetBy: -18, limitedBy: singleLine.startIndex) ?? singleLine.startIndex
        let end = singleLine.index(range.upperBound, offsetBy: 48, limitedBy: singleLine.endIndex) ?? singleLine.endIndex
        let prefix = start > singleLine.startIndex ? "…" : ""
        let suffix = end < singleLine.endIndex ? "…" : ""
        return "\(prefix)\(singleLine[start..<end])\(suffix)"
    }
}
