import Foundation

enum SkillImportError: LocalizedError {
    case invalidURL(String)
    case downloadFailed(String)
    case emptyContent
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let s): return "无效的 Skill 链接：\(s)"
        case .downloadFailed(let s): return "下载 Skill 失败：\(s)"
        case .emptyContent: return "SKILL.md 内容为空"
        case .notFound(let s): return "未找到名为「\(s)」的技能"
        }
    }
}

/// Manages standard Antigravity / Claude Code `SKILL.md` skills stored in
/// `Documents/Skills/<skill-slug>/SKILL.md` (accessible directly from the iOS Files app!).
final class SkillManager {
    static let shared = SkillManager()

    let skillsRoot: URL
    private let fm = FileManager.default

    private init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        self.skillsRoot = docs.appendingPathComponent("Skills", isDirectory: true)
        try? fm.createDirectory(at: skillsRoot, withIntermediateDirectories: true)
    }

    // MARK: - Sync & Scan Documents/Skills

    /// Ensures default starter skills exist on disk and merges any `SKILL.md` folders
    /// copied by the user via iOS Files / AirDrop / iCloud Drive.
    func syncAndLoadSkills(existing: [AgentSkill]) -> [AgentSkill] {
        var bySlug: [String: AgentSkill] = [:]
        for skill in existing {
            bySlug[skill.effectiveSlug] = skill
        }

        // Seed built-in starter skills into Documents/Skills so users can see the exact SKILL.md format
        if existing.isEmpty {
            for builtIn in AgentSkill.defaultSkills() {
                bySlug[builtIn.effectiveSlug] = builtIn
                writeSkillMarkdownToDisk(builtIn)
            }
        } else {
            // Ensure existing metadata skills also have a SKILL.md on disk if not present
            for skill in existing {
                let dir = skillsRoot.appendingPathComponent(skill.effectiveSlug, isDirectory: true)
                let mdURL = dir.appendingPathComponent("SKILL.md")
                if !fm.fileExists(atPath: mdURL.path) {
                    writeSkillMarkdownToDisk(skill)
                }
            }
        }

        // Scan disk for any newly dropped SKILL.md folders or standalone .md files
        guard let items = try? fm.contentsOfDirectory(
            at: skillsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return Array(bySlug.values).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        var discoveredSlugs = Set<String>()

        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                let skillFile = findSkillMarkdown(in: item)
                guard let mdURL = skillFile,
                      let raw = try? String(contentsOf: mdURL, encoding: .utf8) else {
                    continue
                }
                let slug = item.lastPathComponent
                discoveredSlugs.insert(slug)
                let parsed = parseSkillMarkdown(raw, fallbackName: slug)
                let refs = listReferenceFiles(in: item, excluding: mdURL.lastPathComponent)

                if var existingSkill = bySlug[slug] {
                    existingSkill.name = parsed.name
                    existingSkill.summary = parsed.description
                    existingSkill.instructions = parsed.body
                    existingSkill.referenceFiles = refs
                    bySlug[slug] = existingSkill
                } else {
                    bySlug[slug] = AgentSkill(
                        slug: slug,
                        name: parsed.name,
                        summary: parsed.description,
                        instructions: parsed.body,
                        isEnabled: true,
                        alwaysInjectFullBody: false,
                        isBuiltIn: false,
                        referenceFiles: refs
                    )
                }
            } else if item.pathExtension.lowercased() == "md" {
                // Standalone .md file dropped directly into Documents/Skills/ -> promote into folder/SKILL.md
                if let raw = try? String(contentsOf: item, encoding: .utf8) {
                    let fallback = item.deletingPathExtension().lastPathComponent
                    let parsed = parseSkillMarkdown(raw, fallbackName: fallback)
                    let slug = sanitizeSlug(parsed.name.isEmpty ? fallback : parsed.name)
                    let folder = skillsRoot.appendingPathComponent(slug, isDirectory: true)
                    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    let target = folder.appendingPathComponent("SKILL.md")
                    try? raw.write(to: target, atomically: true, encoding: .utf8)
                    try? fm.removeItem(at: item)
                    discoveredSlugs.insert(slug)

                    bySlug[slug] = AgentSkill(
                        slug: slug,
                        name: parsed.name,
                        summary: parsed.description,
                        instructions: parsed.body,
                        isEnabled: true,
                        alwaysInjectFullBody: false,
                        isBuiltIn: false,
                        referenceFiles: []
                    )
                }
            }
        }

        // Remove skills that were deleted from disk externally
        let finalSkills = bySlug.values.filter { discoveredSlugs.contains($0.effectiveSlug) }
        return finalSkills.sorted { lhs, rhs in
            if lhs.isEnabled != rhs.isEnabled { return lhs.isEnabled }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func safeSkillDirectory(for rawSlug: String) -> URL? {
        let cleanSlug = sanitizeSlug(rawSlug)
        guard !cleanSlug.isEmpty, cleanSlug != ".", cleanSlug != ".." else { return nil }
        let root = skillsRoot.standardizedFileURL
        let dir = root.appendingPathComponent(cleanSlug, isDirectory: true).standardizedFileURL
        guard dir.path != root.path, dir.path.hasPrefix(root.path + "/") else { return nil }
        return dir
    }

    // MARK: - Save / Delete

    @discardableResult
    func saveSkill(_ skill: AgentSkill) -> AgentSkill {
        var normalized = skill
        normalized.slug = sanitizeSlug(skill.slug.isEmpty ? skill.name : skill.slug)
        writeSkillMarkdownToDisk(normalized)
        if let dir = safeSkillDirectory(for: normalized.slug) {
            normalized.referenceFiles = listReferenceFiles(in: dir, excluding: "SKILL.md")
        }
        return normalized
    }

    func deleteSkill(_ skill: AgentSkill) {
        guard let dir = safeSkillDirectory(for: skill.effectiveSlug) else { return }
        try? fm.removeItem(at: dir)
    }

    // MARK: - Importers (Files / Folder / GitHub URL / Raw Markdown)

    /// Import a single `SKILL.md` file or an entire Skill directory selected via iOS Document Picker.
    func importFromFileURL(_ url: URL) throws -> AgentSkill {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDir {
            guard let mdURL = findSkillMarkdown(in: url),
                  let raw = try? String(contentsOf: mdURL, encoding: .utf8) else {
                throw SkillImportError.notFound("所选目录中未找到 SKILL.md")
            }
            let parsed = parseSkillMarkdown(raw, fallbackName: url.lastPathComponent)
            let slug = sanitizeSlug(url.lastPathComponent)
            let destDir = skillsRoot.appendingPathComponent(slug, isDirectory: true)
            if fm.fileExists(atPath: destDir.path) {
                try fm.removeItem(at: destDir)
            }
            try fm.copyItem(at: url, to: destDir)
            let refs = listReferenceFiles(in: destDir, excluding: mdURL.lastPathComponent)
            return AgentSkill(
                slug: slug,
                name: parsed.name,
                summary: parsed.description,
                instructions: parsed.body,
                isEnabled: true,
                alwaysInjectFullBody: false,
                isBuiltIn: false,
                referenceFiles: refs
            )
        } else {
            let raw = try String(contentsOf: url, encoding: .utf8)
            let fallback = url.deletingPathExtension().lastPathComponent
            let nameHint = fallback.lowercased() == "skill"
                ? url.deletingLastPathComponent().lastPathComponent
                : fallback
            return try importFromRawMarkdown(raw, fallbackName: nameHint, sourceURL: nil)
        }
    }

    /// Import directly from a remote URL (auto-converts GitHub blob URLs to raw.githubusercontent.com).
    func importFromRemoteURL(_ urlString: String) async throws -> AgentSkill {
        let normalized = normalizeGitHubRawURL(urlString.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = URL(string: normalized), let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") else {
            throw SkillImportError.invalidURL(urlString)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("PocketGravity-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw SkillImportError.downloadFailed("HTTP \(code)")
        }
        guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillImportError.emptyContent
        }

        let last = url.deletingPathExtension().lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        let fallback = (last.lowercased() == "skill" && !parent.isEmpty) ? parent : last
        return try importFromRawMarkdown(text, fallbackName: fallback, sourceURL: urlString)
    }

    func importFromRawMarkdown(_ raw: String, fallbackName: String, sourceURL: String? = nil) throws -> AgentSkill {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SkillImportError.emptyContent }

        let parsed = parseSkillMarkdown(raw, fallbackName: fallbackName)
        let slug = sanitizeSlug(parsed.name.isEmpty ? fallbackName : parsed.name)
        let dir = skillsRoot.appendingPathComponent(slug, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("SKILL.md")
        try raw.write(to: target, atomically: true, encoding: .utf8)

        let refs = listReferenceFiles(in: dir, excluding: "SKILL.md")
        return AgentSkill(
            slug: slug,
            name: parsed.name,
            summary: parsed.description,
            instructions: parsed.body,
            isEnabled: true,
            alwaysInjectFullBody: false,
            isBuiltIn: false,
            sourceURL: sourceURL,
            referenceFiles: refs
        )
    }

    // MARK: - Agent Runtime Tool: read_skill

    func readSkillForAgent(nameOrSlug: String, referenceFile: String?, skills: [AgentSkill]) throws -> String {
        let target = nameOrSlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let enabledSkills = skills.filter { $0.isEnabled }
        let searchPool = enabledSkills.isEmpty ? skills : enabledSkills
        guard let skill = searchPool.first(where: {
            $0.effectiveSlug.lowercased() == target || $0.name.lowercased() == target
        }) ?? searchPool.first(where: {
            $0.effectiveSlug.lowercased().contains(target) || $0.name.lowercased().contains(target)
        }) else {
            let names = enabledSkills.map { "\($0.effectiveSlug) (\($0.name))" }.joined(separator: ", ")
            throw SkillImportError.notFound("\(nameOrSlug)。当前已启用技能：\(names.isEmpty ? "无" : names)")
        }

        guard let dir = safeSkillDirectory(for: skill.effectiveSlug) else {
            throw SkillImportError.notFound(nameOrSlug)
        }

        if let ref = referenceFile?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
            let cleaned = ref.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let refURL = dir.appendingPathComponent(cleaned).standardizedFileURL
            guard refURL.path.hasPrefix(dir.path + "/"), fm.fileExists(atPath: refURL.path) else {
                let available = skill.referenceFiles.isEmpty ? "无" : skill.referenceFiles.joined(separator: ", ")
                return "未找到参考文件「\(ref)」。该技能包含的参考文件：\(available)"
            }
            let content = try String(contentsOf: refURL, encoding: .utf8)
            return String(content.prefix(16000))
        }

        var output = "# Skill: \(skill.name) (\(skill.effectiveSlug))\n"
        if !skill.summary.isEmpty {
            output += "描述：\(skill.summary)\n"
        }
        if !skill.referenceFiles.isEmpty {
            output += "附带参考文件（可再次调用 read_skill 并传 reference_file 读取）：\(skill.referenceFiles.joined(separator: ", "))\n"
        }
        output += "\n---\n\n\(skill.instructions)"
        return String(output.prefix(20000))
    }

    func exportSkillMarkdown(_ skill: AgentSkill) -> String {
        let safeDesc = skill.summary.replacingOccurrences(of: "\n", with: " ")
        return """
        ---
        name: \(skill.name)
        description: \(safeDesc)
        ---

        \(skill.instructions)
        """
    }

    // MARK: - YAML Frontmatter Parser & Helpers

    struct ParsedSkillMarkdown {
        let name: String
        let description: String
        let body: String
    }

    func parseSkillMarkdown(_ raw: String, fallbackName: String) -> ParsedSkillMarkdown {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var name = fallbackName
        var description = ""
        var body = normalized

        if normalized.hasPrefix("---\n") {
            let afterOpen = normalized.index(normalized.startIndex, offsetBy: 4)
            if let closeRange = normalized.range(of: "\n---", range: afterOpen..<normalized.endIndex) {
                let yamlBlock = String(normalized[afterOpen..<closeRange.lowerBound])
                let afterClose = normalized[closeRange.upperBound...]
                body = afterClose.trimmingCharacters(in: .whitespacesAndNewlines)

                let meta = parseSimpleYAML(yamlBlock)
                if let n = meta["name"], !n.isEmpty { name = n }
                if let d = meta["description"], !d.isEmpty { description = d }
            }
        }

        if description.isEmpty {
            let firstNonHeader = body
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("#") }
            description = String((firstNonHeader ?? "已导入的自定义 SKILL.md 技能").prefix(160))
        }

        return ParsedSkillMarkdown(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            body: body
        )
    }

    private func parseSimpleYAML(_ yaml: String) -> [String: String] {
        var result: [String: String] = [:]
        let lines = yaml.components(separatedBy: .newlines)
        var currentKey: String?
        var multilineBuffer: [String] = []

        func flushCurrent() {
            if let key = currentKey, !multilineBuffer.isEmpty {
                result[key] = multilineBuffer.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            currentKey = nil
            multilineBuffer = []
        }

        for line in lines {
            if let key = currentKey, (line.hasPrefix("  ") || line.hasPrefix("\t")) {
                multilineBuffer.append(line.trimmingCharacters(in: .whitespaces))
                continue
            }
            if currentKey != nil {
                flushCurrent()
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            var val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)

            if val == "|" || val == ">" || val == "|-" || val == ">-" || val.isEmpty {
                currentKey = key
                multilineBuffer = []
            } else {
                if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                    if val.count >= 2 {
                        val = String(val.dropFirst().dropLast())
                    }
                }
                result[key] = val
            }
        }
        flushCurrent()
        return result
    }

    private func writeSkillMarkdownToDisk(_ skill: AgentSkill) {
        let dir = skillsRoot.appendingPathComponent(skill.effectiveSlug, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let mdURL = dir.appendingPathComponent("SKILL.md")
        let content = exportSkillMarkdown(skill)
        try? content.write(to: mdURL, atomically: true, encoding: .utf8)
    }

    private func findSkillMarkdown(in directory: URL) -> URL? {
        let exact = directory.appendingPathComponent("SKILL.md")
        if fm.fileExists(atPath: exact.path) { return exact }
        let lower = directory.appendingPathComponent("skill.md")
        if fm.fileExists(atPath: lower.path) { return lower }
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        return items.first { $0.pathExtension.lowercased() == "md" }
    }

    private func listReferenceFiles(in directory: URL, excluding primaryFile: String) -> [String] {
        let root = directory.standardizedFileURL
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var files: [String] = []
        for case let fileURL as URL in enumerator {
            let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { continue }
            let std = fileURL.standardizedFileURL
            let rel = std.path.hasPrefix(root.path + "/")
                ? String(std.path.dropFirst(root.path.count + 1))
                : std.lastPathComponent
            if rel.caseInsensitiveCompare(primaryFile) == .orderedSame { continue }
            files.append(rel)
        }
        return files.sorted()
    }

    private func sanitizeSlug(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let noTraversal = trimmed.replacingOccurrences(of: "..", with: "-")
        let replaced = noTraversal.replacingOccurrences(of: "[/\\\\:*?\"<>|\\s]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return replaced.isEmpty ? "skill-\(UUID().uuidString.prefix(6).lowercased())" : replaced
    }

    private func normalizeGitHubRawURL(_ raw: String) -> String {
        var cleaned = raw
        if let qIdx = cleaned.firstIndex(of: "?"), cleaned.contains("github.com/") {
            cleaned = String(cleaned[..<qIdx])
        }
        if cleaned.contains("github.com/") && cleaned.contains("/blob/") {
            return cleaned
                .replacingOccurrences(of: "https://github.com/", with: "https://raw.githubusercontent.com/")
                .replacingOccurrences(of: "/blob/", with: "/")
        }
        return cleaned
    }
}
