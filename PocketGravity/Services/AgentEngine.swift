import Foundation
import Combine
import UIKit

/// Central state store & autonomous ReAct Agent execution engine for PocketGravity.
/// Architecture (v2.2):
/// - Decouples per-session runtime state (`runtimes`), per-session drafts (`drafts`), and queues
///   from whichever session the user is currently viewing (`activeSessionID`).
/// - Enforces safe concurrency = 1 for older iOS 15 iPhones while allowing unrestricted browsing,
///   draft editing, file inspection, and queueing across other sessions without interrupting active runs.
/// - Pins workspace/profile per run, applies stricter Ask approval immediately mid-run, verifies file
///   SHA-256 fingerprints across approval waits, and throttles streaming tool argument deltas.
@MainActor
final class AgentEngine: ObservableObject {
    @Published var profiles: [ProviderProfile]
    @Published var settings: AppSettings
    @Published var sessions: [ConversationSession]
    @Published var activeSessionID: UUID
    @Published var skills: [AgentSkill]

    // Per-session decoupled runtime state & unsent drafts
    @Published var runtimes: [UUID: SessionRuntimeState] = [:]
    @Published var drafts: [UUID: SessionDraft] = [:]
    @Published var activeRunningSessionID: UUID? = nil

    // Workspace, undo history & storage/toast notices
    @Published var workspaces: [String] = ["Default"]
    @Published var currentWorkspaceFiles: [WorkspaceFileEntry] = []
    @Published var recentFileChanges: [FileChangeRecord] = []
    @Published var storageErrorBanner: String? = nil
    @Published var statusToast: String? = nil

    private var runTask: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<(approved: Bool, feedback: String?), Never>?
    private var questionContinuation: CheckedContinuation<String, Never>?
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

        StorageService.shared.onPersistenceError = { [weak self] msg in
            self?.storageErrorBanner = msg
        }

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

        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { _ in
                StorageService.shared.flushSync()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { _ in
                StorageService.shared.flushSync()
            }
            .store(in: &cancellables)
    }

    private func handleDidBecomeActive() {
        guard activeRunningSessionID == nil, let resumeID = pendingForegroundResumeSessionID else { return }
        pendingForegroundResumeSessionID = nil
        if sessions.contains(where: { $0.id == resumeID }) {
            mutateRuntime(for: resumeID) { $0.bannerError = nil }
            startAgentLoop(for: resumeID)
        }
    }

    func retryPendingStorageWrites() {
        StorageService.shared.retryPendingSaves()
    }

