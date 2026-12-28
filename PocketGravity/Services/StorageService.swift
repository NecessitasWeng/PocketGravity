import Foundation

final class StorageService {
    static let shared = StorageService()

    private let baseDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.baseDirectory = appSupport.appendingPathComponent("PocketGravity/Data", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    func loadSettings() -> AppSettings {
        load(AppSettings.self, filename: "settings.json") ?? AppSettings()
    }

    func saveSettings(_ settings: AppSettings) {
        save(settings, filename: "settings.json")
    }

    func loadProfiles() -> [ProviderProfile] {
        if let profiles = load([ProviderProfile].self, filename: "profiles.json"), !profiles.isEmpty {
            return profiles
        }
        return ProviderProfile.defaultProfiles()
    }

    func saveProfiles(_ profiles: [ProviderProfile]) {
        save(profiles, filename: "profiles.json")
    }

    func loadSessions() -> [ConversationSession] {
        load([ConversationSession].self, filename: "sessions.json") ?? []
    }

    func saveSessions(_ sessions: [ConversationSession]) {
        save(sessions, filename: "sessions.json")
    }

    func loadSkills() -> [AgentSkill] {
        if let skills = load([AgentSkill].self, filename: "skills.json"), !skills.isEmpty {
            return skills
        }
        return AgentSkill.defaultSkills()
    }

    func saveSkills(_ skills: [AgentSkill]) {
        save(skills, filename: "skills.json")
    }

    private func load<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        let url = baseDirectory.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, filename: String) {
        let url = baseDirectory.appendingPathComponent(filename)
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
