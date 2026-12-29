import Foundation
import Combine
import UIKit

/// Central state store & autonomous ReAct Agent execution engine for PocketGravity.
@MainActor
final class AgentEngine: ObservableObject {
    @Published var profiles: [ProviderProfile]
    @Published var settings: AppSettings
    @Published var sessions: [ConversationSession]
    @Published var activeSessionID: UUID
    @Published var skills: [AgentSkill]

    @Published var isRunning: Bool = false
    @Published var liveFocusText: String = ""
    @Published var pendingApproval: PendingToolApproval?
    @Published var bannerError: String?

    @Published var workspaces: [String] = ["Default"]
    @Published var currentWorkspaceFiles: [WorkspaceFileEntry] = []

    private var runTask: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var pendingForegroundResumeSessionID: UUID?

    init() {
        let loadedSettings = StorageService.shared.loadSettings()
        let loadedProfiles = StorageService.shared.loadProfiles()
        var loadedSessions = StorageService.shared.loadSessions()
        let loadedSkills = SkillManager.shared.syncAndLoadSkills(existing: StorageService.shared.loadSkills())

        if loadedSessions.isEmpty {
            loadedSessions = [ConversationSession(title: "新对话", workspaceName: "Default", mode: .agent)]
        }

        var finalSettings = loadedSettings
        if finalSettings.activeProfileID == nil || !loadedProfiles.contains(where: { $0.id == finalSettings.activeProfileID }) {
            finalSettings.activeProfileID = loadedProfiles.first?.id
        }

        self.settings = finalSettings
        self.profiles = loadedProfiles
        self.sessions = loadedSessions
        self.activeSessionID = loadedSessions[0].id
        self.skills = loadedSkills

        StorageService.shared.saveSkills(loadedSkills)
        StorageService.shared.saveProfiles(loadedProfiles)
        StorageService.shared.saveSettings(finalSettings)
        refreshWorkspaceData()

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleDidBecomeActive()
            }
            .store(in: &cancellables)
    }

    private func handleDidBecomeActive() {
        guard !isRunning, let resumeID = pendingForegroundResumeSessionID else { return }
        pendingForegroundResumeSessionID = nil
        if activeSessionID == resumeID {
            bannerError = nil
            startAgentLoop()
        }
    }

    // MARK: - Computed Properties

    var activeProfile: ProviderProfile {
        if let id = settings.activeProfileID, let found = profiles.first(where: { $0.id == id }) {
            return found
        }
        return profiles.first ?? ProviderProfile.openAIPreset()
    }

    var activeSessionIndex: Int {
        sessions.firstIndex(where: { $0.id == activeSessionID }) ?? 0
    }

    var activeSession: ConversationSession {
        get { sessions[activeSessionIndex] }
        set {
            sessions[activeSessionIndex] = newValue
            persistSessions()
        }
    }

    var activeWorkspaceName: String {
        activeSession.workspaceName
    }

    // MARK: - Session Management

    func createNewSession(workspace: String? = nil, mode: AgentMode? = nil) {
        stopGenerating()
        let ws = workspace ?? activeWorkspaceName
        let m = mode ?? activeSession.mode
        let session = ConversationSession(title: "新对话", workspaceName: ws, mode: m)
        sessions.insert(session, at: 0)
        activeSessionID = session.id
        persistSessions()
        refreshWorkspaceData()
    }

    func selectSession(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        stopGenerating()
        activeSessionID = id
        refreshWorkspaceData()
    }

    func deleteSession(_ id: UUID) {
        if activeSessionID == id {
            stopGenerating()
        }
        sessions.removeAll { $0.id == id }
        if sessions.isEmpty {
            let fresh = ConversationSession(title: "新对话", workspaceName: "Default", mode: .agent)
            sessions = [fresh]
            activeSessionID = fresh.id
        } else if !sessions.contains(where: { $0.id == activeSessionID }) {
            activeSessionID = sessions[0].id
        }
        persistSessions()
        refreshWorkspaceData()
    }

    func renameSession(_ id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = trimmed
        persistSessions()
    }

    func setActiveMode(_ mode: AgentMode) {
        var s = activeSession
        s.mode = mode
        activeSession = s
    }

    func switchWorkspace(to name: String) {
        let safe = WorkspaceManager.shared.sanitizeWorkspaceName(name)
        _ = WorkspaceManager.shared.workspaceURL(named: safe)
        var s = activeSession
        s.workspaceName = safe
        activeSession = s
        refreshWorkspaceData()
    }

    func createWorkspace(named rawName: String) {
        let safe = WorkspaceManager.shared.sanitizeWorkspaceName(rawName)
        _ = WorkspaceManager.shared.workspaceURL(named: safe)
        switchWorkspace(to: safe)
    }

    func refreshWorkspaceData() {
        workspaces = WorkspaceManager.shared.listWorkspaces()
        currentWorkspaceFiles = (try? WorkspaceManager.shared.listFiles(workspace: activeWorkspaceName)) ?? []
    }

    func exportActiveSessionMarkdown() -> String {
        let session = activeSession
        var lines: [String] = [
            "# \(session.title)",
            "- 工作区：\(session.workspaceName)",
            "- 模式：\(session.mode.displayName)",
            ""
        ]
        for msg in session.messages {
            switch msg.role {
            case .user:
                lines.append("## 用户\n\n\(msg.content)\n")
            case .assistant:
                lines.append("## PocketGravity\n")
                if !msg.reasoning.isEmpty {
                    lines.append("<details><summary>思考过程</summary>\n\n\(msg.reasoning)\n</details>\n")
                }
                if !msg.toolCalls.isEmpty {
                    for tc in msg.toolCalls {
                        lines.append("> 工具 `\(tc.toolName)` (\(tc.status.rawValue)): \(tc.output.prefix(300))\n")
                    }
                }
                if !msg.content.isEmpty {
                    lines.append("\(msg.content)\n")
                }
            default:
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Profiles & Settings

    func saveProfile(_ profile: ProviderProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        StorageService.shared.saveProfiles(profiles)
    }

    func selectProfile(_ id: UUID) {
        settings.activeProfileID = id
        StorageService.shared.saveSettings(settings)
    }

    func setActiveReasoningEffort(_ effort: ReasoningEffort) {
        var updated = activeProfile
        updated.reasoningEffort = effort
        saveProfile(updated)
    }

    func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        SecureVault.shared.clearSecrets(for: id)
        profiles.removeAll { $0.id == id }
        if settings.activeProfileID == id {
            settings.activeProfileID = profiles.first?.id
        }
        StorageService.shared.saveProfiles(profiles)
        StorageService.shared.saveSettings(settings)
    }

    func saveSettings() {
        StorageService.shared.saveSettings(settings)
    }

    // MARK: - Skills (SKILL.md Integration)

    func rescanSkills() {
        skills = SkillManager.shared.syncAndLoadSkills(existing: skills)
        StorageService.shared.saveSkills(skills)
    }

    func saveSkill(_ skill: AgentSkill) {
        let persisted = SkillManager.shared.saveSkill(skill)
        if let idx = skills.firstIndex(where: { $0.id == persisted.id || $0.effectiveSlug == persisted.effectiveSlug }) {
            skills[idx] = persisted
        } else {
            skills.insert(persisted, at: 0)
        }
        StorageService.shared.saveSkills(skills)
    }

    func deleteSkill(_ skill: AgentSkill) {
        SkillManager.shared.deleteSkill(skill)
        skills.removeAll { $0.id == skill.id }
        StorageService.shared.saveSkills(skills)
    }

    func toggleSkill(_ id: UUID) {
        guard let idx = skills.firstIndex(where: { $0.id == id }) else { return }
        skills[idx].isEnabled.toggle()
        StorageService.shared.saveSkills(skills)
    }

    func toggleSkillPin(_ id: UUID) {
        guard let idx = skills.firstIndex(where: { $0.id == id }) else { return }
        skills[idx].alwaysInjectFullBody.toggle()
        StorageService.shared.saveSkills(skills)
    }

    func importSkill(fromFileURL url: URL) throws -> AgentSkill {
        let imported = try SkillManager.shared.importFromFileURL(url)
        upsertSkill(imported)
        return imported
    }

    func importSkill(fromRemoteURL urlString: String) async throws -> AgentSkill {
        let imported = try await SkillManager.shared.importFromRemoteURL(urlString)
        upsertSkill(imported)
        return imported
    }

    func importSkill(fromMarkdown raw: String, fallbackName: String) throws -> AgentSkill {
        let imported = try SkillManager.shared.importFromRawMarkdown(raw, fallbackName: fallbackName)
        upsertSkill(imported)
        return imported
    }

    private func upsertSkill(_ skill: AgentSkill) {
        if let idx = skills.firstIndex(where: { $0.effectiveSlug == skill.effectiveSlug }) {
            skills[idx] = skill
        } else {
            skills.insert(skill, at: 0)
        }
        StorageService.shared.saveSkills(skills)
    }

    // MARK: - Approval Handling

    func resolveToolApproval(approved: Bool) {
        pendingApproval = nil
        approvalContinuation?.resume(returning: approved)
        approvalContinuation = nil
    }

    private func waitForUserApproval(toolCallID: String, toolName: String, displayTitle: String, argsJSON: String) async -> Bool {
        let pretty = AgentToolRegistry.shared.prettyJSON(argsJSON)
        pendingApproval = PendingToolApproval(
            toolCallID: toolCallID,
            toolName: toolName,
            displayTitle: displayTitle,
            argumentsPretty: pretty
        )
        triggerHaptic(.medium)
        BackgroundExecutionManager.shared.notifyIfInBackground(
            title: "PocketGravity 等待确认",
            body: "Agent 请求执行：\(displayTitle)",
            enabled: settings.notifyOnBackgroundComplete
        )
        return await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
        }
    }

    // MARK: - Send & Autonomous Agent Loop

    func sendUserMessage(text: String, attachments: [MessageAttachment] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard !isRunning else { return }

        bannerError = nil
        let userMsg = ChatMessage(role: .user, content: trimmed, attachments: attachments)

        var session = activeSession
        if session.messages.isEmpty && session.title == "新对话" {
            let candidate = trimmed.isEmpty ? "图片分析" : trimmed
            session.title = String(candidate.prefix(24))
        }
        session.messages.append(userMsg)
        session.updatedAt = Date()
        activeSession = session

        triggerHaptic(.light)
        startAgentLoop()
    }

    func regenerateLastResponse() {
        guard !isRunning else { return }
        var session = activeSession
        while let last = session.messages.last, last.role == .assistant || last.role == .tool {
            session.messages.removeLast()
        }
        guard !session.messages.isEmpty else { return }
        activeSession = session
        startAgentLoop()
    }

    func stopGenerating() {
        pendingForegroundResumeSessionID = nil
        runTask?.cancel()
        runTask = nil
        if let cont = approvalContinuation {
            approvalContinuation = nil
            pendingApproval = nil
            cont.resume(returning: false)
        }
        isRunning = false
        liveFocusText = ""
        BackgroundExecutionManager.shared.endExecution()
        finalizeStreamingFlags()
    }

    private func startAgentLoop() {
        let sessionID = activeSessionID
        let profile = activeProfile
        let currentSettings = settings
        let currentSkills = skills

        pendingForegroundResumeSessionID = nil
        isRunning = true
        liveFocusText = "正在思考与规划..."
        BackgroundExecutionManager.shared.beginExecution(keepAliveAudio: currentSettings.keepAliveInBackground)
        if currentSettings.notifyOnBackgroundComplete {
            BackgroundExecutionManager.shared.requestNotificationPermissionIfNeeded()
        }

        runTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                self.isRunning = false
                self.liveFocusText = ""
                BackgroundExecutionManager.shared.endExecution()
                self.finalizeStreamingFlags()
                self.persistSessions()
                self.refreshWorkspaceData()
            }

            let maxSteps = max(1, min(30, currentSettings.maxAgentSteps))

            for step in 1...maxSteps {
                if Task.isCancelled { break }
                guard let sessionIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { break }

                let mode = self.sessions[sessionIdx].mode
                let workspace = self.sessions[sessionIdx].workspaceName
                let enabledSkills = currentSkills.filter { $0.isEnabled }
                let toolsSchema: [[String: Any]]? = (mode == .agent && profile.supportsTools)
                    ? AgentToolRegistry.shared.openAIToolsSchema(settings: currentSettings, hasEnabledSkills: !enabledSkills.isEmpty)
                    : nil

                let instructionsText = self.buildSystemPrompt(
                    workspace: workspace,
                    mode: mode,
                    settings: currentSettings,
                    skills: enabledSkills
                )
                let inputItems = self.buildResponsesInputPayload(
                    session: self.sessions[sessionIdx],
                    profile: profile
                )

                // Append placeholder assistant message for live streaming
                let assistantMsg = ChatMessage(role: .assistant, content: "", isStreaming: true)
                self.sessions[sessionIdx].messages.append(assistantMsg)
                let msgIdx = self.sessions[sessionIdx].messages.count - 1

                if step == 1 {
                    self.liveFocusText = mode == .agent ? "Agent 正在推理..." : "正在生成回复..."
                } else {
                    self.liveFocusText = "Agent 正在整合工具结果（第 \(step) 步）..."
                }

                // Accumulators for streamed tool calls
                var toolBuilders: [Int: (id: String, name: String, args: String)] = [:]
                var rawContentAccumulator = ""
                var explicitReasoningAccumulator = ""

                do {
                    let stream = OpenAIClient.shared.streamResponse(
                        profile: profile,
                        instructions: instructionsText,
                        inputItems: inputItems,
                        toolsPayload: toolsSchema
                    )

                    for try await event in stream {
                        if Task.isCancelled { break }
                        guard let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                              msgIdx < self.sessions[sIdx].messages.count else { break }

                        switch event {
                        case .reasoning(let chunk):
                            explicitReasoningAccumulator += chunk
                            self.sessions[sIdx].messages[msgIdx].reasoning = explicitReasoningAccumulator

                        case .content(let chunk):
                            rawContentAccumulator += chunk
                            let split = Self.splitInlineThinkTags(rawContentAccumulator)
                            self.sessions[sIdx].messages[msgIdx].content = split.visible
                            if !split.thought.isEmpty && explicitReasoningAccumulator.isEmpty {
                                self.sessions[sIdx].messages[msgIdx].reasoning = split.thought
                            }

                        case .toolCallDelta(let delta):
                            var builder = toolBuilders[delta.index] ?? (id: "call_\(UUID().uuidString.prefix(8))", name: "", args: "")
                            if let id = delta.id, !id.isEmpty { builder.id = id }
                            if let name = delta.name, !name.isEmpty { builder.name += name }
                            if let args = delta.argumentsChunk, !args.isEmpty { builder.args += args }
                            toolBuilders[delta.index] = builder

                            let liveRecords = toolBuilders.keys.sorted().map { k -> ToolCallRecord in
                                let b = toolBuilders[k]!
                                return ToolCallRecord(
                                    id: b.id,
                                    toolName: b.name.isEmpty ? "preparing_tool" : b.name,
                                    argumentsJSON: b.args,
                                    status: .running
                                )
                            }
                            self.sessions[sIdx].messages[msgIdx].toolCalls = liveRecords

                        case .toolCallComplete(let complete):
                            toolBuilders[complete.index] = (
                                id: complete.id,
                                name: complete.name,
                                args: complete.fullArguments
                            )
                            let liveRecords = toolBuilders.keys.sorted().map { k -> ToolCallRecord in
                                let b = toolBuilders[k]!
                                return ToolCallRecord(
                                    id: b.id,
                                    toolName: b.name.isEmpty ? "preparing_tool" : b.name,
                                    argumentsJSON: b.args,
                                    status: .running
                                )
                            }
                            self.sessions[sIdx].messages[msgIdx].toolCalls = liveRecords

                        case .retrying(let attempt, let maxAttempts, let reason):
                            self.liveFocusText = "连接波动（\(reason)），正在自动重连 \(attempt)/\(maxAttempts)..."

                        case .finished:
                            break
                        }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    let isTransient = OpenAIClient.isTransientNetworkInterruption(error)
                    let inBg = BackgroundExecutionManager.shared.isInBackground
                    let noOutputYet = rawContentAccumulator.isEmpty && explicitReasoningAccumulator.isEmpty && toolBuilders.isEmpty

                    if isTransient && inBg && noOutputYet {
                        // Drop empty placeholder and auto-resume cleanly as soon as user returns to foreground
                        if let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                           msgIdx < self.sessions[sIdx].messages.count {
                            self.sessions[sIdx].messages.remove(at: msgIdx)
                        }
                        self.pendingForegroundResumeSessionID = sessionID
                        self.bannerError = "后台期间网络闪断，切回前台将自动续连重试..."
                        break
                    }

                    let detailed = OpenAIClient.detailedErrorDescription(error)
                    self.bannerError = detailed
                    if let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                       msgIdx < self.sessions[sIdx].messages.count {
                        self.sessions[sIdx].messages[msgIdx].isStreaming = false
                        if self.sessions[sIdx].messages[msgIdx].content.isEmpty {
                            self.sessions[sIdx].messages[msgIdx].content = "请求失败：\(detailed)"
                        } else if isTransient {
                            self.sessions[sIdx].messages[msgIdx].content += "\n\n*(网络连接中断，可点下方「重新生成」或发消息让 Agent 继续)*"
                        }
                    }
                    break
                }

                guard let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                      msgIdx < self.sessions[sIdx].messages.count else { break }

                self.sessions[sIdx].messages[msgIdx].isStreaming = false
                self.sessions[sIdx].updatedAt = Date()

                // If no tool calls, agent turn is complete!
                let orderedCalls = toolBuilders.keys.sorted().compactMap { key -> (id: String, name: String, args: String)? in
                    guard let b = toolBuilders[key], !b.name.isEmpty else { return nil }
                    return b
                }

                if orderedCalls.isEmpty || Task.isCancelled {
                    if !Task.isCancelled {
                        self.triggerHaptic(.light)
                        let preview = self.sessions[sIdx].messages[msgIdx].content.trimmingCharacters(in: .whitespacesAndNewlines)
                        BackgroundExecutionManager.shared.notifyIfInBackground(
                            title: "PocketGravity 已完成回答",
                            body: preview.isEmpty ? "Agent 任务已执行完毕，点击查看结果。" : preview,
                            enabled: currentSettings.notifyOnBackgroundComplete
                        )
                    }
                    break
                }

                // Execute every tool call requested by the model
                for (tcPosition, call) in orderedCalls.enumerated() {
                    if Task.isCancelled { break }

                    var record = ToolCallRecord(
                        id: call.id,
                        toolName: call.name,
                        argumentsJSON: call.args.isEmpty ? "{}" : call.args,
                        status: .running,
                        startedAt: Date()
                    )
                    self.updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: tcPosition, record: record)

                    // Check Approval Policy
                    if AgentToolRegistry.shared.requiresApproval(toolName: call.name, policy: currentSettings.approvalPolicy) {
                        record.status = .awaitingApproval
                        self.liveFocusText = "等待你确认工具：\(record.displayTitle)"
                        self.updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: tcPosition, record: record)

                        let approved = await self.waitForUserApproval(
                            toolCallID: record.id,
                            toolName: record.toolName,
                            displayTitle: record.displayTitle,
                            argsJSON: record.argumentsJSON
                        )

                        if !approved {
                            record.status = .rejected
                            record.isError = true
                            record.output = "用户拒绝了本次工具执行请求。"
                            record.finishedAt = Date()
                            self.updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: tcPosition, record: record)

                            let toolMsg = ChatMessage(
                                role: .tool,
                                content: record.output,
                                toolCallID: record.id,
                                toolName: record.toolName
                            )
                            self.appendMessage(toolMsg, toSession: sessionID)
                            continue
                        }

                        record.status = .running
                        record.startedAt = Date()
                        self.updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: tcPosition, record: record)
                    }

                    self.liveFocusText = AgentToolRegistry.shared.focusLabel(for: call.name)

                    let result = await AgentToolRegistry.shared.execute(
                        toolName: call.name,
                        argumentsJSON: record.argumentsJSON,
                        workspace: workspace,
                        settings: currentSettings,
                        skills: currentSkills
                    )

                    record.output = result.output
                    record.isError = result.isError
                    record.status = result.isError ? .failed : .completed
                    record.finishedAt = Date()
                    self.updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: tcPosition, record: record)

                    if let newPlan = result.updatedPlan,
                       let idxNow = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                        self.sessions[idxNow].planSteps = newPlan
                    }
                    if result.didModifyWorkspace {
                        self.refreshWorkspaceData()
                    }

                    let toolMsg = ChatMessage(
                        role: .tool,
                        content: result.output,
                        toolCallID: record.id,
                        toolName: record.toolName
                    )
                    self.appendMessage(toolMsg, toSession: sessionID)
                }

                self.persistSessions()
            }
        }
    }

    private func updateToolRecord(sessionID: UUID, msgIdx: Int, tcPosition: Int, record: ToolCallRecord) {
        guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
              msgIdx < sessions[sIdx].messages.count else { return }
        if tcPosition < sessions[sIdx].messages[msgIdx].toolCalls.count {
            sessions[sIdx].messages[msgIdx].toolCalls[tcPosition] = record
        } else {
            sessions[sIdx].messages[msgIdx].toolCalls.append(record)
        }
    }

    private func appendMessage(_ msg: ChatMessage, toSession sessionID: UUID) {
        guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[sIdx].messages.append(msg)
        sessions[sIdx].updatedAt = Date()
    }

    private func finalizeStreamingFlags() {
        for sIdx in sessions.indices {
            for mIdx in sessions[sIdx].messages.indices where sessions[sIdx].messages[mIdx].isStreaming {
                sessions[sIdx].messages[mIdx].isStreaming = false
            }
        }
    }

    private func persistSessions() {
        StorageService.shared.saveSessions(sessions)
    }

    // MARK: - System Prompt & OpenAI Payload Builder

    private func buildSystemPrompt(
        workspace: String,
        mode: AgentMode,
        settings: AppSettings,
        skills: [AgentSkill]
    ) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm (EEEE, zzz)"
        fmt.locale = Locale(identifier: "zh_CN")
        let nowString = fmt.string(from: Date())

        var parts: [String] = []

        if !settings.systemPromptOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(settings.systemPromptOverride)
        } else if mode == .agent {
            parts.append("""
            你是 PocketGravity，一款运行在用户 iPhone 上的 Antigravity 风格自主智能体（Mobile AI Agent）。
            你的目标是高效、严谨、主动地帮用户完成联网调研、代码与文档编写、数据运算和移动自动化任务。

            工作准则：
            1. 遇到实时资讯、最新技术、事实核查问题，先调用 `web_search` 搜索，再用 `fetch_url` 深入阅读高价值网页正文后给出带来源链接的结论。
            2. 遇到多步骤复杂任务，先调用 `update_plan` 列出简洁任务清单并在推进过程中及时更新状态。
            3. 需要精确数学运算、JSON/CSV 处理或算法验证时，主动调用 `run_javascript` 在本地沙盒算出确切结果。
            4. 产出长报告、代码、或交互式网页/可视化图表时，可用 `write_file` 保存到工作区（HTML 文件支持在 App 内直接可视化预览）。
            5. 保持回复清晰、结构化、简洁，避免无意义废话。
            """)
        } else {
            parts.append("你是 PocketGravity 智能助手，请使用清晰、准确、简洁的中文回答用户问题。")
        }

        parts.append("当前设备本地时间：\(nowString)\n当前活跃工作区：\(workspace)")

        if mode == .agent && settings.workspaceToolsEnabled {
            let files = (try? WorkspaceManager.shared.listFiles(workspace: workspace)) ?? []
            if !files.isEmpty {
                let preview = files.prefix(20).map { $0.relativePath }.joined(separator: ", ")
                parts.append("当前工作区文件概览：\(preview)")
            }
        }

        // Antigravity-compatible <available_skills> progressive disclosure + pinned skills
        if !skills.isEmpty {
            if mode == .agent {
                var skillLines: [String] = [
                    "<available_skills>",
                    "如果用户任务与下列任意技能相关，你必须先调用 `read_skill` 工具加载对应技能的完整 SKILL.md 指南再执行："
                ]
                for skill in skills {
                    let refNote = skill.referenceFiles.isEmpty ? "" : " [参考文件: \(skill.referenceFiles.joined(separator: ", "))]"
                    skillLines.append("- \(skill.effectiveSlug) (\(skill.name)): \(skill.summary)\(refNote)")
                }
                skillLines.append("</available_skills>")
                parts.append(skillLines.joined(separator: "\n"))
            }

            let pinned = skills.filter { $0.alwaysInjectFullBody }
            if !pinned.isEmpty {
                var pinnedBlock = ["<pinned_skills>"]
                for skill in pinned {
                    pinnedBlock.append("## \(skill.name) (\(skill.effectiveSlug))\n\(skill.instructions)")
                }
                pinnedBlock.append("</pinned_skills>")
                parts.append(pinnedBlock.joined(separator: "\n\n"))
            }
        }

        if settings.memoryEnabled {
            let mem = WorkspaceManager.shared.readMemory().trimmingCharacters(in: .whitespacesAndNewlines)
            if !mem.isEmpty {
                parts.append("<user_memory>\n\(String(mem.prefix(2500)))\n</user_memory>")
            }
        }

        return parts.joined(separator: "\n\n")
    }

    private func buildResponsesInputPayload(
        session: ConversationSession,
        profile: ProviderProfile
    ) -> [[String: Any]] {
        var inputItems: [[String: Any]] = []

        // Keep recent context window manageable on mobile while preserving strict tool call/output pairing
        let recentMessages = Array(session.messages.suffix(48))

        // Collect tool call IDs that actually have matching outputs inside this slice
        let availableOutputIDs: Set<String> = Set(recentMessages.compactMap { msg in
            msg.role == .tool ? msg.toolCallID : nil
        })
        var emittedCallIDs = Set<String>()

        for msg in recentMessages {
            switch msg.role {
            case .system:
                if !msg.content.isEmpty {
                    inputItems.append([
                        "type": "message",
                        "role": "developer",
                        "content": [["type": "input_text", "text": msg.content]]
                    ])
                }

            case .user:
                var contentParts: [[String: Any]] = []
                if !msg.content.isEmpty {
                    contentParts.append(["type": "input_text", "text": msg.content])
                }
                if !msg.attachments.isEmpty && profile.supportsVision {
                    for att in msg.attachments where att.kind == .image {
                        contentParts.append([
                            "type": "input_image",
                            "image_url": "data:\(att.mimeType);base64,\(att.base64Data)"
                        ])
                    }
                }
                if !contentParts.isEmpty {
                    inputItems.append([
                        "type": "message",
                        "role": "user",
                        "content": contentParts
                    ])
                }

            case .assistant:
                // Skip previous local error banners from polluting API conversation history
                if !msg.content.isEmpty && !msg.content.hasPrefix("请求失败：") {
                    inputItems.append([
                        "type": "message",
                        "role": "assistant",
                        "content": [["type": "output_text", "text": msg.content]]
                    ])
                }
                // Only emit function_call items whose call_id has a matching function_call_output
                for tc in msg.toolCalls where availableOutputIDs.contains(tc.id) {
                    emittedCallIDs.insert(tc.id)
                    inputItems.append([
                        "type": "function_call",
                        "call_id": tc.id,
                        "name": tc.toolName,
                        "arguments": tc.argumentsJSON.isEmpty ? "{}" : tc.argumentsJSON
                    ])
                }

            case .tool:
                if let callID = msg.toolCallID, emittedCallIDs.contains(callID) {
                    inputItems.append([
                        "type": "function_call_output",
                        "call_id": callID,
                        "output": msg.content
                    ])
                }
            }
        }

        return inputItems
    }

    // MARK: - Inline <think> Parser & Haptics

    private static func splitInlineThinkTags(_ raw: String) -> (thought: String, visible: String) {
        guard raw.contains("<think>") else {
            return ("", raw)
        }
        var thoughtParts: [String] = []
        var visible = ""
        var cursor = raw.startIndex

        while cursor < raw.endIndex {
            if let openRange = raw.range(of: "<think>", range: cursor..<raw.endIndex) {
                visible += raw[cursor..<openRange.lowerBound]
                if let closeRange = raw.range(of: "</think>", range: openRange.upperBound..<raw.endIndex) {
                    thoughtParts.append(String(raw[openRange.upperBound..<closeRange.lowerBound]))
                    cursor = closeRange.upperBound
                } else {
                    // Still streaming inside <think>
                    thoughtParts.append(String(raw[openRange.upperBound..<raw.endIndex]))
                    cursor = raw.endIndex
                }
            } else {
                visible += raw[cursor..<raw.endIndex]
                break
            }
        }

        return (
            thoughtParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
            visible.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard settings.hapticsEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.impactOccurred()
    }
}
