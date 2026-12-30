import Foundation
import CryptoKit

struct WorkspaceFileEntry: Identifiable, Equatable {
    var id: String { relativePath }
    let relativePath: String
    let name: String
    let isDirectory: Bool
    let sizeBytes: Int64
    let modifiedAt: Date
    let fileURL: URL

    var fileExtension: String {
        fileURL.pathExtension.lowercased()
    }

    var isHTML: Bool {
        fileExtension == "html" || fileExtension == "htm"
    }

    var isMarkdown: Bool {
        fileExtension == "md" || fileExtension == "markdown"
    }

    var formattedSize: String {
        if isDirectory { return "目录" }
        if sizeBytes < 1024 { return "\(sizeBytes) B" }
        if sizeBytes < 1024 * 1024 { return String(format: "%.1f KB", Double(sizeBytes) / 1024.0) }
        return String(format: "%.2f MB", Double(sizeBytes) / (1024.0 * 1024.0))
    }
}

/// Recoverable file mutation snapshot supporting 1-tap undo & change audit trail.
struct FileChangeRecord: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    let workspace: String
    let relativePath: String
    let toolName: String
    let diffSummary: String?
    let existedBefore: Bool
    let backupFileName: String?
    let timestamp: Date
    var undone: Bool = false
}

enum WorkspaceError: LocalizedError {
    case invalidPath(String)
    case cannotModifyWorkspaceRoot
    case directoryNotAllowed(String)
    case fileNotFound(String)
    case targetNotFound(String)
    case staleFileConflict(String)
    case noBackupAvailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let p): return "非法路径（禁止越界访问工作区外部）：\(p)"
        case .cannotModifyWorkspaceRoot: return "安全拦截：禁止直接删除或覆写工作区根目录，请指定具体文件路径。"
        case .directoryNotAllowed(let p): return "安全拦截：\(p) 是目录，delete_file 仅允许删除具体文件，不能递归删除目录。"
        case .fileNotFound(let p): return "文件不存在：\(p)"
        case .targetNotFound(let p): return "未在 \(p) 中找到需要替换的目标文本"
        case .staleFileConflict(let p): return "文件 \(p) 在等待确认期间已发生变更，为防覆盖冲突已中止本次修改，请重新读取文件后再操作。"
        case .noBackupAvailable(let p): return "未找到 \(p) 的可恢复历史版本。"
        }
    }
}

/// Manages local sandboxed Workspaces inside the app's Documents directory
/// with root-protection guards, file-vs-directory separation, content fingerprinting,
/// and recoverable pre-mutation snapshots stored in hidden `.pg_history/` directories.
final class WorkspaceManager {
    static let shared = WorkspaceManager()

    let documentsRoot: URL
    let workspacesRoot: URL
    let memoryFileURL: URL

    private let fm = FileManager.default
    private let historyLock = NSLock()
    private let maxHistoryRecordsPerWorkspace = 25

    private init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        self.documentsRoot = docs
        self.workspacesRoot = docs.appendingPathComponent("Workspaces", isDirectory: true)
        let memoryDir = docs.appendingPathComponent("Memory", isDirectory: true)
        self.memoryFileURL = memoryDir.appendingPathComponent("memory.md")

