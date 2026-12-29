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
    @Published var currentStepIndex: Int = 0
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
        currentStepIndex = 0
        BackgroundExecutionManager.shared.endExecution()
        finalizeStreamingFlags()
    }

    /// Compacts long conversation history using the active model into a structured handoff summary,
    /// freeing context window and preventing context rot on mobile.
    func compactCurrentSession() {
        guard !isRunning else { return }
        let session = activeSession
        guard session.messages.count >= 4 else {
            bannerError = "当前对话较短，暂无需压缩上下文。"
            return
        }

        let sessionID = activeSessionID
        let profile = activeProfile
        let currentSettings = settings

        bannerError = nil
        isRunning = true
        currentStepIndex = 0
        liveFocusText = "正在压缩历史上下文 (/compact)..."
        BackgroundExecutionManager.shared.beginExecution(keepAliveAudio: currentSettings.keepAliveInBackground)

        runTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                self.isRunning = false
                self.liveFocusText = ""
                BackgroundExecutionManager.shared.endExecution()
                self.persistSessions()
            }

            let transcript = self.exportActiveSessionMarkdown()
            let compactPrompt = """
            请将以下历史对话压缩为一份精炼、高信息密度的结构化上下文交接摘要（中文，控制在 800 字以内），用于后续 Agent 继续工作：
            1. 用户的核心目标与约束偏好
            2. 已确认的关键事实、调研结论或技术决策
            3. 已创建/修改的工作区文件路径与当前状态
            4. 尚未完成的待办或下一步建议

            --- 历史记录 ---
            \(String(transcript.prefix(24000)))
            """

            let inputItems: [[String: Any]] = [
                [
                    "type": "message",
                    "role": "user",
                    "content": [["type": "input_text", "text": compactPrompt]]
                ]
            ]

            var summary = ""
            do {
                let stream = OpenAIClient.shared.streamResponse(
                    profile: profile,
                    instructions: "你是上下文压缩器，只输出干净的结构化摘要，不废话、不编造未出现的信息。",
                    inputItems: inputItems,
                    toolsPayload: nil
                )
                for try await event in stream {
                    if Task.isCancelled { break }
                    if case .content(let chunk) = event {
                        summary += chunk
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.bannerError = "压缩上下文失败：\(OpenAIClient.detailedErrorDescription(error))"
                return
            }

            let cleaned = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }

            // Preserve the most recent visible user/assistant exchange alongside the compacted summary
            let tailVisible = Array(self.sessions[sIdx].messages.filter { $0.role == .user || $0.role == .assistant }.suffix(2))
            let summaryMsg = ChatMessage(
                role: .assistant,
                content: "📦 **历史上下文已压缩摘要**\n\n\(cleaned)"
            )
            var newMessages: [ChatMessage] = [summaryMsg]
            newMessages.append(contentsOf: tailVisible)
            self.sessions[sIdx].messages = newMessages
            self.sessions[sIdx].updatedAt = Date()
            self.triggerHaptic(.light)
        }
    }

    private func startAgentLoop() {
        let sessionID = activeSessionID
        let profile = activeProfile
        let currentSettings = settings
        let currentSkills = skills

        pendingForegroundResumeSessionID = nil
        isRunning = true
        currentStepIndex = 0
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
                self.currentStepIndex = 0
                BackgroundExecutionManager.shared.endExecution()
                self.finalizeStreamingFlags()
                self.persistSessions()
                self.refreshWorkspaceData()
            }

            let maxSteps = max(1, min(30, currentSettings.maxAgentSteps))
            var callSignatureCounts: [String: Int] = [:]
            var consecutiveToolFailures = 0
            var didExhaustStepsWithTools = false

            for step in 1...maxSteps {
                if Task.isCancelled { break }
                guard let sessionIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { break }

                self.currentStepIndex = step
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
                    skills: enabledSkills,
                    planSteps: self.sessions[sessionIdx].planSteps,
                    stepInfo: mode == .agent ? (step: step, maxSteps: maxSteps) : nil
                )
                let inputItems = self.buildResponsesInputPayload(
                    session: self.sessions[sessionIdx],
                    profile: profile
                )

                let stepOutcome = await self.runSingleLLMStreamStep(
                    sessionID: sessionID,
                    profile: profile,
                    instructions: instructionsText,
                    inputItems: inputItems,
                    toolsPayload: toolsSchema,
                    focusHint: step == 1
                        ? (mode == .agent ? "Agent 正在推理与规划..." : "正在生成回复...")
                        : "Agent 正在整合工具结果（第 \(step)/\(maxSteps) 步）..."
                )

                guard stepOutcome.succeeded, let msgIdx = stepOutcome.messageIndex else {
                    break
                }

                let orderedCalls = stepOutcome.orderedToolCalls
                if orderedCalls.isEmpty || Task.isCancelled {
                    if !Task.isCancelled,
                       let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                       msgIdx < self.sessions[sIdx].messages.count {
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

                // Execute tool calls: fan out contiguous parallel-safe read-only tools concurrently via TaskGroup!
                await self.executeToolCallsBatch(
                    orderedCalls: orderedCalls,
                    sessionID: sessionID,
                    msgIdx: msgIdx,
                    workspace: workspace,
                    settings: currentSettings,
                    skills: currentSkills,
                    callSignatureCounts: &callSignatureCounts,
                    consecutiveToolFailures: &consecutiveToolFailures
                )

                self.persistSessions()

                if step == maxSteps {
                    didExhaustStepsWithTools = true
                }
            }

            // Graceful final synthesis turn if the Agent hit maxSteps right after executing tools
            if didExhaustStepsWithTools && !Task.isCancelled,
               let sessionIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                let workspace = self.sessions[sessionIdx].workspaceName
                let enabledSkills = currentSkills.filter { $0.isEnabled }
                let baseInstructions = self.buildSystemPrompt(
                    workspace: workspace,
                    mode: self.sessions[sessionIdx].mode,
                    settings: currentSettings,
                    skills: enabledSkills,
                    planSteps: self.sessions[sessionIdx].planSteps,
                    stepInfo: nil
                )
                let wrapUpInstructions = baseInstructions + "\n\n[Harness 收尾指令] 本轮已达到最大工具调用步数上限（\(maxSteps) 步），现在禁止再调用工具。请立即综合以上全部工具结果，向用户给出清晰、完整、有条理的最终回答与后续建议。"
                let inputItems = self.buildResponsesInputPayload(
                    session: self.sessions[sessionIdx],
                    profile: profile
                )
                let finalOutcome = await self.runSingleLLMStreamStep(
                    sessionID: sessionID,
                    profile: profile,
                    instructions: wrapUpInstructions,
                    inputItems: inputItems,
                    toolsPayload: nil,
                    focusHint: "已达最大步数，正在汇总最终回答..."
                )
                if finalOutcome.succeeded,
                   let msgIdx = finalOutcome.messageIndex,
                   let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                   msgIdx < self.sessions[sIdx].messages.count {
                    self.triggerHaptic(.light)
                    let preview = self.sessions[sIdx].messages[msgIdx].content.trimmingCharacters(in: .whitespacesAndNewlines)
                    BackgroundExecutionManager.shared.notifyIfInBackground(
                        title: "PocketGravity 已完成汇总",
                        body: preview.isEmpty ? "Agent 已完成本轮分析，点击查看结果。" : preview,
                        enabled: currentSettings.notifyOnBackgroundComplete
                    )
                }
            }
        }
    }

    private struct SingleStepStreamOutcome {
        let succeeded: Bool
        let messageIndex: Int?
        let orderedToolCalls: [(id: String, name: String, args: String)]
    }

    private func runSingleLLMStreamStep(
        sessionID: UUID,
        profile: ProviderProfile,
        instructions: String,
        inputItems: [[String: Any]],
        toolsPayload: [[String: Any]]?,
        focusHint: String
    ) async -> SingleStepStreamOutcome {
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
        }

        let assistantMsg = ChatMessage(role: .assistant, content: "", isStreaming: true)
        sessions[sessionIdx].messages.append(assistantMsg)
        let msgIdx = sessions[sessionIdx].messages.count - 1
        liveFocusText = focusHint

        var toolBuilders: [Int: (id: String, name: String, args: String)] = [:]
        var rawContentAccumulator = ""
        var explicitReasoningAccumulator = ""

        do {
            let stream = OpenAIClient.shared.streamResponse(
                profile: profile,
                instructions: instructions,
                inputItems: inputItems,
                toolsPayload: toolsPayload
            )

            for try await event in stream {
                if Task.isCancelled { break }
                guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                      msgIdx < sessions[sIdx].messages.count else { break }

                switch event {
                case .reasoning(let chunk):
                    explicitReasoningAccumulator += chunk
                    sessions[sIdx].messages[msgIdx].reasoning = explicitReasoningAccumulator

                case .content(let chunk):
                    rawContentAccumulator += chunk
                    let split = Self.splitInlineThinkTags(rawContentAccumulator)
                    sessions[sIdx].messages[msgIdx].content = split.visible
                    if !split.thought.isEmpty && explicitReasoningAccumulator.isEmpty {
                        sessions[sIdx].messages[msgIdx].reasoning = split.thought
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
                    sessions[sIdx].messages[msgIdx].toolCalls = liveRecords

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
                    sessions[sIdx].messages[msgIdx].toolCalls = liveRecords

                case .retrying(let attempt, let maxAttempts, let reason):
                    liveFocusText = "连接波动（\(reason)），正在自动重连 \(attempt)/\(maxAttempts)..."

                case .finished:
                    break
                }
            }
        } catch is CancellationError {
            return SingleStepStreamOutcome(succeeded: false, messageIndex: msgIdx, orderedToolCalls: [])
        } catch {
            let isTransient = OpenAIClient.isTransientNetworkInterruption(error)
            let inBg = BackgroundExecutionManager.shared.isInBackground
            let noOutputYet = rawContentAccumulator.isEmpty && explicitReasoningAccumulator.isEmpty && toolBuilders.isEmpty

            if isTransient && inBg && noOutputYet {
                if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                   msgIdx < sessions[sIdx].messages.count {
                    sessions[sIdx].messages.remove(at: msgIdx)
                }
                pendingForegroundResumeSessionID = sessionID
                bannerError = "后台期间网络闪断，切回前台将自动续连重试..."
                return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
            }

            let detailed = OpenAIClient.detailedErrorDescription(error)
            bannerError = detailed
            if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
               msgIdx < sessions[sIdx].messages.count {
                sessions[sIdx].messages[msgIdx].isStreaming = false
                if sessions[sIdx].messages[msgIdx].content.isEmpty {
                    sessions[sIdx].messages[msgIdx].content = "请求失败：\(detailed)"
                } else if isTransient {
                    sessions[sIdx].messages[msgIdx].content += "\n\n*(网络连接中断，可点下方「重新生成」或发消息让 Agent 继续)*"
                }
            }
            return SingleStepStreamOutcome(succeeded: false, messageIndex: msgIdx, orderedToolCalls: [])
        }

        guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
              msgIdx < sessions[sIdx].messages.count else {
            return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
        }

        sessions[sIdx].messages[msgIdx].isStreaming = false
        sessions[sIdx].updatedAt = Date()

        let orderedCalls = toolBuilders.keys.sorted().compactMap { key -> (id: String, name: String, args: String)? in
            guard let b = toolBuilders[key], !b.name.isEmpty else { return nil }
            return b
        }
        return SingleStepStreamOutcome(succeeded: true, messageIndex: msgIdx, orderedToolCalls: orderedCalls)
    }

    /// Executes a turn's tool calls: fans out contiguous read-only parallel-safe tools concurrently
    /// while executing mutating / interactive tools sequentially with optional approval gates & loop guards.
    private func executeToolCallsBatch(
        orderedCalls: [(id: String, name: String, args: String)],
        sessionID: UUID,
        msgIdx: Int,
        workspace: String,
        settings: AppSettings,
        skills: [AgentSkill],
        callSignatureCounts: inout [String: Int],
        consecutiveToolFailures: inout Int
    ) async {
        // Initialize all records upfront so cards render cleanly in order
        for (pos, call) in orderedCalls.enumerated() {
            let rec = ToolCallRecord(
                id: call.id,
                toolName: call.name,
                argumentsJSON: call.args.isEmpty ? "{}" : call.args,
                status: .running,
                startedAt: Date()
            )
            updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: rec)
        }

        var cursor = 0
        while cursor < orderedCalls.count {
            if Task.isCancelled { break }

            // Collect a contiguous batch of parallel-safe, non-approval tools
            var batchIndices: [Int] = []
            while cursor < orderedCalls.count {
                let c = orderedCalls[cursor]
                let safe = AgentToolRegistry.shared.isParallelSafe(toolName: c.name)
                    && !AgentToolRegistry.shared.requiresApproval(toolName: c.name, policy: settings.approvalPolicy)
                if safe {
                    batchIndices.append(cursor)
                    cursor += 1
                } else {
                    break
                }
            }

            if !batchIndices.isEmpty {
                // Separate doom-loop blocked calls from real parallel calls
                var executableBatch: [(pos: Int, call: (id: String, name: String, args: String), startedAt: Date)] = []
                var batchResults: [Int: ToolExecutionResult] = [:]

                for pos in batchIndices {
                    let call = orderedCalls[pos]
                    let normalizedArgs = call.args.isEmpty ? "{}" : call.args
                    let sig = AgentToolRegistry.shared.canonicalArgsSignature(toolName: call.name, rawJSON: normalizedArgs)
                    let seenCount = (callSignatureCounts[sig] ?? 0) + 1
                    callSignatureCounts[sig] = seenCount

                    if seenCount >= 3 {
                        batchResults[pos] = ToolExecutionResult(
                            output: "[Harness 防死循环保护] 你已连续 \(seenCount) 次使用完全相同的参数调用 `\(call.name)`。请勿重复同一调用，请更换关键词/策略或直接基于已有信息总结回复。",
                            isError: true,
                            updatedPlan: nil,
                            didModifyWorkspace: false
                        )
                    } else {
                        executableBatch.append((pos: pos, call: call, startedAt: Date()))
                    }
                }

                if executableBatch.count > 1 {
                    liveFocusText = "正在并行执行 \(executableBatch.count) 个只读工具..."
                } else if let first = executableBatch.first {
                    liveFocusText = AgentToolRegistry.shared.focusLabel(for: first.call.name)
                }

                let batchStartTime = Date()
                if !executableBatch.isEmpty {
                    let parallelResults = await withTaskGroup(of: (Int, ToolExecutionResult).self) { group -> [Int: ToolExecutionResult] in
                        for item in executableBatch {
                            let name = item.call.name
                            let rawArgs = item.call.args.isEmpty ? "{}" : item.call.args
                            let pos = item.pos
                            group.addTask {
                                let res = await AgentToolRegistry.shared.execute(
                                    toolName: name,
                                    argumentsJSON: rawArgs,
                                    workspace: workspace,
                                    settings: settings,
                                    skills: skills
                                )
                                return (pos, res)
                            }
                        }
                        var collected: [Int: ToolExecutionResult] = [:]
                        for await (pos, res) in group {
                            collected[pos] = res
                        }
                        return collected
                    }
                    for (pos, res) in parallelResults {
                        batchResults[pos] = res
                    }
                }

                // Commit tool records and append role:.tool messages strictly in deterministic order
                for pos in batchIndices {
                    let call = orderedCalls[pos]
                    let rawArgs = call.args.isEmpty ? "{}" : call.args
                    var result = batchResults[pos] ?? ToolExecutionResult(output: "工具执行被中断。", isError: true, updatedPlan: nil, didModifyWorkspace: false)

                    if result.isError {
                        consecutiveToolFailures += 1
                        if consecutiveToolFailures >= 4 {
                            result = ToolExecutionResult(
                                output: result.output + "\n\n[Harness 提示] 工具已连续失败 \(consecutiveToolFailures) 次，请调整思路、检查参数或向用户说明限制。",
                                isError: true,
                                updatedPlan: result.updatedPlan,
                                didModifyWorkspace: result.didModifyWorkspace
                            )
                        }
                    } else {
                        consecutiveToolFailures = 0
                    }

                    let rec = ToolCallRecord(
                        id: call.id,
                        toolName: call.name,
                        argumentsJSON: rawArgs,
                        output: result.output,
                        isError: result.isError,
                        status: result.isError ? .failed : .completed,
                        startedAt: batchStartTime,
                        finishedAt: Date()
                    )
                    updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: rec)

                    let toolMsg = ChatMessage(
                        role: .tool,
                        content: result.output,
                        toolCallID: call.id,
                        toolName: call.name
                    )
                    appendMessage(toolMsg, toSession: sessionID)
                }
                continue
            }

            // Execute single sequential (mutating / approval / plan) tool call
            let pos = cursor
            cursor += 1
            let call = orderedCalls[pos]
            let rawArgs = call.args.isEmpty ? "{}" : call.args
            var record = ToolCallRecord(
                id: call.id,
                toolName: call.name,
                argumentsJSON: rawArgs,
                status: .running,
                startedAt: Date()
            )
            updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)

            // Doom-loop check for repeated mutating/plan calls too
            let sig = AgentToolRegistry.shared.canonicalArgsSignature(toolName: call.name, rawJSON: rawArgs)
            let seenCount = (callSignatureCounts[sig] ?? 0) + 1
            callSignatureCounts[sig] = seenCount
            if seenCount >= 3 && call.name != "update_plan" {
                record.status = .failed
                record.isError = true
                record.output = "[Harness 防死循环保护] 已连续 \(seenCount) 次使用相同参数调用 `\(call.name)`，已阻止重复执行，请更换策略或先用 read_file 核对最新状态。"
                record.finishedAt = Date()
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)
                appendMessage(ChatMessage(role: .tool, content: record.output, toolCallID: record.id, toolName: record.toolName), toSession: sessionID)
                continue
            }

            if AgentToolRegistry.shared.requiresApproval(toolName: call.name, policy: settings.approvalPolicy) {
                record.status = .awaitingApproval
                liveFocusText = "等待你确认工具：\(record.displayTitle)"
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)

                let approved = await waitForUserApproval(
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
                    updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)
                    appendMessage(ChatMessage(role: .tool, content: record.output, toolCallID: record.id, toolName: record.toolName), toSession: sessionID)
                    continue
                }

                record.status = .running
                record.startedAt = Date()
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)
            }

            liveFocusText = AgentToolRegistry.shared.focusLabel(for: call.name)

            var result = await AgentToolRegistry.shared.execute(
                toolName: call.name,
                argumentsJSON: record.argumentsJSON,
                workspace: workspace,
                settings: settings,
                skills: skills
            )

            if result.isError {
                consecutiveToolFailures += 1
                if consecutiveToolFailures >= 4 {
                    result = ToolExecutionResult(
                        output: result.output + "\n\n[Harness 提示] 工具连续失败，请调整参数或换一种方案。",
                        isError: true,
                        updatedPlan: result.updatedPlan,
                        didModifyWorkspace: result.didModifyWorkspace
                    )
                }
            } else {
                consecutiveToolFailures = 0
            }

            record.output = result.output
            record.isError = result.isError
            record.status = result.isError ? .failed : .completed
            record.finishedAt = Date()
            updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)

            if let newPlan = result.updatedPlan,
               let idxNow = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[idxNow].planSteps = newPlan
            }
            if result.didModifyWorkspace {
                refreshWorkspaceData()
            }

            appendMessage(ChatMessage(role: .tool, content: result.output, toolCallID: record.id, toolName: record.toolName), toSession: sessionID)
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
        skills: [AgentSkill],
        planSteps: [PlanStep] = [],
        stepInfo: (step: Int, maxSteps: Int)? = nil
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

            高效执行准则（Agent Harness 规范）：
            1. **并行批量调用只读工具**：多个互不依赖的 `web_search`、`fetch_url`、`read_file`、`search_files` 请在**同一轮内同时发出**，客户端会自动并发执行，极大缩短等待时间。
            2. **先查后改、用算力验证**：修改文件前先 `read_file` 确认原文与缩进，优先使用 `edit_file` 局部精准修改；涉及数学计算、金融复利、JSON/CSV 清洗（支持 `workspace.read(path)` 直接读取工作区文件）时，务必调用 `run_javascript` 算准再回答。
            3. **联网调研闭环**：实时资讯或事实核查先多角度 `web_search`，再并行 `fetch_url` 抓取 2–3 篇高可信正文核验，最终结论必须附来源链接。
            4. **复杂任务先列计划**：多步骤任务（≥3步）先用 `update_plan` 列出简洁清单，每推进阶段同步更新状态；长报告、代码或交互式手机端可视化图表请用 `write_file` 保存到工作区并告知文件名。
            5. **遇错自愈**：工具报错时仔细阅读错误原因后调整参数或切换策略，不要机械重复相同参数调用。
            """)
        } else {
            parts.append("你是 PocketGravity 智能助手，请使用清晰、准确、简洁的中文回答用户问题。")
        }

        var runtimeBlock = "当前设备本地时间：\(nowString)\n当前活跃工作区：\(workspace)"
        if let info = stepInfo, info.step > 1 {
            runtimeBlock += "\n本轮工具步数进度：第 \(info.step)/\(info.maxSteps) 步（请高效推进并在步数耗尽前完成收尾）"
        }
        parts.append(runtimeBlock)

        if mode == .agent && !planSteps.isEmpty {
            let planLines = planSteps.map { "- [\($0.status.rawValue)] \($0.title)" }.joined(separator: "\n")
            parts.append("<active_plan>\n\(planLines)\n</active_plan>")
        }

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
        // Keep up to recent 60 messages and apply smart tiered tool-output aging + char budget (~90k chars)
        var slice = Array(session.messages.suffix(60))

        // Enforce ~90k total char budget by trimming oldest turns cleanly on .user boundaries
        let maxTotalChars = 90_000
        func estimateChars(_ msgs: [ChatMessage]) -> Int {
            msgs.reduce(0) { sum, m in
                sum + min(m.content.count, m.role == .tool ? 12_000 : 20_000) + 120
            }
        }
        while slice.count > 6 && estimateChars(slice) > maxTotalChars {
            if let nextUserIdx = slice.dropFirst().firstIndex(where: { $0.role == .user }) {
                slice.removeSubrange(0..<nextUserIdx)
            } else {
                slice.removeFirst()
            }
        }

        // Identify the start index of the most recent 2 user turns so older bulky tool outputs get compacted
        let userIndices = slice.indices.filter { slice[$0].role == .user }
        let fullFidelityThreshold = userIndices.count >= 2 ? userIndices[userIndices.count - 2] : 0

        // Collect tool call IDs that actually have matching outputs inside this slice
        let availableOutputIDs: Set<String> = Set(slice.compactMap { msg in
            msg.role == .tool ? msg.toolCallID : nil
        })
        var emittedCallIDs = Set<String>()
        var inputItems: [[String: Any]] = []

        for (idx, msg) in slice.enumerated() {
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
                if !msg.content.isEmpty && !msg.content.hasPrefix("请求失败：") {
                    inputItems.append([
                        "type": "message",
                        "role": "assistant",
                        "content": [["type": "output_text", "text": msg.content]]
                    ])
                }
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
                    let isAged = idx < fullFidelityThreshold
                    let compactedOutput = Self.compactToolOutput(msg.content, isAged: isAged)
                    inputItems.append([
                        "type": "function_call_output",
                        "call_id": callID,
                        "output": compactedOutput
                    ])
                }
            }
        }

        return inputItems
    }

    private static func compactToolOutput(_ raw: String, isAged: Bool) -> String {
        if isAged {
            guard raw.count > 1200 else { return raw }
            let head = String(raw.prefix(700))
            let tail = String(raw.suffix(300))
            return "\(head)\n\n...[已自动折叠历史工具输出，原文共 \(raw.count) 字符；如需完整内容请重新调用对应工具]...\n\n\(tail)"
        } else {
            guard raw.count > 14_000 else { return raw }
            let head = String(raw.prefix(11_000))
            let tail = String(raw.suffix(2_000))
            return "\(head)\n\n...[输出过长已做首尾截取，原文共 \(raw.count) 字符]...\n\n\(tail)"
        }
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
