import Foundation
import UIKit

struct DiffAnalysis {
    let summary: String
    let preview: String
    let fullPreview: String
    let matchCount: Int?
    let baseFingerprint: String
    let targetPath: String?
}

struct ToolExecutionResult {
    let output: String
    let isError: Bool
    let updatedPlan: [PlanStep]?
    let didModifyWorkspace: Bool
    let diffSummary: String?
    let diffPreview: String?
    let fullDiffPreview: String?
    let fileChangeRecord: FileChangeRecord?

    init(
        output: String,
        isError: Bool,
        updatedPlan: [PlanStep]? = nil,
        didModifyWorkspace: Bool = false,
        diffSummary: String? = nil,
        diffPreview: String? = nil,
        fullDiffPreview: String? = nil,
        fileChangeRecord: FileChangeRecord? = nil
    ) {
        self.output = output
        self.isError = isError
        self.updatedPlan = updatedPlan
        self.didModifyWorkspace = didModifyWorkspace
        self.diffSummary = diffSummary
        self.diffPreview = diffPreview
        self.fullDiffPreview = fullDiffPreview
        self.fileChangeRecord = fileChangeRecord
    }
}

final class AgentToolRegistry {
    static let shared = AgentToolRegistry()

    /// Mutating & persistent-state tools protected by Ask mode.
    let mutatingTools: Set<String> = [
        "write_file",
        "edit_file",
        "delete_file",
        "memory_write",
        "set_clipboard",
        "run_shortcut"
    ]

    /// Side-effect-free tools that can safely fan out concurrently via TaskGroup.
    let parallelSafeTools: Set<String> = [
        "web_search",
        "fetch_url",
        "read_skill",
        "list_files",
        "read_file",
        "search_files",
        "run_javascript",
        "memory_read",
        "get_device_context"
    ]

    func isParallelSafe(toolName: String) -> Bool {
        parallelSafeTools.contains(toolName)
    }

    func requiresApproval(toolName: String, policy: ApprovalPolicy) -> Bool {
        policy == .askBeforeMutate && mutatingTools.contains(toolName)
    }

    func focusLabel(for toolName: String) -> String {
        switch toolName {
        case "web_search": return "正在联网搜索资料..."
        case "fetch_url": return "正在抓取并阅读网页正文..."
        case "read_skill": return "正在加载 SKILL.md 技能指令..."
        case "list_files": return "正在浏览工作区文件..."
        case "read_file": return "正在读取工作区文件..."
        case "write_file": return "正在写入工作区文件..."
        case "edit_file": return "正在精准编辑工作区文件..."
        case "search_files": return "正在全文检索工作区..."
        case "delete_file": return "正在删除工作区文件..."
        case "run_javascript": return "正在本地 JS 沙盒运算..."
        case "update_plan": return "正在规划任务执行步骤..."
        case "ask_user": return "正在等待你回答问题..."
        case "memory_read": return "正在读取长期记忆..."
        case "memory_write": return "正在更新长期记忆..."
        case "get_clipboard": return "正在读取剪贴板..."
        case "set_clipboard": return "正在写入剪贴板..."
        case "run_shortcut": return "正在拉起 iOS 快捷指令..."
        case "get_device_context": return "正在获取设备上下文..."
        default: return "正在执行工具 \(toolName)..."
        }
    }

    // MARK: - OpenAI Tools JSON Schema

