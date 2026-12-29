import SwiftUI
import UIKit

/// Kettu-inspired Home hub (iOS 15.0+ native):
/// Floating glass top chrome, editorial greeting + live telemetry, horizontal Agents squircle row,
/// and collapsible Workspaces & Sessions tree.
struct HomeView: View {
    @ObservedObject var engine: AgentEngine
    @ObservedObject private var usageTracker = UsageTracker.shared

    let onOpenSession: (UUID) -> Void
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

    private func sessions(in workspace: String) -> [ConversationSession] {
        engine.sessions
            .filter { $0.workspaceName == workspace }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            topChromeBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    greetingHeader
                    agentsStripSection
                    workspacesTreeSection

                    // Clearance for the floating glass dock & optional Needs-You bar
                    Color.clear.frame(height: 120)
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

    // MARK: - Top Floating Chrome (Avatar + Filter Pill | Overview Badge + Search)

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
                    badgeCount: engine.needsUserAttentionCount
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

    // MARK: - Editorial Greeting & Live Status Strip

    private var greetingHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(KettuRelativeTime.greeting())
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(PGTheme.primaryText)

            HStack(spacing: 10) {
                if engine.needsUserAttentionCount > 0 {
                    Button(action: { onOpenSession(engine.activeSessionID) }) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(PGTheme.foxOrange)
                            Text("\(engine.needsUserAttentionCount) 待你确认")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(PGTheme.attentionText)
                        }
                    }
                    .buttonStyle(.plain)

                    Text("·")
                        .foregroundColor(PGTheme.faintText)
                }

