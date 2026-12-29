import Foundation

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

enum WorkspaceError: LocalizedError {
    case invalidPath(String)
    case fileNotFound(String)
    case targetNotFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let p): return "非法路径（禁止越界访问工作区外部）：\(p)"
        case .fileNotFound(let p): return "文件不存在：\(p)"
        case .targetNotFound(let p): return "未在 \(p) 中找到需要替换的目标文本"
        }
    }
}

/// Manages local sandboxed Workspaces inside the app's Documents directory
/// so users can inspect, edit, or import files directly via the iOS Files app.
final class WorkspaceManager {
    static let shared = WorkspaceManager()

    let documentsRoot: URL
    let workspacesRoot: URL
    let memoryFileURL: URL

    private let fm = FileManager.default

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

    func resolveSafeURL(workspace: String, relativePath: String) throws -> URL {
        let root = workspaceURL(named: workspace).standardizedFileURL
        var cleaned = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        let target = root.appendingPathComponent(cleaned).standardizedFileURL
        guard target.path == root.path || target.path.hasPrefix(root.path + "/") else {
            throw WorkspaceError.invalidPath(relativePath)
        }
        return target
    }

    // MARK: - File Operations

    func listFiles(workspace: String, subdirectory: String = "") throws -> [WorkspaceFileEntry] {
        let root = workspaceURL(named: workspace).standardizedFileURL
        let base = subdirectory.isEmpty ? root : try resolveSafeURL(workspace: workspace, relativePath: subdirectory)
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
        let url = try resolveSafeURL(workspace: workspace, relativePath: relativePath)
        guard fm.fileExists(atPath: url.path) else {
            throw WorkspaceError.fileNotFound(relativePath)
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

    func writeFile(workspace: String, relativePath: String, content: String) throws -> String {
        let url = try resolveSafeURL(workspace: workspace, relativePath: relativePath)
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return "已成功写入 \(relativePath)（\(content.utf8.count) 字节）"
    }

    func editFile(workspace: String, relativePath: String, target: String, replacement: String) throws -> String {
        let url = try resolveSafeURL(workspace: workspace, relativePath: relativePath)
        guard fm.fileExists(atPath: url.path) else {
            throw WorkspaceError.fileNotFound(relativePath)
        }
        guard !target.isEmpty else {
            throw WorkspaceError.targetNotFound("\(relativePath)（target 不能为空）")
        }
        let existing = try String(contentsOf: url, encoding: .utf8)
        let pieces = existing.components(separatedBy: target)
        let matchCount = pieces.count - 1
        guard matchCount > 0 else {
            let lineCount = existing.components(separatedBy: .newlines).count
            throw WorkspaceError.targetNotFound("\(relativePath)（共 \(lineCount) 行；未找到精确匹配片段，请先调用 read_file 核对原文和缩进后再重试）")
        }
        let updated = pieces.joined(separator: replacement)
        try updated.write(to: url, atomically: true, encoding: .utf8)
        let newLines = updated.components(separatedBy: .newlines).count
        return "已成功更新 \(relativePath)（精准替换 \(matchCount) 处，当前共 \(newLines) 行 / \(updated.utf8.count) 字节）"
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

    func deleteFile(workspace: String, relativePath: String) throws -> String {
        let url = try resolveSafeURL(workspace: workspace, relativePath: relativePath)
        guard fm.fileExists(atPath: url.path) else {
            throw WorkspaceError.fileNotFound(relativePath)
        }
        try fm.removeItem(at: url)
        return "已删除 \(relativePath)"
    }

    func importExternalFile(from sourceURL: URL, toWorkspace workspace: String) throws -> WorkspaceFileEntry {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let dest = try resolveSafeURL(workspace: workspace, relativePath: sourceURL.lastPathComponent)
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