        try? fm.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)
        try? fm.createDirectory(at: memoryDir, withIntermediateDirectories: true)
        _ = workspaceURL(named: "Default")

        if !fm.fileExists(atPath: memoryFileURL.path) {
            let initial = "# PocketGravity 长期记忆\n\n- （Agent 会在这里记录你的偏好与长期上下文）\n"
            try? initial.write(to: memoryFileURL, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Workspaces

    func listWorkspaces() -> [String] {
        guard let items = try? fm.contentsOfDirectory(at: workspacesRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return ["Default"]
        }
        var names = items.compactMap { url -> String? in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return isDir ? url.lastPathComponent : nil
        }.sorted()
        if !names.contains("Default") {
            _ = workspaceURL(named: "Default")
            names.insert("Default", at: 0)
        }
        return names
    }

    func sanitizeWorkspaceName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.replacingOccurrences(of: "[/\\\\:*?\"<>|]+", with: "_", options: .regularExpression)
        return safe.isEmpty ? "Default" : safe
    }

    @discardableResult
    func workspaceURL(named name: String) -> URL {
        let safe = sanitizeWorkspaceName(name)
        let url = workspacesRoot.appendingPathComponent(safe, isDirectory: true)
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    /// Resolves a path inside the workspace (allows workspace root ONLY for directory listing).
    func resolveSafeURL(workspace: String, relativePath: String) throws -> URL {
        let root = workspaceURL(named: workspace).standardizedFileURL
        var cleaned = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        let target = cleaned.isEmpty ? root : root.appendingPathComponent(cleaned).standardizedFileURL
        guard target.path == root.path || target.path.hasPrefix(root.path + "/") else {
            throw WorkspaceError.invalidPath(relativePath)
        }
        return target
    }

    /// Strict file-target resolver: rejects empty paths, ".", workspace root, and hidden `.pg_history` internals.
    func resolveSafeFileURL(workspace: String, relativePath: String) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "./", trimmed != "/" else {
            throw WorkspaceError.cannotModifyWorkspaceRoot
        }
        let root = workspaceURL(named: workspace).standardizedFileURL
        let target = try resolveSafeURL(workspace: workspace, relativePath: trimmed)
        guard target.path != root.path, target.path.hasPrefix(root.path + "/") else {
            throw WorkspaceError.cannotModifyWorkspaceRoot
        }
        let relFromRoot = String(target.path.dropFirst(root.path.count + 1))
        if relFromRoot == ".pg_history" || relFromRoot.hasPrefix(".pg_history/") {
            throw WorkspaceError.invalidPath(relativePath)
        }
        return target
    }

    // MARK: - Content Fingerprinting & Raw Reads (For Accurate Diff & Conflict Guard)

    /// Reads the complete raw UTF-8 text of a file without truncation (returns nil if file does not exist).
    func readRawFileIfExists(workspace: String, relativePath: String) throws -> String? {
        let url = try resolveSafeFileURL(workspace: workspace, relativePath: relativePath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return nil
        }
        if isDir.boolValue {
            throw WorkspaceError.directoryNotAllowed(relativePath)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Returns a deterministic SHA-256 fingerprint of the current file bytes (or `<missing>`).
    func contentFingerprint(workspace: String, relativePath: String) -> String {
        guard let url = try? resolveSafeFileURL(workspace: workspace, relativePath: relativePath),
              let data = try? Data(contentsOf: url) else {
            return "<missing>"
        }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Recoverable File Snapshots & Undo

    private func historyDirectory(for workspace: String) -> URL {
        let dir = workspaceURL(named: workspace).appendingPathComponent(".pg_history", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func historyIndexURL(for workspace: String) -> URL {
        historyDirectory(for: workspace).appendingPathComponent("index.json")
    }

    func loadRecentChanges(workspace: String? = nil) -> [FileChangeRecord] {
        historyLock.lock()
        defer { historyLock.unlock() }
        let targets = workspace.map { [$0] } ?? listWorkspaces()
        var all: [FileChangeRecord] = []
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        for ws in targets {
            let idxURL = historyIndexURL(for: ws)
            if let data = try? Data(contentsOf: idxURL),
               let items = try? dec.decode([FileChangeRecord].self, from: data) {
                all.append(contentsOf: items)
            }
        }
        return all.sorted { $0.timestamp > $1.timestamp }
    }

    @discardableResult
    private func saveSnapshotBeforeMutation(
        workspace: String,
        relativePath: String,
        toolName: String,
        diffSummary: String?
    ) -> FileChangeRecord? {
        historyLock.lock()
        defer { historyLock.unlock() }

        guard let targetURL = try? resolveSafeFileURL(workspace: workspace, relativePath: relativePath) else {
            return nil
        }
        let histDir = historyDirectory(for: workspace)
        let recordID = UUID()
        var existedBefore = false
        var backupFileName: String? = nil

        var isDir: ObjCBool = false
        if fm.fileExists(atPath: targetURL.path, isDirectory: &isDir), !isDir.boolValue,
           let oldData = try? Data(contentsOf: targetURL) {
            existedBefore = true
            let bName = "\(recordID.uuidString).bak"
            let bURL = histDir.appendingPathComponent(bName)
            try? oldData.write(to: bURL, options: .atomic)
            backupFileName = bName
        }

        let record = FileChangeRecord(
            id: recordID,
            workspace: workspace,
            relativePath: relativePath,
            toolName: toolName,
            diffSummary: diffSummary,
            existedBefore: existedBefore,
            backupFileName: backupFileName,
            timestamp: Date(),
            undone: false
        )

        var existing = readIndexLocked(workspace: workspace)
        existing.insert(record, at: 0)
        if existing.count > maxHistoryRecordsPerWorkspace {
            let dropped = existing.suffix(from: maxHistoryRecordsPerWorkspace)
            for old in dropped {
                if let bName = old.backupFileName {
                    try? fm.removeItem(at: histDir.appendingPathComponent(bName))
                }
            }
            existing = Array(existing.prefix(maxHistoryRecordsPerWorkspace))
        }
        writeIndexLocked(existing, workspace: workspace)
        return record
    }

    func undoFileChange(_ record: FileChangeRecord) throws -> String {
        historyLock.lock()
        defer { historyLock.unlock() }

        let targetURL = try resolveSafeFileURL(workspace: record.workspace, relativePath: record.relativePath)
        let histDir = historyDirectory(for: record.workspace)

        if record.existedBefore {
            guard let bName = record.backupFileName else {
                throw WorkspaceError.noBackupAvailable(record.relativePath)
            }
            let backupURL = histDir.appendingPathComponent(bName)
            guard let data = try? Data(contentsOf: backupURL) else {
                throw WorkspaceError.noBackupAvailable(record.relativePath)
            }
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: targetURL, options: .atomic)
        } else {
            if fm.fileExists(atPath: targetURL.path) {
                try fm.removeItem(at: targetURL)
            }
        }

        var items = readIndexLocked(workspace: record.workspace)
        if let idx = items.firstIndex(where: { $0.id == record.id }) {
            items[idx].undone = true
            writeIndexLocked(items, workspace: record.workspace)
        }

        return record.existedBefore
            ? "已恢复 \(record.relativePath) 至修改前版本"
            : "已撤销新建文件 \(record.relativePath)"
    }

    private func readIndexLocked(workspace: String) -> [FileChangeRecord] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: historyIndexURL(for: workspace)),
              let decoded = try? dec.decode([FileChangeRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func writeIndexLocked(_ records: [FileChangeRecord], workspace: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(records) else { return }
        try? data.write(to: historyIndexURL(for: workspace), options: .atomic)
    }

    // MARK: - File Operations

    func listFiles(workspace: String, subdirectory: String = "") throws -> [WorkspaceFileEntry] {
        let root = workspaceURL(named: workspace).standardizedFileURL
        let base = subdirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? root
            : try resolveSafeURL(workspace: workspace, relativePath: subdirectory)
        guard fm.fileExists(atPath: base.path) else {
            return []
        }

        var entries: [WorkspaceFileEntry] = []
        guard let enumerator = fm.enumerator(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        for case let fileURL as URL in enumerator {
            let std = fileURL.standardizedFileURL
            let rel: String
            if std.path.hasPrefix(root.path + "/") {
                rel = String(std.path.dropFirst(root.path.count + 1))
            } else {
                rel = std.lastPathComponent
            }
            let values = try? std.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let isDir = values?.isDirectory ?? false
            let size = Int64(values?.fileSize ?? 0)
            let mod = values?.contentModificationDate ?? Date()

            entries.append(WorkspaceFileEntry(
                relativePath: rel,
                name: std.lastPathComponent,
                isDirectory: isDir,
                sizeBytes: size,
                modifiedAt: mod,
                fileURL: std
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }
    }

    func readFile(workspace: String, relativePath: String, startLine: Int? = nil, endLine: Int? = nil) throws -> String {
        let url = try resolveSafeFileURL(workspace: workspace, relativePath: relativePath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw WorkspaceError.fileNotFound(relativePath)
        }
        if isDir.boolValue {
            throw WorkspaceError.directoryNotAllowed(relativePath)
        }
        let content = try String(contentsOf: url, encoding: .utf8)
        let lines = content.components(separatedBy: .newlines)

        let start = max(1, startLine ?? 1)
        let end = min(lines.count, endLine ?? lines.count)
        if startLine == nil && endLine == nil && content.count <= 16000 {
            return content
        }
        guard start <= end, start - 1 < lines.count else {
            return "(指定行范围超出文件总行数 \(lines.count))"
        }
        let slice = lines[(start - 1)..<end]
        let numbered = slice.enumerated().map { idx, line in
            "\(start + idx): \(line)"
        }.joined(separator: "\n")

        if numbered.count > 16000 {
            return String(numbered.prefix(16000)) + "\n...(内容过长已截断，请指定 start_line/end_line 分段读取)"
        }
        return numbered
    }

    @discardableResult
    func writeFile(
        workspace: String,
        relativePath: String,
        content: String,
        expectedFingerprint: String? = nil,
        recordSnapshot: Bool = true,
        diffSummary: String? = nil
    ) throws -> (message: String, snapshot: FileChangeRecord?) {
        let url = try resolveSafeFileURL(workspace: workspace, relativePath: relativePath)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            throw WorkspaceError.directoryNotAllowed(relativePath)
        }
        if let expected = expectedFingerprint {
            let actual = contentFingerprint(workspace: workspace, relativePath: relativePath)
            if actual != expected {
                throw WorkspaceError.staleFileConflict(relativePath)
            }
        }
        let snapshot = recordSnapshot
            ? saveSnapshotBeforeMutation(workspace: workspace, relativePath: relativePath, toolName: "write_file", diffSummary: diffSummary)
            : nil
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        let msg = "已成功写入 \(relativePath)（\(content.utf8.count) 字节）"
        return (msg, snapshot)
    }

    @discardableResult
    func editFile(
        workspace: String,
        relativePath: String,
        target: String,
        replacement: String,
        expectedFingerprint: String? = nil,
        diffSummary: String? = nil
    ) throws -> (message: String, snapshot: FileChangeRecord?) {
        let url = try resolveSafeFileURL(workspace: workspace, relativePath: relativePath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw WorkspaceError.fileNotFound(relativePath)
        }
        if isDir.boolValue {
            throw WorkspaceError.directoryNotAllowed(relativePath)
        }
        guard !target.isEmpty else {
            throw WorkspaceError.targetNotFound("\(relativePath)（target 不能为空）")
        }
        if let expected = expectedFingerprint {
            let actual = contentFingerprint(workspace: workspace, relativePath: relativePath)
            if actual != expected {
                throw WorkspaceError.staleFileConflict(relativePath)
            }
        }
        let existing = try String(contentsOf: url, encoding: .utf8)
        let pieces = existing.components(separatedBy: target)
        let matchCount = pieces.count - 1
        guard matchCount > 0 else {
            let lineCount = existing.components(separatedBy: .newlines).count
            throw WorkspaceError.targetNotFound("\(relativePath)（共 \(lineCount) 行；未找到精确匹配片段，请先调用 read_file 核对原文和缩进后再重试）")
        }
        let snapshot = saveSnapshotBeforeMutation(workspace: workspace, relativePath: relativePath, toolName: "edit_file", diffSummary: diffSummary)
        let updated = pieces.joined(separator: replacement)
        try updated.write(to: url, atomically: true, encoding: .utf8)
        let newLines = updated.components(separatedBy: .newlines).count
        let msg = "已成功更新 \(relativePath)（精准替换 \(matchCount) 处，当前共 \(newLines) 行 / \(updated.utf8.count) 字节）"
        return (msg, snapshot)
    }

    func searchFiles(workspace: String, query: String) throws -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "搜索关键词不能为空" }
        let entries = try listFiles(workspace: workspace).filter { !$0.isDirectory }
        var matches: [String] = []

        for entry in entries {
            guard entry.sizeBytes < 1_000_000,
                  let text = try? String(contentsOf: entry.fileURL, encoding: .utf8) else {
                continue
            }
            let lines = text.components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() {
                if line.range(of: trimmed, options: [.caseInsensitive]) != nil {
                    matches.append("\(entry.relativePath):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces))")
                    if matches.count >= 60 { break }
                }
            }
            if matches.count >= 60 { break }
        }

        if matches.isEmpty {
            return "在工作区「\(workspace)」中未找到匹配 \"\(trimmed)\" 的内容。"
        }
        return matches.joined(separator: "\n")
    }

    /// Safe file deletion: rejects workspace root AND refuses directories unless `allowDirectory` is explicitly true.
    @discardableResult
    func deleteFile(
        workspace: String,
        relativePath: String,
        allowDirectory: Bool = false,
        expectedFingerprint: String? = nil,
        diffSummary: String? = nil
    ) throws -> (message: String, snapshot: FileChangeRecord?) {
        let url = try resolveSafeFileURL(workspace: workspace, relativePath: relativePath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw WorkspaceError.fileNotFound(relativePath)
        }
        if isDir.boolValue && !allowDirectory {
            throw WorkspaceError.directoryNotAllowed(relativePath)
        }
        if let expected = expectedFingerprint, !isDir.boolValue {
            let actual = contentFingerprint(workspace: workspace, relativePath: relativePath)
            if actual != expected {
                throw WorkspaceError.staleFileConflict(relativePath)
            }
        }
        let snapshot = isDir.boolValue
            ? nil
            : saveSnapshotBeforeMutation(workspace: workspace, relativePath: relativePath, toolName: "delete_file", diffSummary: diffSummary)
        try fm.removeItem(at: url)
        return ("已删除 \(relativePath)", snapshot)
    }

    func importExternalFile(from sourceURL: URL, toWorkspace workspace: String) throws -> WorkspaceFileEntry {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let dest = try resolveSafeFileURL(workspace: workspace, relativePath: sourceURL.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: sourceURL, to: dest)
        let values = try? dest.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return WorkspaceFileEntry(
            relativePath: dest.lastPathComponent,
            name: dest.lastPathComponent,
            isDirectory: false,
            sizeBytes: Int64(values?.fileSize ?? 0),
            modifiedAt: values?.contentModificationDate ?? Date(),
            fileURL: dest
        )
    }

    // MARK: - Persistent Memory

    func readMemory() -> String {
        (try? String(contentsOf: memoryFileURL, encoding: .utf8)) ?? ""
    }

    func writeMemory(_ content: String, append: Bool) throws -> String {
        if append {
            let current = readMemory()
            let separator = current.hasSuffix("\n") || current.isEmpty ? "" : "\n"
            let combined = current + separator + content + "\n"
            try combined.write(to: memoryFileURL, atomically: true, encoding: .utf8)
            return "已追加到长期记忆（当前总计 \(combined.count) 字符）"
        } else {
            try content.write(to: memoryFileURL, atomically: true, encoding: .utf8)
            return "已更新长期记忆（\(content.count) 字符）"
        }
    }
}
