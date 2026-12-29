import Foundation
import Combine

struct UsageLedger: Codable {
    var daily: [String: DailyUsageRecord] = [:]
    var byModel: [String: ModelUsageRecord] = [:]
}

/// Tracks daily & per-model Responses API token consumption locally on device.
@MainActor
final class UsageTracker: ObservableObject {
    static let shared = UsageTracker()

    @Published private(set) var dailyRecords: [DailyUsageRecord] = []
    @Published private(set) var modelRecords: [ModelUsageRecord] = []
    @Published private(set) var sessionTokens: TokenUsageSnapshot = TokenUsageSnapshot(inputTokens: 0, outputTokens: 0, reasoningTokens: 0)

    private var ledger = UsageLedger()
    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.pocketgravity.usage.io", qos: .utility)

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("PocketGravity/Data", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("usage.json")
        loadFromDisk()
    }

    func record(model: String, usage: TokenUsageSnapshot) {
        let day = Self.todayKey()
        var d = ledger.daily[day] ?? DailyUsageRecord(dayKey: day)
        d.requests += 1
        d.inputTokens += usage.inputTokens
        d.outputTokens += usage.outputTokens
        d.reasoningTokens += usage.reasoningTokens
        ledger.daily[day] = d

        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = cleanModel.isEmpty ? "unknown" : cleanModel
        var m = ledger.byModel[key] ?? ModelUsageRecord(model: key)
        m.requests += 1
        m.inputTokens += usage.inputTokens
        m.outputTokens += usage.outputTokens
        m.reasoningTokens += usage.reasoningTokens
        ledger.byModel[key] = m

        sessionTokens.inputTokens += usage.inputTokens
        sessionTokens.outputTokens += usage.outputTokens
        sessionTokens.reasoningTokens += usage.reasoningTokens

        // Prune records older than 60 days to keep file tiny
        if ledger.daily.count > 60 {
            let sortedKeys = ledger.daily.keys.sorted()
            for oldKey in sortedKeys.prefix(ledger.daily.count - 60) {
                ledger.daily.removeValue(forKey: oldKey)
            }
        }

        publishSorted()
        saveToDisk()
    }

    func resetAllUsage() {
        ledger = UsageLedger()
        sessionTokens = TokenUsageSnapshot(inputTokens: 0, outputTokens: 0, reasoningTokens: 0)
        publishSorted()
        saveToDisk()
    }

    var todayRecord: DailyUsageRecord {
        let key = Self.todayKey()
        return ledger.daily[key] ?? DailyUsageRecord(dayKey: key)
    }

    var last7Days: [DailyUsageRecord] {
        let cal = Calendar.current
        let fmt = Self.dayFormatter()
        let today = Date()
        return (0..<7).reversed().map { offset -> DailyUsageRecord in
            let date = cal.date(byAdding: .day, value: -offset, to: today) ?? today
            let key = fmt.string(from: date)
            return ledger.daily[key] ?? DailyUsageRecord(dayKey: key)
        }
    }

    var totalAllTimeTokens: Int {
        ledger.daily.values.reduce(0) { $0 + $1.totalTokens }
    }

    var totalAllTimeRequests: Int {
        ledger.daily.values.reduce(0) { $0 + $1.requests }
    }

    static func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(UsageLedger.self, from: data) else {
            publishSorted()
            return
        }
        ledger = decoded
        publishSorted()
    }

    private func saveToDisk() {
        let snapshot = ledger
        let url = fileURL
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func publishSorted() {
        dailyRecords = ledger.daily.values.sorted { $0.dayKey > $1.dayKey }
        modelRecords = ledger.byModel.values.sorted { $0.totalTokens > $1.totalTokens }
    }

    private static func todayKey() -> String {
        dayFormatter().string(from: Date())
    }

    private static func dayFormatter() -> DateFormatter {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        return fmt
    }
}