                if engine.isRunning {
                    Button(action: { onOpenSession(engine.activeSessionID) }) {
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

                    Text("·")
                        .foregroundColor(PGTheme.faintText)
                }

                Text("\(engine.sessions.count) 个会话")
                    .font(.system(size: 13.5))
                    .foregroundColor(PGTheme.tertiaryText)

                if usageTracker.todayRecord.totalTokens > 0 {
                    Text("·")
                        .foregroundColor(PGTheme.faintText)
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

    // MARK: - Horizontal Agents Squircle Row (Kettu "Bots" Strip)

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
                                            .fill(engine.needsUserAttentionCount > 0 ? PGTheme.attentionDot : PGTheme.onlineGreen)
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

    // MARK: - Grouped Workspaces & Sessions Tree (Kettu "Projects" List)

    private var workspacesTreeSection: some View {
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

            // Local Workbench Status Sub-Header (mirrors Kettu's "MacBook Pro · Online")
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
                    workspaceGroupBlock(workspace: ws, colorIndex: idx)
                }
            }
        }
    }

    private func workspaceGroupBlock(workspace: String, colorIndex: Int) -> some View {
        let wsSessions = sessions(in: workspace)
        let isCollapsed = collapsedWorkspaces.contains(workspace)
        let latestSession = wsSessions.first
        let hasActiveNeedsYou = engine.needsUserAttentionCount > 0 && engine.activeWorkspaceName == workspace
        let hasActiveRunning = engine.isRunning && engine.activeWorkspaceName == workspace
        let folderTint = colorIndex == 0 ? PGTheme.folderBlue : PGTheme.presetColor(for: colorIndex)

        return VStack(alignment: .leading, spacing: 2) {
            // Workspace Row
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
                            if hasActiveNeedsYou {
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

                            if hasActiveNeedsYou {
                                Text("等待确认 · \(engine.needsUserAttentionSummary)")
                                    .font(.system(size: 13))
                                    .foregroundColor(PGTheme.attentionText)
                                    .lineLimit(1)
                            } else if hasActiveRunning {
                                HStack(spacing: 4) {
                                    Image(systemName: "sparkle")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(PGTheme.foxOrange)
                                    Text(engine.liveFocusText.isEmpty ? "Agent 运行中..." : engine.liveFocusText)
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

            // Expanded Session Rows under this Workspace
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
        let isCurrent = session.id == engine.activeSessionID
        let isWaitingHere = isCurrent && engine.needsUserAttentionCount > 0
        let isRunningHere = isCurrent && engine.isRunning

        return Button(action: {
            onOpenSession(session.id)
        }) {
            HStack(spacing: 10) {
                if isWaitingHere {
                    Circle()
                        .fill(PGTheme.attentionDot)
                        .frame(width: 7, height: 7)
                } else if isRunningHere {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else {
                    Circle()
                        .fill(isCurrent ? PGTheme.controlBlue : PGTheme.strongBorder)
                        .frame(width: 6, height: 6)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(session.title)
                            .font(.system(size: 14.5, weight: isCurrent ? .semibold : .regular))
                            .foregroundColor(PGTheme.primaryText)
                            .lineLimit(1)
                        Spacer()
                        Text(KettuRelativeTime.string(from: session.updatedAt))
                            .font(.system(size: 11.5))
                            .foregroundColor(PGTheme.faintText)
                    }

                    if isWaitingHere {
                        Text(engine.needsUserAttentionSummary)
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.attentionText)
                            .lineLimit(1)
                    } else if isRunningHere {
                        Text(engine.liveFocusText.isEmpty ? "正在思考..." : engine.liveFocusText)
                            .font(.system(size: 12.5))
                            .foregroundColor(PGTheme.secondaryText)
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

// MARK: - Global Kettu Search Sheet

struct GlobalSearchSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var engine: AgentEngine
    let onSelectSession: (UUID) -> Void

    @State private var query = ""

    private var matchedSessions: [ConversationSession] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return Array(engine.sessions.sorted { $0.updatedAt > $1.updatedAt }.prefix(12))
        }
        return engine.sessions.filter { s in
            s.title.lowercased().contains(q)
            || s.workspaceName.lowercased().contains(q)
            || s.messages.contains { $0.content.lowercased().contains(q) }
        }
    }

    private var matchedSkills: [AgentSkill] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return engine.skills.filter {
            $0.name.lowercased().contains(q) || $0.summary.lowercased().contains(q) || $0.effectiveSlug.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(PGTheme.tertiaryText)
                    TextField("搜索对话、工作区或技能...", text: $query)
                        .font(.system(size: 15))
                        .disableAutocorrection(true)
                    if !query.isEmpty {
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
                        if !matchedSessions.isEmpty {
                            Text(query.isEmpty ? "近期对话" : "匹配对话 (\(matchedSessions.count))")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(PGTheme.tertiaryText)
                                .padding(.horizontal, 16)
                                .padding(.top, 4)

                            ForEach(matchedSessions) { s in
                                Button(action: {
                                    presentationMode.wrappedValue.dismiss()
                                    onSelectSession(s.id)
                                }) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(s.title)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundColor(PGTheme.primaryText)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(KettuRelativeTime.string(from: s.updatedAt))
                                                .font(.system(size: 11.5))
                                                .foregroundColor(PGTheme.faintText)
                                        }
                                        Text("\(s.workspaceName) · \(s.previewText)")
                                            .font(.system(size: 13))
                                            .foregroundColor(PGTheme.tertiaryText)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().padding(.leading, 16)
                            }
                        }

                        if !matchedSkills.isEmpty {
                            Text("匹配技能 (\(matchedSkills.count))")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(PGTheme.tertiaryText)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)

                            ForEach(matchedSkills) { sk in
                                HStack(spacing: 10) {
                                    Image(systemName: "puzzlepiece.extension.fill")
                                        .foregroundColor(PGTheme.controlBlue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sk.name)
                                            .font(.system(size: 14.5, weight: .medium))
                                            .foregroundColor(PGTheme.primaryText)
                                        Text(sk.summary)
                                            .font(.system(size: 12.5))
                                            .foregroundColor(PGTheme.tertiaryText)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                            }
                        }

                        if matchedSessions.isEmpty && matchedSkills.isEmpty {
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
        }
        .navigationViewStyle(.stack)
    }
}