    func showToast(_ message: String) {
        statusToast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            if self?.statusToast == message {
                self?.statusToast = nil
            }
        }
    }

    // MARK: - Per-Session Runtime & Global Queries

    func runtime(for sessionID: UUID) -> SessionRuntimeState {
        runtimes[sessionID] ?? SessionRuntimeState()
    }

    private func mutateRuntime(for sessionID: UUID, _ update: (inout SessionRuntimeState) -> Void) {
        var state = runtimes[sessionID] ?? SessionRuntimeState()
        update(&state)
        runtimes[sessionID] = state
    }

    func isSessionRunning(_ sessionID: UUID) -> Bool {
        runtime(for: sessionID).isRunning
    }

    // Active-session convenience properties (consumed cleanly by ChatView)
    var isRunning: Bool { runtime(for: activeSessionID).isRunning }
    var liveFocusText: String { runtime(for: activeSessionID).liveFocusText }
    var currentStepIndex: Int { runtime(for: activeSessionID).currentStepIndex }
    var activeRunStartedAt: Date? { runtime(for: activeSessionID).activeRunStartedAt }
    var pendingApproval: PendingToolApproval? { runtime(for: activeSessionID).pendingApproval }
    var pendingQuestion: PendingAgentQuestion? { runtime(for: activeSessionID).pendingQuestion }
    var queuedPrompts: [QueuedPrompt] { runtime(for: activeSessionID).queuedPrompts }
    var lastContextUsagePercent: Int { runtime(for: activeSessionID).lastContextUsagePercent }
    var pinnedWorkspaceForActiveSession: String? { runtime(for: activeSessionID).pinnedWorkspace }

    var bannerError: String? {
        get { runtime(for: activeSessionID).bannerError }
        set { mutateRuntime(for: activeSessionID) { $0.bannerError = newValue } }
    }

    // Global cross-session properties (consumed by Dock, Home, and Overview)
    var globalIsRunning: Bool {
        activeRunningSessionID != nil
    }

    var runningSession: ConversationSession? {
        guard let rid = activeRunningSessionID else { return nil }
        return sessions.first(where: { $0.id == rid })
    }

    var attentionSessionID: UUID? {
        if let rid = activeRunningSessionID {
            let rt = runtime(for: rid)
            if rt.pendingApproval != nil || rt.pendingQuestion != nil {
                return rid
            }
        }
        return runtimes.first(where: { $0.value.pendingApproval != nil || $0.value.pendingQuestion != nil })?.key
    }

    var attentionSessions: [ConversationSession] {
        sessions.filter { s in
            let rt = runtime(for: s.id)
            return rt.pendingApproval != nil || rt.pendingQuestion != nil
        }
    }

    var failedSessions: [ConversationSession] {
        sessions.filter { s in
            let rt = runtime(for: s.id)
            return !rt.isRunning && (rt.bannerError?.isEmpty == false)
        }
    }

    var recentlyCompletedSessions: [ConversationSession] {
        sessions
            .filter { runtime(for: $0.id).lastCompletedAt != nil }
            .sorted {
                (runtime(for: $0.id).lastCompletedAt ?? .distantPast) > (runtime(for: $1.id).lastCompletedAt ?? .distantPast)
            }
    }

    var globalNeedsUserAttentionCount: Int {
        runtimes.values.reduce(0) { acc, rt in
            acc + (rt.pendingApproval != nil ? 1 : 0) + (rt.pendingQuestion != nil ? 1 : 0)
        }
    }

    var globalAttentionSummary: String {
        guard let sid = attentionSessionID else { return "" }
        let rt = runtime(for: sid)
        let titlePrefix = sessions.first(where: { $0.id == sid }).map { "\(String($0.title.prefix(12))) · " } ?? ""
        if let approval = rt.pendingApproval {
            return "\(titlePrefix)等待确认：\(approval.displayTitle)"
        }
        if let q = rt.pendingQuestion {
            return "\(titlePrefix)提问：\(String(q.question.prefix(24)))"
        }
        return ""
    }

    // Preserved aliases for concise call sites
    var needsUserAttentionCount: Int { globalNeedsUserAttentionCount }
    var needsUserAttentionSummary: String { globalAttentionSummary }

    // MARK: - Per-Session Draft Persistence

    func draft(for sessionID: UUID) -> SessionDraft {
        drafts[sessionID] ?? SessionDraft()
    }

    func updateDraftText(_ text: String, for sessionID: UUID) {
        var d = drafts[sessionID] ?? SessionDraft()
        if d.text != text {
            d.text = text
            drafts[sessionID] = d
        }
    }

    func addDraftAttachment(_ attachment: MessageAttachment, for sessionID: UUID) {
        var d = drafts[sessionID] ?? SessionDraft()
        d.attachments.append(attachment)
        drafts[sessionID] = d
    }

    func removeDraftAttachment(_ attachmentID: UUID, for sessionID: UUID) {
        var d = drafts[sessionID] ?? SessionDraft()
        d.attachments.removeAll { $0.id == attachmentID }
        drafts[sessionID] = d
    }

    func clearDraft(for sessionID: UUID) {
        drafts[sessionID] = SessionDraft()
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
            persistSession(newValue)
        }
    }

    var activeWorkspaceName: String {
        activeSession.workspaceName
    }

    // MARK: - Session Management (Non-Interrupting!)

    func createNewSession(workspace: String? = nil, mode: AgentMode? = nil) {
        let ws = workspace ?? activeWorkspaceName
        let m = mode ?? activeSession.mode
        let session = ConversationSession(title: "新对话", workspaceName: ws, mode: m)
        sessions.insert(session, at: 0)
        activeSessionID = session.id
        persistSession(session, immediate: true)
        refreshWorkspaceData()
    }

    /// Switches viewed session WITHOUT interrupting any running background Agent task.
    func selectSession(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        activeSessionID = id
        refreshWorkspaceData()
    }

    func deleteSession(_ id: UUID) {
        if activeRunningSessionID == id {
            stopGenerating(for: id)
        }
        let removed = sessions.first(where: { $0.id == id })
        sessions.removeAll { $0.id == id }
        runtimes.removeValue(forKey: id)
        drafts.removeValue(forKey: id)

        if let removed = removed {
            let extraRetained = drafts.values.flatMap { $0.attachments }
                + runtimes.values.flatMap { $0.queuedPrompts.flatMap { $0.attachments } }
            AttachmentStore.shared.deleteUnreferencedAttachments(
                in: removed,
                keeping: sessions,
                extraRetainedAttachments: extraRetained
            )
        }

        if sessions.isEmpty {
            let fresh = ConversationSession(title: "新对话", workspaceName: "Default", mode: .agent)
            sessions = [fresh]
            activeSessionID = fresh.id
            StorageService.shared.scheduleDeleteSession(id, orderedIDs: sessions.map { $0.id })
            persistSession(fresh, immediate: true)
        } else {
            if !sessions.contains(where: { $0.id == activeSessionID }) {
                activeSessionID = sessions[0].id
            }
            StorageService.shared.scheduleDeleteSession(id, orderedIDs: sessions.map { $0.id })
        }
        refreshWorkspaceData()
    }

    func renameSession(_ id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = trimmed
        persistSession(sessions[idx])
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
        if let pinned = pinnedWorkspaceForActiveSession, pinned != safe {
            showToast("当前执行已锁定在「\(pinned)」，新工作区将在下一轮生效")
        }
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
        recentFileChanges = WorkspaceManager.shared.loadRecentChanges()
    }

    func undoFileChange(_ record: FileChangeRecord) {
        do {
            let msg = try WorkspaceManager.shared.undoFileChange(record)
            refreshWorkspaceData()
            triggerHaptic(.medium)
            showToast(msg)
        } catch {
            showToast("撤销失败：\(error.localizedDescription)")
        }
    }

    func undoFileChange(id: UUID) {
        guard let record = recentFileChanges.first(where: { $0.id == id && !$0.undone }) else {
            showToast("未找到可撤销的版本记录")
            return
        }
        undoFileChange(record)
    }

    func exportActiveSessionMarkdown() -> String {
        sessionMarkdown(activeSession)
    }

    private func sessionMarkdown(_ session: ConversationSession) -> String {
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

    // MARK: - Approval, Question, Per-Session Queue, Steer & Fork

    func resolveToolApproval(approved: Bool, customFeedback: String? = nil, for sessionID: UUID? = nil) {
        let sid = sessionID ?? attentionSessionID ?? activeSessionID
        mutateRuntime(for: sid) { $0.pendingApproval = nil }
        let trimmedFeedback = customFeedback?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmedFeedback?.isEmpty == false) ? trimmedFeedback : nil
        approvalContinuation?.resume(returning: (approved: approved, feedback: normalized))
        approvalContinuation = nil
    }

    private func waitForUserApproval(
        sessionID: UUID,
        toolCallID: String,
        toolName: String,
        displayTitle: String,
        argsJSON: String,
        workspace: String,
        diff: DiffAnalysis?
    ) async -> (approved: Bool, feedback: String?) {
        let pretty = AgentToolRegistry.shared.prettyJSON(argsJSON)
        let approval = PendingToolApproval(
            sessionID: sessionID,
            toolCallID: toolCallID,
            toolName: toolName,
            displayTitle: displayTitle,
            argumentsPretty: pretty,
            diffSummary: diff?.summary,
            diffPreview: diff?.preview,
            fullDiffPreview: diff?.fullPreview,
            matchCount: diff?.matchCount,
            baseFingerprint: diff?.baseFingerprint,
            targetPath: diff?.targetPath
        )
        mutateRuntime(for: sessionID) { $0.pendingApproval = approval }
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

    func answerPendingQuestion(_ answer: String, for sessionID: UUID? = nil) {
        let sid = sessionID ?? attentionSessionID ?? activeSessionID
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateRuntime(for: sid) { $0.pendingQuestion = nil }
        questionContinuation?.resume(returning: trimmed.isEmpty ? "（用户跳过未作答）" : trimmed)
        questionContinuation = nil
    }

    private func waitForUserQuestion(sessionID: UUID, toolCallID: String, question: String, options: [String]) async -> String {
        let pending = PendingAgentQuestion(
            sessionID: sessionID,
            toolCallID: toolCallID,
            question: question,
            options: options
        )
        mutateRuntime(for: sessionID) { $0.pendingQuestion = pending }
        triggerHaptic(.medium)
        BackgroundExecutionManager.shared.notifyIfInBackground(
            title: "PocketGravity 向你提问",
            body: question,
            enabled: settings.notifyOnBackgroundComplete
        )
        return await withCheckedContinuation { continuation in
            self.questionContinuation = continuation
        }
    }

    func enqueueFollowUp(text: String, attachments: [MessageAttachment] = [], in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        if activeRunningSessionID == nil {
            sendUserMessage(text: trimmed, attachments: attachments, in: sid)
            return
        }
        mutateRuntime(for: sid) { rt in
            rt.queuedPrompts.append(QueuedPrompt(text: trimmed, attachments: attachments))
        }
        triggerHaptic(.light)
    }

    func updateQueuedFollowUp(_ id: UUID, newText: String, in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateRuntime(for: sid) { rt in
            if let idx = rt.queuedPrompts.firstIndex(where: { $0.id == id }) {
                rt.queuedPrompts[idx].text = trimmed
            }
        }
    }

    func moveQueuedFollowUpToFront(_ id: UUID, in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        mutateRuntime(for: sid) { rt in
            guard let idx = rt.queuedPrompts.firstIndex(where: { $0.id == id }), idx > 0 else { return }
            let item = rt.queuedPrompts.remove(at: idx)
            rt.queuedPrompts.insert(item, at: 0)
        }
    }

    func removeQueuedFollowUp(_ id: UUID, in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        mutateRuntime(for: sid) { rt in
            rt.queuedPrompts.removeAll { $0.id == id }
        }
    }

    func sendQueuedFollowUpNow(_ id: UUID, in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        var popped: QueuedPrompt? = nil
        mutateRuntime(for: sid) { rt in
            if let idx = rt.queuedPrompts.firstIndex(where: { $0.id == id }) {
                popped = rt.queuedPrompts.remove(at: idx)
            }
        }
        guard let prompt = popped else { return }
        steerRunningTurn(text: prompt.text, attachments: prompt.attachments, in: sid)
    }

    /// Cancels the active run cleanly and immediately redirects with the new prompt on `sessionID`.
    func steerRunningTurn(text: String, attachments: [MessageAttachment] = [], in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        if activeRunningSessionID != nil {
            stopGenerating(for: activeRunningSessionID)
        }
        sendUserMessage(text: trimmed, attachments: attachments, in: sid)
    }

    /// Creates a branched session starting cleanly from any message WITHOUT interrupting active runs,
    /// and reconstructs plan steps strictly as of the fork point (no future plan leakage).
    func forkSession(fromMessageID messageID: UUID) {
        let current = activeSession
        guard let idx = current.messages.firstIndex(where: { $0.id == messageID }) else { return }

        var endIdx = idx
        if current.messages[idx].role == .assistant && !current.messages[idx].toolCalls.isEmpty {
            let callIDs = Set(current.messages[idx].toolCalls.map { $0.id })
            while endIdx + 1 < current.messages.count,
                  current.messages[endIdx + 1].role == .tool,
                  let tid = current.messages[endIdx + 1].toolCallID,
                  callIDs.contains(tid) {
                endIdx += 1
            }
        }

        let sliced = Array(current.messages[0...endIdx])
        let planAtFork = Self.reconstructPlanSteps(in: sliced)
        let baseTitle = current.title.replacingOccurrences(of: " · 分支", with: "")
        let forked = ConversationSession(
            title: "\(String(baseTitle.prefix(18))) · 分支",
            workspaceName: current.workspaceName,
            mode: current.mode,
            messages: sliced,
            planSteps: planAtFork
        )

        sessions.insert(forked, at: 0)
        activeSessionID = forked.id
        persistSession(forked, immediate: true)
        triggerHaptic(.light)
        showToast("已从该节点创建分支会话")
    }

    private static func reconstructPlanSteps(in messages: [ChatMessage]) -> [PlanStep] {
        for msg in messages.reversed() {
            for tc in msg.toolCalls.reversed() where tc.toolName == "update_plan" && !tc.isError {
                let args = AgentToolRegistry.shared.parseJSONObject(tc.argumentsJSON)
                if let rawSteps = args["steps"] as? [[String: Any]] {
                    var parsed: [PlanStep] = []
                    for row in rawSteps {
                        guard let title = row["title"] as? String, !title.isEmpty else { continue }
                        let status = PlanStepStatus(rawValue: (row["status"] as? String) ?? "pending") ?? .pending
                        parsed.append(PlanStep(title: title, status: status))
                    }
                    return parsed
                }
            }
        }
        return []
    }

    // MARK: - Send, Regenerate, Retry & Stop

    func sendUserMessage(text: String, attachments: [MessageAttachment] = [], in sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        // Concurrency = 1 safety: if another (or same) session is running, auto-queue neatly instead of dropping or killing it
        if let busyID = activeRunningSessionID {
            mutateRuntime(for: sid) { rt in
                rt.queuedPrompts.append(QueuedPrompt(text: trimmed, attachments: attachments))
            }
            if busyID != sid {
                let busyTitle = sessions.first(where: { $0.id == busyID })?.title ?? "其他会话"
                showToast("「\(String(busyTitle.prefix(10)))」运行中，已加入待发队列")
            }
            triggerHaptic(.light)
            return
        }

        guard let sIdx = sessions.firstIndex(where: { $0.id == sid }) else { return }
        mutateRuntime(for: sid) { $0.bannerError = nil }

        let userMsg = ChatMessage(role: .user, content: trimmed, attachments: attachments)
        if sessions[sIdx].messages.isEmpty && sessions[sIdx].title == "新对话" {
            let candidate = trimmed.isEmpty ? "图片分析" : trimmed
            sessions[sIdx].title = String(candidate.prefix(24))
        }
        sessions[sIdx].messages.append(userMsg)
        sessions[sIdx].updatedAt = Date()
        persistSession(sessions[sIdx])

        triggerHaptic(.light)
        startAgentLoop(for: sid)
    }

    func regenerateLastResponse(for sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        guard activeRunningSessionID == nil,
              let sIdx = sessions.firstIndex(where: { $0.id == sid }) else {
            if activeRunningSessionID != nil {
                showToast("当前有任务正在执行，请稍候或先停止当前任务")
            }
            return
        }
        while let last = sessions[sIdx].messages.last, last.role == .assistant || last.role == .tool {
            sessions[sIdx].messages.removeLast()
        }
        guard !sessions[sIdx].messages.isEmpty else { return }
        persistSession(sessions[sIdx])
        startAgentLoop(for: sid)
    }

    func retryLastOperation(for sessionID: UUID? = nil) {
        let sid = sessionID ?? activeSessionID
        if runtime(for: sid).lastOperation == .compact {
            compactCurrentSession(for: sid)
        } else {
            regenerateLastResponse(for: sid)
        }
    }

    func stopGenerating(for sessionID: UUID? = nil) {
        let targetID = sessionID ?? activeRunningSessionID ?? activeSessionID
        guard activeRunningSessionID == targetID else { return }

        pendingForegroundResumeSessionID = nil
        mutateRuntime(for: targetID) { $0.bannerError = nil }

        guard let task = runTask else {
            finishRun(for: targetID, allowDequeue: false)
            return
        }
        task.cancel()
        if let cont = approvalContinuation {
            approvalContinuation = nil
            mutateRuntime(for: targetID) { $0.pendingApproval = nil }
            cont.resume(returning: (approved: false, feedback: nil))
        }
        if let qCont = questionContinuation {
            questionContinuation = nil
            mutateRuntime(for: targetID) { $0.pendingQuestion = nil }
            qCont.resume(returning: "（任务已手动停止）")
        }
        finishRun(for: targetID, allowDequeue: false)
    }

    private func finishRun(for sessionID: UUID, allowDequeue: Bool = true) {
        let op = runtime(for: sessionID).lastOperation
        let hadError = runtime(for: sessionID).bannerError != nil

        runTask = nil
        if activeRunningSessionID == sessionID {
            activeRunningSessionID = nil
        }

        mutateRuntime(for: sessionID) { rt in
            rt.isRunning = false
            rt.liveFocusText = ""
            rt.currentStepIndex = 0
            rt.activeRunStartedAt = nil
            rt.pendingApproval = nil
            rt.pendingQuestion = nil
            rt.pinnedWorkspace = nil
        }

        if op == .reply {
            finishPendingMessage(in: sessionID)
            if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) {
                persistSession(sessions[sIdx], immediate: false)
            }
            refreshWorkspaceData()
        }
        BackgroundExecutionManager.shared.endExecution()

        // Auto-drain next queued prompt: prefer the same session first, then any other session with queued prompts
        guard allowDequeue, !hadError else { return }
        if let next = dequeueFirstPrompt(in: sessionID) {
            sendUserMessage(text: next.text, attachments: next.attachments, in: sessionID)
            return
        }
        for s in sessions where s.id != sessionID {
            if let next = dequeueFirstPrompt(in: s.id) {
                sendUserMessage(text: next.text, attachments: next.attachments, in: s.id)
                return
            }
        }
    }

    private func dequeueFirstPrompt(in sessionID: UUID) -> QueuedPrompt? {
        guard var rt = runtimes[sessionID], !rt.queuedPrompts.isEmpty else { return nil }
        let first = rt.queuedPrompts.removeFirst()
        runtimes[sessionID] = rt
        return first
    }

    var canCompactSession: Bool {
        canCompact(sessionID: activeSessionID)
    }

    func canCompact(sessionID: UUID) -> Bool {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return false }
        return session.messages.count >= 4 && session.messages.dropFirst().contains(where: { $0.role == .user })
    }

    func compactCurrentSession(for targetSessionID: UUID? = nil) {
        let sessionID = targetSessionID ?? activeSessionID
        guard activeRunningSessionID == nil,
              let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) else {
            if activeRunningSessionID != nil {
                showToast("当前有任务正在执行，完成后再压缩上下文")
            }
            return
        }

        mutateRuntime(for: sessionID) { $0.lastOperation = .compact }
        var history = sessions[sIdx]
        guard history.messages.count >= 4,
              let lastUser = history.messages.lastIndex(where: { $0.role == .user }),
              lastUser > 0 else {
            mutateRuntime(for: sessionID) { $0.bannerError = "当前对话暂无可压缩的历史轮次。" }
            return
        }

        history.messages.removeSubrange(lastUser...)
        let profile = activeProfile
        let currentSettings = settings

        pendingForegroundResumeSessionID = nil
        activeRunningSessionID = sessionID
        mutateRuntime(for: sessionID) { rt in
            rt.bannerError = nil
            rt.isRunning = true
            rt.currentStepIndex = 0
            rt.activeRunStartedAt = Date()
            rt.liveFocusText = "正在压缩历史上下文 (/compact)..."
        }
        BackgroundExecutionManager.shared.beginExecution(keepAliveAudio: currentSettings.keepAliveInBackground)

        runTask = Task { [weak self] in
            guard let self = self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { self.finishRun(for: sessionID, allowDequeue: true) }
            }

            let transcript = self.sessionMarkdown(history)
            let excerpt = transcript.count <= 24_000
                ? transcript
                : "\(transcript.prefix(8_000))\n…中间内容已省略…\n\(transcript.suffix(16_000))"
            let compactPrompt = """
            请将以下历史对话压缩为一份精炼、高信息密度的结构化上下文交接摘要（中文，控制在 800 字以内），用于后续 Agent 继续工作：
            1. 用户的核心目标与约束偏好
            2. 已确认的关键事实、调研结论或技术决策
            3. 已创建/修改的工作区文件路径与当前状态
            4. 尚未完成的待办或下一步建议

            --- 历史记录 ---
            \(excerpt)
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
                    toolsPayload: nil,
                    requireCompletedResponse: true
                )
                for try await event in stream {
                    if Task.isCancelled { return }
                    switch event {
                    case .content(let chunk):
                        summary += chunk
                    case .usage(let snapshot):
                        UsageTracker.shared.record(model: profile.model, usage: snapshot)
                    default:
                        break
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.mutateRuntime(for: sessionID) {
                    $0.bannerError = "压缩上下文失败：\(OpenAIClient.detailedErrorDescription(error))"
                }
                return
            }

            guard !Task.isCancelled,
                  let idxNow = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
            let cleaned = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                self.mutateRuntime(for: sessionID) { $0.bannerError = "未收到有效摘要，已保留原对话。" }
                return
            }

            let summaryMsg = ChatMessage(
                role: .assistant,
                content: "📦 **历史上下文已压缩摘要**\n\n\(cleaned)"
            )
            let safeSplit = min(lastUser, self.sessions[idxNow].messages.count)
            self.sessions[idxNow].messages.replaceSubrange(..<safeSplit, with: [summaryMsg])
            self.sessions[idxNow].updatedAt = Date()
            self.mutateRuntime(for: sessionID) { $0.lastContextUsagePercent = 0 }
            self.persistSession(self.sessions[idxNow], immediate: true)
            self.triggerHaptic(.light)
        }
    }

    // MARK: - Autonomous Agent Execution Loop (Pinned Workspace & Profile + Live Stricter Policy)

    private func effectiveApprovalPolicy(startingPolicy: ApprovalPolicy) -> ApprovalPolicy {
        if startingPolicy == .askBeforeMutate || settings.approvalPolicy == .askBeforeMutate {
            return .askBeforeMutate
        }
        return .autoExecute
    }

    private func startAgentLoop(for sessionID: UUID) {
        guard let initialIdx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }

        // Pin workspace, mode, profile, and tool settings for the entire duration of this run
        let pinnedWorkspace = sessions[initialIdx].workspaceName
        let pinnedMode = sessions[initialIdx].mode
        let pinnedProfile = activeProfile
        let pinnedSettings = settings
        let startingPolicy = settings.approvalPolicy
        let pinnedSkills = skills

        pendingForegroundResumeSessionID = nil
        activeRunningSessionID = sessionID
        mutateRuntime(for: sessionID) { rt in
            rt.lastOperation = .reply
            rt.bannerError = nil
            rt.isRunning = true
            rt.currentStepIndex = 0
            rt.activeRunStartedAt = Date()
            rt.pinnedWorkspace = pinnedWorkspace
            rt.liveFocusText = "正在思考与规划..."
        }

        BackgroundExecutionManager.shared.beginExecution(keepAliveAudio: pinnedSettings.keepAliveInBackground)
        if pinnedSettings.notifyOnBackgroundComplete {
            BackgroundExecutionManager.shared.requestNotificationPermissionIfNeeded()
        }

        runTask = Task { [weak self] in
            guard let self = self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { self.finishRun(for: sessionID, allowDequeue: true) }
            }

            let maxSteps = max(1, min(30, pinnedSettings.maxAgentSteps))
            var callSignatureCounts: [String: Int] = [:]
            var consecutiveToolFailures = 0
            var didExhaustStepsWithTools = false

            for step in 1...maxSteps {
                if Task.isCancelled { break }
                guard let sessionIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { break }

                self.mutateRuntime(for: sessionID) { $0.currentStepIndex = step }
                let enabledSkills = pinnedSkills.filter { $0.isEnabled }
                let toolsSchema: [[String: Any]]? = (pinnedMode == .agent && pinnedProfile.supportsTools)
                    ? AgentToolRegistry.shared.openAIToolsSchema(settings: pinnedSettings, hasEnabledSkills: !enabledSkills.isEmpty)
                    : nil

                let instructionsText = self.buildSystemPrompt(
                    workspace: pinnedWorkspace,
                    mode: pinnedMode,
                    settings: pinnedSettings,
                    skills: enabledSkills,
                    planSteps: self.sessions[sessionIdx].planSteps,
                    stepInfo: pinnedMode == .agent ? (step: step, maxSteps: maxSteps) : nil
                )
                let inputItems = self.buildResponsesInputPayload(
                    session: self.sessions[sessionIdx],
                    profile: pinnedProfile,
                    instructionsLength: instructionsText.count,
                    hasTools: toolsSchema != nil
                )

                let stepOutcome = await self.runSingleLLMStreamStep(
                    sessionID: sessionID,
                    profile: pinnedProfile,
                    instructions: instructionsText,
                    inputItems: inputItems,
                    toolsPayload: toolsSchema,
                    focusHint: step == 1
                        ? (pinnedMode == .agent ? "Agent 正在推理与规划..." : "正在生成回复...")
                        : "Agent 正在整合工具结果（第 \(step)/\(maxSteps) 步）..."
                )

                guard !Task.isCancelled, stepOutcome.succeeded, let msgIdx = stepOutcome.messageIndex else {
                    break
                }

                let orderedCalls = stepOutcome.orderedToolCalls
                if orderedCalls.isEmpty {
                    if let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                       msgIdx < self.sessions[sIdx].messages.count {
                        self.triggerHaptic(.light)
                        let preview = self.sessions[sIdx].messages[msgIdx].content.trimmingCharacters(in: .whitespacesAndNewlines)
                        self.mutateRuntime(for: sessionID) { rt in
                            rt.lastCompletedAt = Date()
                            rt.lastCompletedSummary = preview.isEmpty ? "已完成回复" : String(preview.prefix(64))
                        }
                        BackgroundExecutionManager.shared.notifyIfInBackground(
                            title: "PocketGravity 已完成回答",
                            body: preview.isEmpty ? "Agent 任务已执行完毕，点击查看结果。" : preview,
                            enabled: pinnedSettings.notifyOnBackgroundComplete
                        )
                    }
                    break
                }

                await self.executeToolCallsBatch(
                    orderedCalls: orderedCalls,
                    sessionID: sessionID,
                    msgIdx: msgIdx,
                    workspace: pinnedWorkspace,
                    baseSettings: pinnedSettings,
                    startingPolicy: startingPolicy,
                    skills: pinnedSkills,
                    callSignatureCounts: &callSignatureCounts,
                    consecutiveToolFailures: &consecutiveToolFailures
                )

                guard !Task.isCancelled else { return }
                if let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                    self.persistSession(self.sessions[sIdx], immediate: false)
                }

                if step == maxSteps {
                    didExhaustStepsWithTools = true
                }
            }

            // Graceful final synthesis turn if maxSteps was hit right after tool execution
            if didExhaustStepsWithTools && !Task.isCancelled,
               let sessionIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                let enabledSkills = pinnedSkills.filter { $0.isEnabled }
                let baseInstructions = self.buildSystemPrompt(
                    workspace: pinnedWorkspace,
                    mode: pinnedMode,
                    settings: pinnedSettings,
                    skills: enabledSkills,
                    planSteps: self.sessions[sessionIdx].planSteps,
                    stepInfo: nil
                )
                let wrapUpInstructions = baseInstructions + "\n\n[Harness 收尾指令] 本轮已达到最大工具调用步数上限（\(maxSteps) 步），现在禁止再调用工具。请立即综合以上全部工具结果，向用户给出清晰、完整、有条理的最终回答与后续建议。"
                let inputItems = self.buildResponsesInputPayload(
                    session: self.sessions[sessionIdx],
                    profile: pinnedProfile,
                    instructionsLength: wrapUpInstructions.count,
                    hasTools: false
                )
                let finalOutcome = await self.runSingleLLMStreamStep(
                    sessionID: sessionID,
                    profile: pinnedProfile,
                    instructions: wrapUpInstructions,
                    inputItems: inputItems,
                    toolsPayload: nil,
                    focusHint: "已达最大步数，正在汇总最终回答..."
                )
                if !Task.isCancelled, finalOutcome.succeeded,
                   let msgIdx = finalOutcome.messageIndex,
                   let sIdx = self.sessions.firstIndex(where: { $0.id == sessionID }),
                   msgIdx < self.sessions[sIdx].messages.count {
                    self.triggerHaptic(.light)
                    let preview = self.sessions[sIdx].messages[msgIdx].content.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.mutateRuntime(for: sessionID) { rt in
                        rt.lastCompletedAt = Date()
                        rt.lastCompletedSummary = preview.isEmpty ? "已完成汇总" : String(preview.prefix(64))
                    }
                    BackgroundExecutionManager.shared.notifyIfInBackground(
                        title: "PocketGravity 已完成汇总",
                        body: preview.isEmpty ? "Agent 已完成本轮分析，点击查看结果。" : preview,
                        enabled: pinnedSettings.notifyOnBackgroundComplete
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
        guard !Task.isCancelled, let sessionIdx = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
        }

        let assistantMsg = ChatMessage(role: .assistant, content: "", isStreaming: true)
        sessions[sessionIdx].messages.append(assistantMsg)
        let msgIdx = sessions[sessionIdx].messages.count - 1
        mutateRuntime(for: sessionID) { $0.liveFocusText = focusHint }

        var toolBuilders: [Int: (id: String, name: String, args: String)] = [:]
        var orderedToolIndices: [Int] = []
        var thinkParser = IncrementalThinkParser()
        var explicitReasoningAccumulator = ""
        var receivedAnyContent = false
        var lastUIFlushTime: TimeInterval = 0
        var hasDirtyText = false
        var lastToolFlushTime: TimeInterval = 0
        var dirtyToolIndices = Set<Int>()

        func flushTextToUI(force: Bool) {
            guard hasDirtyText || force else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if !force && (now - lastUIFlushTime) < 0.055 { return }
            guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                  msgIdx < sessions[sIdx].messages.count else { return }

            if force {
                thinkParser.finish()
            }
            sessions[sIdx].messages[msgIdx].content = force ? thinkParser.trimmedVisible : thinkParser.visible
            if !explicitReasoningAccumulator.isEmpty {
                sessions[sIdx].messages[msgIdx].reasoning = explicitReasoningAccumulator
            } else {
                let parsedThought = force ? thinkParser.trimmedThought : thinkParser.thought
                if !parsedThought.isEmpty {
                    sessions[sIdx].messages[msgIdx].reasoning = parsedThought
                }
            }
            lastUIFlushTime = now
            hasDirtyText = false
        }

        /// Throttled incremental tool-call UI flush (75ms cadence) updating ONLY modified slots.
        func flushToolsToUI(force: Bool) {
            guard !dirtyToolIndices.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if !force && (now - lastToolFlushTime) < 0.075 { return }
            guard let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                  msgIdx < sessions[sIdx].messages.count else { return }

            var records = sessions[sIdx].messages[msgIdx].toolCalls
            if records.count != orderedToolIndices.count {
                records = orderedToolIndices.compactMap { idx -> ToolCallRecord? in
                    guard let b = toolBuilders[idx] else { return nil }
                    return ToolCallRecord(
                        id: b.id,
                        toolName: b.name.isEmpty ? "preparing_tool" : b.name,
                        argumentsJSON: b.args,
                        status: .running
                    )
                }
            } else {
                for idx in dirtyToolIndices {
                    if let pos = orderedToolIndices.firstIndex(of: idx),
                       pos < records.count,
                       let b = toolBuilders[idx] {
                        records[pos].id = b.id
                        records[pos].toolName = b.name.isEmpty ? "preparing_tool" : b.name
                        records[pos].argumentsJSON = b.args
                    }
                }
            }
            sessions[sIdx].messages[msgIdx].toolCalls = records
            dirtyToolIndices.removeAll()
            lastToolFlushTime = now
        }

        do {
            let stream = OpenAIClient.shared.streamResponse(
                profile: profile,
                instructions: instructions,
                inputItems: inputItems,
                toolsPayload: toolsPayload
            )

            for try await event in stream {
                if Task.isCancelled { break }
                guard sessions.contains(where: { $0.id == sessionID }) else { break }

                switch event {
                case .reasoning(let chunk):
                    explicitReasoningAccumulator += chunk
                    hasDirtyText = true
                    flushTextToUI(force: false)

                case .content(let chunk):
                    receivedAnyContent = true
                    thinkParser.append(chunk)
                    hasDirtyText = true
                    flushTextToUI(force: false)

                case .toolCallDelta(let delta):
                    flushTextToUI(force: true)
                    let isNewTool = toolBuilders[delta.index] == nil
                    var builder = toolBuilders[delta.index] ?? (id: "call_\(UUID().uuidString.prefix(8))", name: "", args: "")
                    if let id = delta.id, !id.isEmpty { builder.id = id }
                    if let name = delta.name, !name.isEmpty { builder.name += name }
                    if let args = delta.argumentsChunk, !args.isEmpty { builder.args += args }
                    toolBuilders[delta.index] = builder
                    if isNewTool {
                        orderedToolIndices = toolBuilders.keys.sorted()
                    }
                    dirtyToolIndices.insert(delta.index)
                    flushToolsToUI(force: isNewTool)

                case .toolCallComplete(let complete):
                    flushTextToUI(force: true)
                    let isNewTool = toolBuilders[complete.index] == nil
                    toolBuilders[complete.index] = (
                        id: complete.id,
                        name: complete.name,
                        args: complete.fullArguments
                    )
                    if isNewTool {
                        orderedToolIndices = toolBuilders.keys.sorted()
                    }
                    dirtyToolIndices.insert(complete.index)
                    flushToolsToUI(force: true)

                case .usage(let snapshot):
                    UsageTracker.shared.record(model: profile.model, usage: snapshot)

                case .retrying(let attempt, let maxAttempts, let reason):
                    mutateRuntime(for: sessionID) {
                        $0.liveFocusText = "连接波动（\(reason)），正在自动重连 \(attempt)/\(maxAttempts)..."
                    }

                case .finished:
                    flushTextToUI(force: true)
                    flushToolsToUI(force: true)
                }
            }
            flushTextToUI(force: true)
            flushToolsToUI(force: true)
        } catch {
            flushTextToUI(force: true)
            flushToolsToUI(force: true)
            if Task.isCancelled || error is CancellationError {
                return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
            }
            let isTransient = OpenAIClient.isTransientNetworkInterruption(error)
            let inBg = BackgroundExecutionManager.shared.isInBackground
            let noOutputYet = !receivedAnyContent && explicitReasoningAccumulator.isEmpty && toolBuilders.isEmpty

            if isTransient && inBg && noOutputYet {
                if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                   msgIdx < sessions[sIdx].messages.count {
                    sessions[sIdx].messages.remove(at: msgIdx)
                }
                pendingForegroundResumeSessionID = sessionID
                mutateRuntime(for: sessionID) {
                    $0.bannerError = "后台期间网络闪断，切回前台将自动续连重试..."
                }
                return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
            }

            let detailed = OpenAIClient.detailedErrorDescription(error)
            mutateRuntime(for: sessionID) { $0.bannerError = detailed }
            if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
               msgIdx < sessions[sIdx].messages.count {
                sessions[sIdx].messages[msgIdx].isStreaming = false
                if sessions[sIdx].messages[msgIdx].content.isEmpty {
                    sessions[sIdx].messages[msgIdx].content = "请求失败：\(detailed)"
                } else if isTransient {
                    sessions[sIdx].messages[msgIdx].content += "\n\n*(网络连接中断，可点下方「重写」或发消息让 Agent 继续)*"
                }
            }
            return SingleStepStreamOutcome(succeeded: false, messageIndex: msgIdx, orderedToolCalls: [])
        }

        guard !Task.isCancelled,
              let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
              msgIdx < sessions[sIdx].messages.count else {
            return SingleStepStreamOutcome(succeeded: false, messageIndex: nil, orderedToolCalls: [])
        }

        sessions[sIdx].messages[msgIdx].isStreaming = false
        sessions[sIdx].updatedAt = Date()

        let orderedCalls = orderedToolIndices.compactMap { key -> (id: String, name: String, args: String)? in
            guard let b = toolBuilders[key], !b.name.isEmpty else { return nil }
            return b
        }
        return SingleStepStreamOutcome(succeeded: true, messageIndex: msgIdx, orderedToolCalls: orderedCalls)
    }

    private func executeToolCallsBatch(
        orderedCalls: [(id: String, name: String, args: String)],
        sessionID: UUID,
        msgIdx: Int,
        workspace: String,
        baseSettings: AppSettings,
        startingPolicy: ApprovalPolicy,
        skills: [AgentSkill],
        callSignatureCounts: inout [String: Int],
        consecutiveToolFailures: inout Int
    ) async {
        guard !Task.isCancelled else { return }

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

            let livePolicy = effectiveApprovalPolicy(startingPolicy: startingPolicy)

            var batchIndices: [Int] = []
            while cursor < orderedCalls.count {
                let c = orderedCalls[cursor]
                let safe = AgentToolRegistry.shared.isParallelSafe(toolName: c.name)
                    && !AgentToolRegistry.shared.requiresApproval(toolName: c.name, policy: livePolicy)
                if safe {
                    batchIndices.append(cursor)
                    cursor += 1
                } else {
                    break
                }
            }

            if !batchIndices.isEmpty {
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
                            isError: true
                        )
                    } else {
                        executableBatch.append((pos: pos, call: call, startedAt: Date()))
                    }
                }

                if executableBatch.count > 1 {
                    mutateRuntime(for: sessionID) { $0.liveFocusText = "正在并行执行 \(executableBatch.count) 个只读工具..." }
                } else if let first = executableBatch.first {
                    mutateRuntime(for: sessionID) { $0.liveFocusText = AgentToolRegistry.shared.focusLabel(for: first.call.name) }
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
                                    settings: baseSettings,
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
                    guard !Task.isCancelled else { return }
                    for (pos, res) in parallelResults {
                        batchResults[pos] = res
                    }
                }

                for pos in batchIndices {
                    let call = orderedCalls[pos]
                    let rawArgs = call.args.isEmpty ? "{}" : call.args
                    var result = batchResults[pos] ?? ToolExecutionResult(output: "工具执行被中断。", isError: true)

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
                    appendMessage(ChatMessage(role: .tool, content: result.output, toolCallID: call.id, toolName: call.name), toSession: sessionID)
                }
                continue
            }

            // Execute single sequential (mutating / approval / plan / ask_user) tool call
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

            // Interactive question tool: ask_user
            if call.name == "ask_user" {
                let args = AgentToolRegistry.shared.parseJSONObject(rawArgs)
                let question = (args["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "请确认下一步操作："
                let options = (args["options"] as? [String] ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

                record.status = .awaitingApproval
                mutateRuntime(for: sessionID) { $0.liveFocusText = "等待你回答问题..." }
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)

                let answer = await waitForUserQuestion(sessionID: sessionID, toolCallID: record.id, question: question, options: options)
                guard !Task.isCancelled else { return }

                record.status = .completed
                record.isError = false
                record.output = "用户回复：\(answer)"
                record.finishedAt = Date()
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)
                appendMessage(ChatMessage(role: .tool, content: record.output, toolCallID: record.id, toolName: record.toolName), toSession: sessionID)
                continue
            }

            // Re-evaluate live stricter policy right before executing every mutating tool
            let currentEffectivePolicy = effectiveApprovalPolicy(startingPolicy: startingPolicy)
            var expectedFingerprint: String? = nil

            if AgentToolRegistry.shared.requiresApproval(toolName: call.name, policy: currentEffectivePolicy) {
                let preDiff = AgentToolRegistry.shared.makeDiffAnalysis(toolName: call.name, argumentsJSON: rawArgs, workspace: workspace)
                expectedFingerprint = preDiff?.baseFingerprint

                record.status = .awaitingApproval
                record.diffSummary = preDiff?.summary
                record.diffPreview = preDiff?.preview
                record.fullDiffPreview = preDiff?.fullPreview
                mutateRuntime(for: sessionID) { $0.liveFocusText = "等待你确认工具：\(record.displayTitle)" }
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)

                let decision = await waitForUserApproval(
                    sessionID: sessionID,
                    toolCallID: record.id,
                    toolName: record.toolName,
                    displayTitle: record.displayTitle,
                    argsJSON: record.argumentsJSON,
                    workspace: workspace,
                    diff: preDiff
                )

                guard !Task.isCancelled else { return }
                if !decision.approved {
                    record.status = .rejected
                    record.isError = true
                    if let feedback = decision.feedback {
                        record.output = "用户未批准本次操作，并给出调整指令：\(feedback)"
                    } else {
                        record.output = "用户拒绝了本次工具执行请求。"
                    }
                    record.finishedAt = Date()
                    updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)
                    appendMessage(ChatMessage(role: .tool, content: record.output, toolCallID: record.id, toolName: record.toolName), toSession: sessionID)
                    continue
                }

                record.status = .running
                record.startedAt = Date()
                updateToolRecord(sessionID: sessionID, msgIdx: msgIdx, tcPosition: pos, record: record)
            }

            mutateRuntime(for: sessionID) { $0.liveFocusText = AgentToolRegistry.shared.focusLabel(for: call.name) }

            var result = await AgentToolRegistry.shared.execute(
                toolName: call.name,
                argumentsJSON: record.argumentsJSON,
                workspace: workspace,
                settings: baseSettings,
                skills: skills,
                expectedFingerprint: expectedFingerprint
            )
            guard !Task.isCancelled else { return }

            if result.isError {
                consecutiveToolFailures += 1
                if consecutiveToolFailures >= 4 {
                    result = ToolExecutionResult(
                        output: result.output + "\n\n[Harness 提示] 工具连续失败，请调整参数或换一种方案。",
                        isError: true,
                        updatedPlan: result.updatedPlan,
                        didModifyWorkspace: result.didModifyWorkspace,
                        diffSummary: result.diffSummary,
                        diffPreview: result.diffPreview,
                        fullDiffPreview: result.fullDiffPreview,
                        fileChangeRecord: result.fileChangeRecord
                    )
                }
            } else {
                consecutiveToolFailures = 0
            }

            record.output = result.output
            record.isError = result.isError
            record.status = result.isError ? .failed : .completed
            record.finishedAt = Date()
            record.diffSummary = result.diffSummary ?? record.diffSummary
            record.diffPreview = result.diffPreview ?? record.diffPreview
            record.fullDiffPreview = result.fullDiffPreview ?? record.fullDiffPreview
            record.fileChangeID = result.fileChangeRecord?.id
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

    private func finishPendingMessage(in sessionID: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let last = sessions[index].messages.lastIndex(where: { $0.role == .assistant }) else { return }
        var message = sessions[index].messages[last]
        var changed = message.isStreaming
        message.isStreaming = false
        for position in message.toolCalls.indices {
            let status = message.toolCalls[position].status
            guard status == .running || status == .awaitingApproval else { continue }
            message.toolCalls[position].status = .failed
            message.toolCalls[position].isError = true
            message.toolCalls[position].output = "任务已中断，未收到工具结果。"
            message.toolCalls[position].finishedAt = Date()
            changed = true
        }
        if changed {
            sessions[index].messages[last] = message
        }
    }

    private func persistSession(_ session: ConversationSession, immediate: Bool = false) {
        StorageService.shared.scheduleSaveSession(session, orderedIDs: sessions.map { $0.id }, immediate: immediate)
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

    // MARK: - Dynamic Model-Aware Context Budget & Payload Builder

    private static func estimatedContextCharCapacity(for profile: ProviderProfile) -> Int {
        let model = profile.model.lowercased()
        let base = profile.normalizedBaseURL.lowercased()
        let isLocal = base.contains("localhost") || base.contains("127.0.0.1") || base.contains("192.168.") || base.contains("10.")

        if model.contains("gemini-2.5") || model.contains("gemini-2.0") || model.contains("gemini-1.5") {
            return 240_000
        }
        if model.contains("gpt-5") || model.contains("gpt-4.1") || model.contains("o3") || model.contains("o4")
            || model.contains("claude-4") || model.contains("claude-3.7") || model.contains("claude-sonnet") || model.contains("claude-opus") {
            return 180_000
        }
        if isLocal || model.contains(":3b") || model.contains(":7b") || model.contains(":8b") {
            return 48_000
        }
        if model.contains("gpt-4o") || model.contains("deepseek") || model.contains("qwen") || model.contains("kimi") || model.contains("moonshot") || model.contains("glm") {
            return 120_000
        }
        return 100_000
    }

    private func buildResponsesInputPayload(
        session: ConversationSession,
        profile: ProviderProfile,
        instructionsLength: Int = 2_000,
        hasTools: Bool = true
    ) -> [[String: Any]] {
        let totalCapacity = Self.estimatedContextCharCapacity(for: profile)
        let outputReserve = min(max(4_000, profile.maxTokens * 2), totalCapacity / 4)
        let toolSchemaReserve = hasTools ? 7_000 : 0
        let inputBudget = max(24_000, totalCapacity - instructionsLength - outputReserve - toolSchemaReserve)

        let messages = Array(session.messages.suffix(80))
        let userIndicesAll = messages.indices.filter { messages[$0].role == .user }
        let fullFidelityUserStart = userIndicesAll.count >= 2 ? userIndicesAll[userIndicesAll.count - 2] : 0

        let rawCosts: [Int] = messages.enumerated().map { idx, msg in
            let isAgedTool = msg.role == .tool && idx < fullFidelityUserStart
            let cap = isAgedTool ? 1_200 : (msg.role == .tool ? 14_000 : 20_000)
            let attCost = msg.attachments.count * 400
            return min(msg.content.count, cap) + attCost + 120
        }

        var totalCost = rawCosts.reduce(0, +)
        var start = 0
        while messages.count - start > 6 && totalCost > inputBudget {
            let next = messages[(start + 1)...].firstIndex(where: { $0.role == .user }) ?? (start + 1)
            totalCost -= rawCosts[start..<next].reduce(0, +)
            start = next
        }

        let slice = Array(messages.dropFirst(start))
        let usageRatio = Double(totalCost + instructionsLength + toolSchemaReserve) / Double(max(1, totalCapacity - outputReserve))
        let usagePct = min(100, max(1, Int(usageRatio * 100.0)))
        mutateRuntime(for: session.id) { $0.lastContextUsagePercent = usagePct }

        let tightCompaction = usageRatio >= 0.72
        let sliceUserIndices = slice.indices.filter { slice[$0].role == .user }
        let fullFidelityThreshold = sliceUserIndices.count >= 2 ? sliceUserIndices[sliceUserIndices.count - 2] : 0

        let imageUserIndices = slice.indices.filter {
            slice[$0].role == .user && !slice[$0].attachments.isEmpty
        }
        let allowedFullImageIndices = Set(imageUserIndices.suffix(2))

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
                if !msg.attachments.isEmpty {
                    let includeFullImages = profile.supportsVision && allowedFullImageIndices.contains(idx)
                    for att in msg.attachments where att.kind == .image {
                        if includeFullImages, let b64 = AttachmentStore.shared.loadBase64Data(for: att) {
                            contentParts.append([
                                "type": "input_image",
                                "image_url": "data:\(att.mimeType);base64,\(b64)"
                            ])
                        } else {
                            contentParts.append([
                                "type": "input_text",
                                "text": "[历史图片附件：\(att.fileName)]"
                            ])
                        }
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
                    let compactedOutput = Self.compactToolOutput(msg.content, isAged: isAged, tight: tightCompaction)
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

    private static func compactToolOutput(_ raw: String, isAged: Bool, tight: Bool) -> String {
        if isAged {
            let maxAllowed = tight ? 500 : 1_200
            guard raw.count > maxAllowed else { return raw }
            let headLen = tight ? 280 : 700
            let tailLen = tight ? 140 : 300
            let head = String(raw.prefix(headLen))
            let tail = String(raw.suffix(tailLen))
            return "\(head)\n\n...[已自动折叠历史工具输出，原文共 \(raw.count) 字符；如需完整内容请重新调用对应工具]...\n\n\(tail)"
        } else {
            let maxAllowed = tight ? 9_000 : 14_000
            guard raw.count > maxAllowed else { return raw }
            let headLen = tight ? 7_000 : 11_000
            let tailLen = tight ? 1_500 : 2_000
            let head = String(raw.prefix(headLen))
            let tail = String(raw.suffix(tailLen))
            return "\(head)\n\n...[输出过长已做首尾截取，原文共 \(raw.count) 字符]...\n\n\(tail)"
        }
    }

    // MARK: - Haptics

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard settings.hapticsEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.impactOccurred()
    }
}