    func openAIToolsSchema(settings: AppSettings, hasEnabledSkills: Bool) -> [[String: Any]] {
        var tools: [[String: Any]] = []

        tools.append(makeTool(
            name: "update_plan",
            description: "发布或更新当前复杂任务的进度清单（Antigravity Live Checklist）。复杂多步任务开始时先列计划，每完成一步同步更新状态。",
            properties: [
                "steps": [
                    "type": "array",
                    "description": "完整有序的步骤列表",
                    "items": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "简短步骤标题（3-12字）"],
                            "status": [
                                "type": "string",
                                "enum": ["pending", "in_progress", "done", "failed"],
                                "description": "步骤状态"
                            ]
                        ],
                        "required": ["title", "status"]
                    ]
                ]
            ],
            required: ["steps"]
        ))

        tools.append(makeTool(
            name: "ask_user",
            description: "当任务存在关键歧义或需要用户做方向决策时，向用户弹出带快捷选项的结构化提问卡片。仅用于重要决策，常规任务请直接推进不要过度打扰。",
            properties: [
                "question": ["type": "string", "description": "简明清晰的问题"],
                "options": [
                    "type": "array",
                    "description": "可选：2-4 个简短推荐选项（用户也可以自由输入其他答复）",
                    "items": ["type": "string"]
                ]
            ],
            required: ["question"]
        ))

        if hasEnabledSkills {
            tools.append(makeTool(
                name: "read_skill",
                description: "读取已安装 SKILL.md 技能的完整执行规范或其附带的参考文件。当用户需求匹配 <available_skills> 中的某个技能时，务必先调用本工具加载完整技能内容。",
                properties: [
                    "name": ["type": "string", "description": "技能的 slug 或名称"],
                    "reference_file": ["type": "string", "description": "可选：读取该技能目录下的参考文件相对路径（如 references/guide.md）"]
                ],
                required: ["name"]
            ))
        }

        if settings.webToolsEnabled {
            tools.append(makeTool(
                name: "web_search",
                description: "使用搜索引擎联网检索最新资讯、技术文档、事实与链接。",
                properties: [
                    "query": ["type": "string", "description": "搜索关键词"],
                    "max_results": ["type": "integer", "description": "返回结果数量（1-10，默认 6）"]
                ],
                required: ["query"]
            ))
            tools.append(makeTool(
                name: "fetch_url",
                description: "抓取指定网页 URL 并提取干净可读的正文内容，用于深度阅读文档、文章或新闻。",
                properties: [
                    "url": ["type": "string", "description": "完整的 http/https 网址"],
                    "max_chars": ["type": "integer", "description": "最多返回的字符数（默认 10000，上限 24000）"]
                ],
                required: ["url"]
            ))
        }

        if settings.workspaceToolsEnabled {
            tools.append(makeTool(
                name: "list_files",
                description: "列出当前本地工作区内的所有文件和子目录。",
                properties: [
                    "subdirectory": ["type": "string", "description": "可选：子目录相对路径，留空表示根目录"]
                ],
                required: []
            ))
            tools.append(makeTool(
                name: "read_file",
                description: "读取当前工作区内指定文件的文本内容，支持按行号分段读取。",
                properties: [
                    "path": ["type": "string", "description": "相对于工作区根目录的文件路径"],
                    "start_line": ["type": "integer", "description": "可选：起始行号（从 1 开始）"],
                    "end_line": ["type": "integer", "description": "可选：结束行号（包含）"]
                ],
                required: ["path"]
            ))
            tools.append(makeTool(
                name: "write_file",
                description: "在当前工作区创建或覆写单个文件（支持代码、Markdown 调研报告、单文件可预览 HTML Artifact 等）。",
                properties: [
                    "path": ["type": "string", "description": "具体文件相对路径，例如 report.md 或 demo.html"],
                    "content": ["type": "string", "description": "要写入的完整文本内容（必填）"]
                ],
                required: ["path", "content"]
            ))
            tools.append(makeTool(
                name: "edit_file",
                description: "对工作区已有文件进行精准搜索替换，避免整文件重写。",
                properties: [
                    "path": ["type": "string", "description": "具体文件相对路径"],
                    "target": ["type": "string", "description": "原文件中需精确匹配的旧文本片段（非空）"],
                    "replacement": ["type": "string", "description": "替换后的新文本片段"]
                ],
                required: ["path", "target", "replacement"]
            ))
            tools.append(makeTool(
                name: "search_files",
                description: "在当前工作区的所有文本文件中检索关键词，返回匹配文件名与行号。",
                properties: [
                    "query": ["type": "string", "description": "要检索的关键词"]
                ],
                required: ["query"]
            ))
            tools.append(makeTool(
                name: "delete_file",
                description: "安全删除当前工作区中的单个指定文件（禁止删除目录或根目录）。",
                properties: [
                    "path": ["type": "string", "description": "具体文件相对路径（必填，不能为目录）"]
                ],
                required: ["path"]
            ))
        }

        if settings.jsSandboxEnabled {
            tools.append(makeTool(
                name: "run_javascript",
                description: "在 iPhone 本地 JavaScriptCore 沙盒中执行 JavaScript 代码（8 秒超时保护），用于精确数学计算、JSON/CSV 数据清洗或算法验证。内置只读 workspace.list() 和 workspace.read(path) 可直接读取工作区文件，可用 console.log 输出或 return 返回值。",
                properties: [
                    "code": ["type": "string", "description": "要执行的 JavaScript 代码体（函数内部语法，可直接 return 结果）"]
                ],
                required: ["code"]
            ))
        }

        if settings.memoryEnabled {
            tools.append(makeTool(
                name: "memory_read",
                description: "读取跨会话长期记忆文档 memory.md。",
                properties: [:],
                required: []
            ))
            tools.append(makeTool(
                name: "memory_write",
                description: "记录用户的长期偏好、常用上下文或重要备忘到跨会话记忆中。",
                properties: [
                    "content": ["type": "string", "description": "要保存的精炼 Markdown 文本（必填）"],
                    "append": ["type": "boolean", "description": "true 为追加到末尾（推荐），false 为覆写全部记忆"]
                ],
                required: ["content"]
            ))
        }

        if settings.clipboardToolEnabled {
            tools.append(makeTool(
                name: "get_clipboard",
                description: "读取用户 iPhone 剪贴板当前的文本内容（仅在用户明确要求时调用）。",
                properties: [:],
                required: []
            ))
            tools.append(makeTool(
                name: "set_clipboard",
                description: "将指定文本复制到用户 iPhone 剪贴板。",
                properties: [
                    "text": ["type": "string", "description": "要复制的文本"]
                ],
                required: ["text"]
            ))
        }

        if settings.shortcutsToolEnabled {
            tools.append(makeTool(
                name: "run_shortcut",
                description: "通过 shortcuts:// URL Scheme 触发用户 iPhone 上的 Apple「快捷指令」实现系统级自动化。",
                properties: [
                    "name": ["type": "string", "description": "快捷指令的准确名称"],
                    "input": ["type": "string", "description": "可选：传递给快捷指令的文本输入参数"]
                ],
                required: ["name"]
            ))
        }

        tools.append(makeTool(
            name: "get_device_context",
            description: "获取当前设备本地时间、时区、电量、iOS 版本与当前工作区名称。",
            properties: [:],
            required: []
        ))

        return tools
    }

    // MARK: - Strict Parameter Validation Helpers

    private enum ParamResult {
        case success(String)
        case failure(ToolExecutionResult)
    }

    private func requireNonEmptyString(_ key: String, in args: [String: Any], tool: String) -> ParamResult {
        guard let raw = args[key] as? String else {
            return .failure(ToolExecutionResult(
                output: "参数校验失败：`\(tool)` 缺少必填字符串参数 `\(key)`。",
                isError: true
            ))
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(ToolExecutionResult(
                output: "参数校验失败：`\(tool)` 的参数 `\(key)` 不能为空。",
                isError: true
            ))
        }
        return .success(raw)
    }

    private func requireStringPresent(_ key: String, in args: [String: Any], tool: String) -> ParamResult {
        guard let raw = args[key] as? String else {
            return .failure(ToolExecutionResult(
                output: "参数校验失败：`\(tool)` 缺少必填字符串参数 `\(key)`（为防止意外清空文件内容，已拒绝执行）。",
                isError: true
            ))
        }
        return .success(raw)
    }

    // MARK: - Tool Dispatcher

    func execute(
        toolName: String,
        argumentsJSON: String,
        workspace: String,
        settings: AppSettings,
        skills: [AgentSkill],
        expectedFingerprint: String? = nil
    ) async -> ToolExecutionResult {
        let trimmedJSON = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let args: [String: Any]
        if trimmedJSON.isEmpty || trimmedJSON == "{}" {
            args = [:]
        } else if let data = trimmedJSON.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            args = parsed
        } else {
            return ToolExecutionResult(
                output: "参数 JSON 格式无效，无法解析。请修复引号、转义或闭合括号后重新调用 `\(toolName)`。原始参数片段：\(String(trimmedJSON.prefix(240)))",
                isError: true
            )
        }

        switch toolName {
        case "update_plan":
            let rawSteps = args["steps"] as? [[String: Any]] ?? []
            var parsed: [PlanStep] = []
            for row in rawSteps {
                guard let title = row["title"] as? String, !title.isEmpty else { continue }
                let statusStr = (row["status"] as? String) ?? "pending"
                let status = PlanStepStatus(rawValue: statusStr) ?? .pending
                parsed.append(PlanStep(title: title, status: status))
            }
            return ToolExecutionResult(
                output: "已更新任务计划，共 \(parsed.count) 个步骤。",
                isError: false,
                updatedPlan: parsed
            )

        case "read_skill":
            guard case .success(let name) = requireNonEmptyString("name", in: args, tool: "read_skill") else {
                return ToolExecutionResult(output: "参数校验失败：`read_skill` 缺少技能名称 `name`。", isError: true)
            }
            let refFile = args["reference_file"] as? String
            do {
                let text = try SkillManager.shared.readSkillForAgent(nameOrSlug: name, referenceFile: refFile, skills: skills)
                return ToolExecutionResult(output: text, isError: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "web_search":
            let queryResult = requireNonEmptyString("query", in: args, tool: "web_search")
            guard case .success(let query) = queryResult else {
                if case .failure(let err) = queryResult { return err }
                return ToolExecutionResult(output: "缺少搜索关键词", isError: true)
            }
            let count = (args["max_results"] as? Int) ?? 6
            let result = await WebToolsService.shared.webSearch(query: query, maxResults: count, settings: settings)
            return ToolExecutionResult(output: result, isError: result.hasPrefix("联网搜索失败"))

        case "fetch_url":
            let urlResult = requireNonEmptyString("url", in: args, tool: "fetch_url")
            guard case .success(let url) = urlResult else {
                if case .failure(let err) = urlResult { return err }
                return ToolExecutionResult(output: "缺少 URL", isError: true)
            }
            let maxChars = (args["max_chars"] as? Int) ?? 10000
            let result = await WebToolsService.shared.fetchURL(url, maxChars: maxChars)
            return ToolExecutionResult(output: result, isError: result.hasPrefix("抓取网页失败") || result.hasPrefix("无效的 URL"))

        case "list_files":
            let sub = (args["subdirectory"] as? String) ?? ""
            do {
                let entries = try WorkspaceManager.shared.listFiles(workspace: workspace, subdirectory: sub)
                if entries.isEmpty {
                    return ToolExecutionResult(output: "工作区「\(workspace)」当前为空。", isError: false)
                }
                let lines = entries.map { entry in
                    entry.isDirectory ? "[DIR]  \(entry.relativePath)/" : "[FILE] \(entry.relativePath) (\(entry.formattedSize))"
                }
                return ToolExecutionResult(output: lines.joined(separator: "\n"), isError: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "read_file":
            let pathRes = requireNonEmptyString("path", in: args, tool: "read_file")
            guard case .success(let path) = pathRes else {
                if case .failure(let err) = pathRes { return err }
                return ToolExecutionResult(output: "缺少文件路径", isError: true)
            }
            let start = args["start_line"] as? Int
            let end = args["end_line"] as? Int
            do {
                let text = try WorkspaceManager.shared.readFile(workspace: workspace, relativePath: path, startLine: start, endLine: end)
                return ToolExecutionResult(output: text, isError: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "write_file":
            let pathRes = requireNonEmptyString("path", in: args, tool: "write_file")
            guard case .success(let path) = pathRes else {
                if case .failure(let err) = pathRes { return err }
                return ToolExecutionResult(output: "缺少文件路径", isError: true)
            }
            let contentRes = requireStringPresent("content", in: args, tool: "write_file")
            guard case .success(let content) = contentRes else {
                if case .failure(let err) = contentRes { return err }
                return ToolExecutionResult(output: "缺少写入内容", isError: true)
            }
            let diff = makeDiffAnalysis(toolName: "write_file", argumentsJSON: argumentsJSON, workspace: workspace)
            do {
                let written = try WorkspaceManager.shared.writeFile(
                    workspace: workspace,
                    relativePath: path,
                    content: content,
                    expectedFingerprint: expectedFingerprint,
                    recordSnapshot: true,
                    diffSummary: diff?.summary
                )
                return ToolExecutionResult(
                    output: written.message,
                    isError: false,
                    didModifyWorkspace: true,
                    diffSummary: diff?.summary,
                    diffPreview: diff?.preview,
                    fullDiffPreview: diff?.fullPreview,
                    fileChangeRecord: written.snapshot
                )
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "edit_file":
            let pathRes = requireNonEmptyString("path", in: args, tool: "edit_file")
            guard case .success(let path) = pathRes else {
                if case .failure(let err) = pathRes { return err }
                return ToolExecutionResult(output: "缺少文件路径", isError: true)
            }
            let targetRes = requireNonEmptyString("target", in: args, tool: "edit_file")
            guard case .success(let target) = targetRes else {
                if case .failure(let err) = targetRes { return err }
                return ToolExecutionResult(output: "缺少替换目标 target", isError: true)
            }
            let replRes = requireStringPresent("replacement", in: args, tool: "edit_file")
            guard case .success(let replacement) = replRes else {
                if case .failure(let err) = replRes { return err }
                return ToolExecutionResult(output: "缺少替换文本 replacement", isError: true)
            }
            let diff = makeDiffAnalysis(toolName: "edit_file", argumentsJSON: argumentsJSON, workspace: workspace)
            do {
                let edited = try WorkspaceManager.shared.editFile(
                    workspace: workspace,
                    relativePath: path,
                    target: target,
                    replacement: replacement,
                    expectedFingerprint: expectedFingerprint,
                    diffSummary: diff?.summary
                )
                return ToolExecutionResult(
                    output: edited.message,
                    isError: false,
                    didModifyWorkspace: true,
                    diffSummary: diff?.summary,
                    diffPreview: diff?.preview,
                    fullDiffPreview: diff?.fullPreview,
                    fileChangeRecord: edited.snapshot
                )
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "search_files":
            let queryRes = requireNonEmptyString("query", in: args, tool: "search_files")
            guard case .success(let query) = queryRes else {
                if case .failure(let err) = queryRes { return err }
                return ToolExecutionResult(output: "缺少搜索关键词", isError: true)
            }
            do {
                let res = try WorkspaceManager.shared.searchFiles(workspace: workspace, query: query)
                return ToolExecutionResult(output: res, isError: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "delete_file":
            let pathRes = requireNonEmptyString("path", in: args, tool: "delete_file")
            guard case .success(let path) = pathRes else {
                if case .failure(let err) = pathRes { return err }
                return ToolExecutionResult(output: "缺少要删除的文件路径", isError: true)
            }
            let diff = makeDiffAnalysis(toolName: "delete_file", argumentsJSON: argumentsJSON, workspace: workspace)
            do {
                let deleted = try WorkspaceManager.shared.deleteFile(
                    workspace: workspace,
                    relativePath: path,
                    allowDirectory: false,
                    expectedFingerprint: expectedFingerprint,
                    diffSummary: diff?.summary
                )
                return ToolExecutionResult(
                    output: deleted.message,
                    isError: false,
                    didModifyWorkspace: true,
                    diffSummary: diff?.summary,
                    diffPreview: diff?.preview,
                    fullDiffPreview: diff?.fullPreview,
                    fileChangeRecord: deleted.snapshot
                )
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "run_javascript":
            let codeRes = requireNonEmptyString("code", in: args, tool: "run_javascript")
            guard case .success(let code) = codeRes else {
                if case .failure(let err) = codeRes { return err }
                return ToolExecutionResult(output: "缺少 JS 代码", isError: true)
            }
            let res = await JavaScriptSandbox.shared.evaluate(code: code, workspace: workspace)
            return ToolExecutionResult(output: res, isError: res.contains("执行报错:"))

        case "memory_read":
            let mem = WorkspaceManager.shared.readMemory()
            return ToolExecutionResult(output: mem.isEmpty ? "当前长期记忆为空。" : mem, isError: false)

        case "memory_write":
            let contentRes = requireNonEmptyString("content", in: args, tool: "memory_write")
            guard case .success(let content) = contentRes else {
                if case .failure(let err) = contentRes { return err }
                return ToolExecutionResult(output: "缺少记忆内容", isError: true)
            }
            let append = (args["append"] as? Bool) ?? true
            do {
                let msg = try WorkspaceManager.shared.writeMemory(content, append: append)
                return ToolExecutionResult(output: msg, isError: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true)
            }

        case "get_clipboard":
            let text = await MainActor.run { UIPasteboard.general.string ?? "" }
            return ToolExecutionResult(output: text.isEmpty ? "剪贴板当前为空或不包含纯文本。" : text, isError: false)

        case "set_clipboard":
            let textRes = requireStringPresent("text", in: args, tool: "set_clipboard")
            guard case .success(let text) = textRes else {
                if case .failure(let err) = textRes { return err }
                return ToolExecutionResult(output: "缺少剪贴板文本", isError: true)
            }
            await MainActor.run { UIPasteboard.general.string = text }
            return ToolExecutionResult(output: "已将文本（\(text.count) 字符）写入 iPhone 剪贴板。", isError: false)

        case "run_shortcut":
            let nameRes = requireNonEmptyString("name", in: args, tool: "run_shortcut")
            guard case .success(let name) = nameRes else {
                if case .failure(let err) = nameRes { return err }
                return ToolExecutionResult(output: "缺少快捷指令名称", isError: true)
            }
            let input = (args["input"] as? String) ?? ""
            var comps = URLComponents()
            comps.scheme = "shortcuts"
            comps.host = "run-shortcut"
            var items = [URLQueryItem(name: "name", value: name)]
            if !input.isEmpty {
                items.append(URLQueryItem(name: "input", value: "text"))
                items.append(URLQueryItem(name: "text", value: input))
            }
            comps.queryItems = items
            guard let url = comps.url else {
                return ToolExecutionResult(output: "无法构造快捷指令链接。", isError: true)
            }
            let opened: Bool = await MainActor.run {
                if UIApplication.shared.canOpenURL(url) {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    return true
                }
                return false
            }
            if opened {
                return ToolExecutionResult(output: "已请求 iOS 快捷指令运行「\(name)」。", isError: false)
            } else {
                return ToolExecutionResult(output: "无法拉起快捷指令（请确认 iPhone 已安装「快捷指令」App）。", isError: true)
            }

        case "get_device_context":
            let ctx = await MainActor.run { () -> String in
                let device = UIDevice.current
                device.isBatteryMonitoringEnabled = true
                let batteryPct = device.batteryLevel >= 0 ? "\(Int(device.batteryLevel * 100))%" : "未知"
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyy-MM-dd HH:mm:ss (EEEE, zzz)"
                fmt.locale = Locale(identifier: "zh_CN")
                return """
                当前时间: \(fmt.string(from: Date()))
                时区: \(TimeZone.current.identifier)
                设备: \(device.model) (\(device.systemName) \(device.systemVersion))
                电量: \(batteryPct)
                当前工作区: \(workspace)
                """
            }
            return ToolExecutionResult(output: ctx, isError: false)

        default:
            return ToolExecutionResult(output: "未知工具：\(toolName)", isError: true)
        }
    }

    // MARK: - Real Disk-Based Unified Diff Engine

    func makeDiffAnalysis(toolName: String, argumentsJSON: String, workspace: String) -> DiffAnalysis? {
        let args = parseJSONObject(argumentsJSON)

        switch toolName {
        case "edit_file":
            guard let path = args["path"] as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let target = (args["target"] as? String) ?? ""
            let replacement = (args["replacement"] as? String) ?? ""
            let fingerprint = WorkspaceManager.shared.contentFingerprint(workspace: workspace, relativePath: path)
            let existing = (try? WorkspaceManager.shared.readRawFileIfExists(workspace: workspace, relativePath: path)) ?? nil

            guard let diskText = existing else {
                let msg = "@@ \(path) (文件不存在) @@"
                return DiffAnalysis(summary: "未找到文件", preview: msg, fullPreview: msg, matchCount: 0, baseFingerprint: fingerprint, targetPath: path)
            }
            let pieces = target.isEmpty ? [diskText] : diskText.components(separatedBy: target)
            let matchCount = max(0, pieces.count - 1)
            guard matchCount > 0 else {
                let msg = "@@ \(path) (警告：磁盘原文中未找到匹配片段) @@"
                return DiffAnalysis(summary: "0 处匹配", preview: msg, fullPreview: msg, matchCount: 0, baseFingerprint: fingerprint, targetPath: path)
            }

            let updatedText = pieces.joined(separator: replacement)
            return buildLineDiffAnalysis(
                path: path,
                oldText: diskText,
                newText: updatedText,
                headerSuffix: "共替换 \(matchCount) 处",
                matchCount: matchCount,
                baseFingerprint: fingerprint
            )

        case "write_file":
            guard let path = args["path"] as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let content = args["content"] as? String else {
                return nil
            }
            let fingerprint = WorkspaceManager.shared.contentFingerprint(workspace: workspace, relativePath: path)
            let existing = (try? WorkspaceManager.shared.readRawFileIfExists(workspace: workspace, relativePath: path)) ?? nil

            if let diskText = existing {
                return buildLineDiffAnalysis(
                    path: path,
                    oldText: diskText,
                    newText: content,
                    headerSuffix: "覆写",
                    matchCount: nil,
                    baseFingerprint: fingerprint
                )
            } else {
                let newLines = content.isEmpty ? [] : content.components(separatedBy: .newlines)
                let header = "@@ 新建 \(path) (+1,\(newLines.count)) @@"
                let allLines = [header] + newLines.prefix(350).map { "+ \($0)" }
                let compactLines = [header] + newLines.prefix(24).map { "+ \($0)" }
                    + (newLines.count > 24 ? ["@@ ... 还有 \(newLines.count - 24) 行（点击展开完整差异） @@"] : [])
                return DiffAnalysis(
                    summary: "+\(newLines.count)",
                    preview: compactLines.joined(separator: "\n"),
                    fullPreview: allLines.joined(separator: "\n"),
                    matchCount: nil,
                    baseFingerprint: fingerprint,
                    targetPath: path
                )
            }

        case "delete_file":
            guard let path = args["path"] as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let fingerprint = WorkspaceManager.shared.contentFingerprint(workspace: workspace, relativePath: path)
            let existing = (try? WorkspaceManager.shared.readRawFileIfExists(workspace: workspace, relativePath: path)) ?? nil
            let oldLines = (existing ?? "").isEmpty ? [] : (existing ?? "").components(separatedBy: .newlines)
            let header = "@@ 删除文件 \(path) (-\(oldLines.count) 行) @@"
            let compact = [header] + oldLines.prefix(18).map { "- \($0)" }
                + (oldLines.count > 18 ? ["@@ ... 省略其余 \(oldLines.count - 18) 行 @@"] : [])
            let full = [header] + oldLines.prefix(300).map { "- \($0)" }
            return DiffAnalysis(
                summary: "-\(oldLines.count)",
                preview: compact.joined(separator: "\n"),
                fullPreview: full.joined(separator: "\n"),
                matchCount: nil,
                baseFingerprint: fingerprint,
                targetPath: path
            )

        default:
            return nil
        }
    }

    /// Computes true unified diff hunks with 1-based line numbers & 2 lines of context from real disk lines.
    private func buildLineDiffAnalysis(
        path: String,
        oldText: String,
        newText: String,
        headerSuffix: String,
        matchCount: Int?,
        baseFingerprint: String
    ) -> DiffAnalysis {
        let oldLines = oldText.isEmpty ? [] : oldText.components(separatedBy: .newlines)
        let newLines = newText.isEmpty ? [] : newText.components(separatedBy: .newlines)

        enum Op {
            case equal(oldIdx: Int, newIdx: Int, text: String)
            case delete(oldIdx: Int, text: String)
            case insert(newIdx: Int, text: String)
        }

        var ops: [Op] = []
        var addedCount = 0
        var removedCount = 0

        if oldLines.count + newLines.count <= 1400 {
            let diff = newLines.difference(from: oldLines)
            var removedOffsets = Set<Int>()
            var insertedByOffset: [Int: String] = [:]
            for change in diff {
                switch change {
                case .remove(let offset, _, _):
                    removedOffsets.insert(offset)
                    removedCount += 1
                case .insert(let offset, let element, _):
                    insertedByOffset[offset] = element
                    addedCount += 1
                }
            }

            var oi = 0
            var ni = 0
            while oi < oldLines.count || ni < newLines.count {
                if oi < oldLines.count && removedOffsets.contains(oi) {
                    ops.append(.delete(oldIdx: oi, text: oldLines[oi]))
                    oi += 1
                } else if ni < newLines.count, let ins = insertedByOffset[ni] {
                    ops.append(.insert(newIdx: ni, text: ins))
                    ni += 1
                } else if oi < oldLines.count && ni < newLines.count {
                    ops.append(.equal(oldIdx: oi, newIdx: ni, text: oldLines[oi]))
                    oi += 1
                    ni += 1
                } else if oi < oldLines.count {
                    ops.append(.delete(oldIdx: oi, text: oldLines[oi]))
                    oi += 1
                } else if ni < newLines.count {
                    ops.append(.insert(newIdx: ni, text: newLines[ni]))
                    ni += 1
                }
            }
        } else {
            // Fast O(N) common prefix/suffix boundary diff for huge files (>1400 lines)
            var prefix = 0
            let minLen = min(oldLines.count, newLines.count)
            while prefix < minLen && oldLines[prefix] == newLines[prefix] {
                prefix += 1
            }
            var suffix = 0
            while suffix < (minLen - prefix)
                && oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
                suffix += 1
            }
            for i in 0..<prefix {
                ops.append(.equal(oldIdx: i, newIdx: i, text: oldLines[i]))
            }
            let oldMidEnd = oldLines.count - suffix
            for i in prefix..<oldMidEnd {
                ops.append(.delete(oldIdx: i, text: oldLines[i]))
                removedCount += 1
            }
            let newMidEnd = newLines.count - suffix
            for i in prefix..<newMidEnd {
                ops.append(.insert(newIdx: i, text: newLines[i]))
                addedCount += 1
            }
            for s in 0..<suffix {
                let oi = oldMidEnd + s
                let ni = newMidEnd + s
                ops.append(.equal(oldIdx: oi, newIdx: ni, text: oldLines[oi]))
            }
        }

        // Group changed op indices into context hunks (±2 context lines)
        let contextRadius = 2
        var changedIndices: [Int] = []
        for (i, op) in ops.enumerated() {
            if case .equal = op { continue }
            changedIndices.append(i)
        }

        if changedIndices.isEmpty {
            let msg = "@@ \(path) (无实质文本变化) @@"
            return DiffAnalysis(summary: "+0 -0", preview: msg, fullPreview: msg, matchCount: matchCount, baseFingerprint: baseFingerprint, targetPath: path)
        }

        var ranges: [ClosedRange<Int>] = []
        for idx in changedIndices {
            let lo = max(0, idx - contextRadius)
            let hi = min(ops.count - 1, idx + contextRadius)
            if let last = ranges.last, lo <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, hi)
            } else {
                ranges.append(lo...hi)
            }
        }

        var fullLines: [String] = ["--- \(path) (\(headerSuffix))"]
        for r in ranges {
            var firstOld = 1
            var firstNew = 1
            var oldSpan = 0
            var newSpan = 0
            var foundOld = false
            var foundNew = false
            for i in r {
                switch ops[i] {
                case .equal(let oi, let ni, _):
                    if !foundOld { firstOld = oi + 1; foundOld = true }
                    if !foundNew { firstNew = ni + 1; foundNew = true }
                    oldSpan += 1
                    newSpan += 1
                case .delete(let oi, _):
                    if !foundOld { firstOld = oi + 1; foundOld = true }
                    oldSpan += 1
                case .insert(let ni, _):
                    if !foundNew { firstNew = ni + 1; foundNew = true }
                    newSpan += 1
                }
            }
            fullLines.append("@@ -\(firstOld),\(oldSpan) +\(firstNew),\(newSpan) @@")
            for i in r {
                switch ops[i] {
                case .equal(_, _, let text):
                    fullLines.append("  \(text)")
                case .delete(_, let text):
                    fullLines.append("- \(text)")
                case .insert(_, let text):
                    fullLines.append("+ \(text)")
                }
            }
            if fullLines.count >= 420 {
                fullLines.append("@@ ... 差异超过 420 行，已截断显示 @@")
                break
            }
        }

        let compactLimit = 36
        let compactLines: [String]
        if fullLines.count > compactLimit {
            compactLines = Array(fullLines.prefix(compactLimit)) + ["@@ ... 还有 \(fullLines.count - compactLimit) 行（点击右上角展开完整差异） @@"]
        } else {
            compactLines = fullLines
        }

        let matchBadge = matchCount.map { $0 > 1 ? " · \($0)处" : "" } ?? ""
        return DiffAnalysis(
            summary: "+\(addedCount) -\(removedCount)\(matchBadge)",
            preview: compactLines.joined(separator: "\n"),
            fullPreview: fullLines.joined(separator: "\n"),
            matchCount: matchCount,
            baseFingerprint: baseFingerprint,
            targetPath: path
        )
    }

    // MARK: - Helpers

    private func makeTool(
        name: String,
        description: String,
        properties: [String: Any],
        required: [String]
    ) -> [String: Any] {
        [
            "type": "function",
            "name": name,
            "description": description,
            "parameters": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }

    func parseJSONObject(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    func canonicalArgsSignature(toolName: String, rawJSON: String) -> String {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data),
           let sorted = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
           let str = String(data: sorted, encoding: .utf8) {
            return "\(toolName)|\(str)"
        }
        return "\(toolName)|\(trimmed)"
    }

    func prettyJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let prettyData = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]),
              let text = String(data: prettyData, encoding: .utf8) else {
            return raw
        }
        return text
    }
}
