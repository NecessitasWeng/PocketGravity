import Foundation

/// Sharded, failure-safe asynchronous background persistence layer.
/// - Stores each ConversationSession in its own atomic file (`sessions/<uuid>.json`) + lightweight order manifest.
/// - Startup recovery skips already-loaded UUIDs by filename BEFORE reading disk or decoding JSON.
/// - Retains failed dirty entries in memory on write errors and reports persistence errors to the UI for retry.
final class StorageService {
    static let shared = StorageService()

    /// Invoked on the main queue whenever a disk write fails (nil when recovered cleanly).
    var onPersistenceError: ((String?) -> Void)?

    private let baseDirectory: URL
    private let sessionsDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.pocketgravity.storage.io", qos: .utility)

    private var pendingSessions: [UUID: ConversationSession] = [:]
    private var pendingOrderIDs: [UUID]?
    private var pendingDeletedIDs = Set<UUID>()
    private var debounceWorkItem: DispatchWorkItem?
    private var lastReportedHadError = false

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.baseDirectory = appSupport.appendingPathComponent("PocketGravity/Data", isDirectory: true)
        self.sessionsDirectory = baseDirectory.appendingPathComponent("sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    }

    private func makeEncoder(pretty: Bool = false) -> JSONEncoder {
        let enc = JSONEncoder()
        if pretty {
            enc.outputFormatting = [.prettyPrinted]
        }
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    // MARK: - Settings / Profiles / Skills (Async Background Writes)

    func loadSettings() -> AppSettings {
        loadSync(AppSettings.self, filename: "settings.json") ?? AppSettings()
    }

    func saveSettings(_ settings: AppSettings) {
        saveAsync(settings, filename: "settings.json")
    }

    func loadProfiles() -> [ProviderProfile] {
        if let profiles = loadSync([ProviderProfile].self, filename: "profiles.json"), !profiles.isEmpty {
            return profiles
        }
        return ProviderProfile.defaultProfiles()
    }

    func saveProfiles(_ profiles: [ProviderProfile]) {
        saveAsync(profiles, filename: "profiles.json")
    }

    func loadSkills() -> [AgentSkill] {
        if let skills = loadSync([AgentSkill].self, filename: "skills.json"), !skills.isEmpty {
            return skills
        }
        return AgentSkill.defaultSkills()
    }

    func saveSkills(_ skills: [AgentSkill]) {
        saveAsync(skills, filename: "skills.json")
    }

    // MARK: - Sharded Session Storage + Legacy Migration

    func loadSessions() -> [ConversationSession] {
        let fm = FileManager.default
        let orderURL = baseDirectory.appendingPathComponent("sessions_order.json")

        // 1. Prefer sharded per-session storage if present
        if fm.fileExists(atPath: orderURL.path),
           let orderData = try? Data(contentsOf: orderURL),
           let orderedIDs = try? makeDecoder().decode([UUID].self, from: orderData) {
            let dec = makeDecoder()
            var loaded: [ConversationSession] = []
            var seen = Set<UUID>()

            for id in orderedIDs {
                let fileURL = sessionFileURL(for: id)
                if let data = try? Data(contentsOf: fileURL),
                   var session = try? dec.decode(ConversationSession.self, from: data) {
                    if offloadLegacyAttachmentsIfNeeded(&session) {
                        scheduleSaveSession(session, orderedIDs: orderedIDs)
                    }
                    loaded.append(session)
                    seen.insert(id)
                }
            }

            // Recover stray session JSON files ONLY for UUID filenames not already loaded
            if let files = try? fm.contentsOfDirectory(at: sessionsDirectory, includingPropertiesForKeys: nil) {
                for url in files where url.pathExtension == "json" {
                    let stem = url.deletingPathExtension().lastPathComponent
                    if let fileUUID = UUID(uuidString: stem), seen.contains(fileUUID) {
                        continue
                    }
                    if let data = try? Data(contentsOf: url),
                       var session = try? dec.decode(ConversationSession.self, from: data),
                       !seen.contains(session.id) {
                        _ = offloadLegacyAttachmentsIfNeeded(&session)
                        loaded.append(session)
                        seen.insert(session.id)
                    }
                }
            }
            return loaded
        }

        // 2. Seamless one-time migration from legacy monolithic sessions.json
        let legacyURL = baseDirectory.appendingPathComponent("sessions.json")
        if fm.fileExists(atPath: legacyURL.path),
           var legacySessions = loadSync([ConversationSession].self, filename: "sessions.json") {
            let enc = makeEncoder()
            for idx in legacySessions.indices {
                _ = offloadLegacyAttachmentsIfNeeded(&legacySessions[idx])
                if let data = try? enc.encode(legacySessions[idx]) {
                    try? data.write(to: sessionFileURL(for: legacySessions[idx].id), options: .atomic)
                }
            }
            let ids = legacySessions.map { $0.id }
            if let orderData = try? enc.encode(ids) {
                try? orderData.write(to: orderURL, options: .atomic)
            }
            let backupURL = baseDirectory.appendingPathComponent("sessions.legacy.bak")
            try? fm.removeItem(at: backupURL)
            try? fm.moveItem(at: legacyURL, to: backupURL)
            return legacySessions
        }

        return []
    }

    /// Schedules an asynchronous, debounced write of ONLY the dirty session + order manifest.
    func scheduleSaveSession(_ session: ConversationSession, orderedIDs: [UUID], immediate: Bool = false) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingSessions[session.id] = session
            self.pendingDeletedIDs.remove(session.id)
            self.pendingOrderIDs = orderedIDs
            self.rescheduleFlush(immediate: immediate)
        }
    }

    func scheduleSaveAllSessions(_ sessions: [ConversationSession]) {
        let ordered = sessions.map { $0.id }
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            for s in sessions {
                self.pendingSessions[s.id] = s
                self.pendingDeletedIDs.remove(s.id)
            }
            self.pendingOrderIDs = ordered
            self.rescheduleFlush(immediate: false)
        }
    }

    func scheduleDeleteSession(_ id: UUID, orderedIDs: [UUID]) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingSessions.removeValue(forKey: id)
            self.pendingDeletedIDs.insert(id)
            self.pendingOrderIDs = orderedIDs
            self.rescheduleFlush(immediate: true)
        }
    }

    /// Retries any previously failed disk writes immediately.
    func retryPendingSaves() {
        ioQueue.async { [weak self] in
            self?.performFlushLocked()
        }
    }

    /// Synchronously drains all queued disk writes (call on app background/resign active).
    func flushSync() {
        ioQueue.sync {
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.performFlushLocked()
        }
    }

    // MARK: - Internal Helpers

    private func sessionFileURL(for id: UUID) -> URL {
        sessionsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func rescheduleFlush(immediate: Bool) {
        debounceWorkItem?.cancel()
        if immediate {
            debounceWorkItem = nil
            performFlushLocked()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.performFlushLocked()
        }
        debounceWorkItem = work
        ioQueue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// Writes pending changes atomically and RETAINS any entry whose disk write fails so no session is silently lost.
    private func performFlushLocked() {
        let enc = makeEncoder()
        let fm = FileManager.default
        var errors: [String] = []

        if !pendingDeletedIDs.isEmpty {
            var stillPendingDeletes = Set<UUID>()
            for id in pendingDeletedIDs {
                let target = sessionFileURL(for: id)
                if fm.fileExists(atPath: target.path) {
                    do {
                        try fm.removeItem(at: target)
                    } catch {
                        stillPendingDeletes.insert(id)
                        errors.append(error.localizedDescription)
                    }
                }
            }
            pendingDeletedIDs = stillPendingDeletes
        }

        if !pendingSessions.isEmpty {
            var failedSessions: [UUID: ConversationSession] = [:]
            for (id, var session) in pendingSessions {
                _ = offloadLegacyAttachmentsIfNeeded(&session)
                do {
                    let data = try enc.encode(session)
                    try data.write(to: sessionFileURL(for: id), options: .atomic)
                } catch {
                    failedSessions[id] = session
                    errors.append(error.localizedDescription)
                }
            }
            pendingSessions = failedSessions
        }

        if let ids = pendingOrderIDs {
            let orderURL = baseDirectory.appendingPathComponent("sessions_order.json")
            do {
                let data = try enc.encode(ids)
                try data.write(to: orderURL, options: .atomic)
                pendingOrderIDs = nil
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        if let firstErr = errors.first {
            lastReportedHadError = true
            let msg = "会话保存失败（已保留在内存中，请检查剩余空间后重试）：\(firstErr)"
            DispatchQueue.main.async { [weak self] in
                self?.onPersistenceError?(msg)
            }
        } else if lastReportedHadError {
            lastReportedHadError = false
            DispatchQueue.main.async { [weak self] in
                self?.onPersistenceError?(nil)
            }
        }
    }

    private func offloadLegacyAttachmentsIfNeeded(_ session: inout ConversationSession) -> Bool {
        var didChange = false
        for mIdx in session.messages.indices {
            for aIdx in session.messages[mIdx].attachments.indices {
                let att = session.messages[mIdx].attachments[aIdx]
                if att.localRelativePath == nil && !att.base64Data.isEmpty {
                    let migrated = AttachmentStore.shared.offloadLegacyBase64(att)
                    if migrated.localRelativePath != nil {
                        session.messages[mIdx].attachments[aIdx] = migrated
                        didChange = true
                    }
                }
            }
        }
        return didChange
    }

    private func loadSync<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        let url = baseDirectory.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? makeDecoder().decode(type, from: data)
    }

    private func saveAsync<T: Encodable>(_ value: T, filename: String) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            let url = self.baseDirectory.appendingPathComponent(filename)
            do {
                let data = try self.makeEncoder(pretty: true).encode(value)
                try data.write(to: url, options: .atomic)
            } catch {
                let msg = "配置保存失败（\(filename)）：\(error.localizedDescription)"
                DispatchQueue.main.async { [weak self] in
                    self?.onPersistenceError?(msg)
                }
            }
        }
    }
}
