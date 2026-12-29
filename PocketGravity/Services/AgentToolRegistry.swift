import Foundation
import UIKit

struct ToolExecutionResult {
    let output: String
    let isError: Bool
    let updatedPlan: [PlanStep]?
    let didModifyWorkspace: Bool
    let diffSummary: String?
    let diffPreview: String?

    init(
        output: String,
        isError: Bool,
        updatedPlan: [PlanStep]? = nil,
        didModifyWorkspace: Bool = false,
        diffSummary: String? = nil,
        diffPreview: String? = nil
    ) {
        self.output = output
        self.isError = isError
        self.updatedPlan = updatedPlan
        self.didModifyWorkspace = didModifyWorkspace
        self.diffSummary = diffSummary
        self.diffPreview = diffPreview
    }
}

final class AgentToolRegistry {
    static let shared = AgentToolRegistry()

    let mutatingTools: Set<String> = [
        "write_file",
        "edit_file",
        "delete_file",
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

        // Plan tool (always available in Agent mode)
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

        // Structured interactive question card (Kettu / Antigravity style)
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

        // Skill reader tool (Antigravity SKILL.md protocol)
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

        // Web tools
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

        // Workspace file tools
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
                description: "在当前工作区创建或覆写文件（支持代码、Markdown 调研报告、单文件可预览 HTML Artifact 等）。",
                properties: [
                    "path": ["type": "string", "description": "相对路径，例如 report.md 或 demo.html"],
                    "content": ["type": "string", "description": "要写入的完整文本内容"]
                ],
                required: ["path", "content"]
            ))
            tools.append(makeTool(
                name: "edit_file",
                description: "对工作区已有文件进行精准搜索替换，避免整文件重写。",
                properties: [
                    "path": ["type": "string", "description": "相对路径"],
                    "target": ["type": "string", "description": "原文件中需精确匹配的旧文本片段"],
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
                description: "删除当前工作区中的指定文件。",
                properties: [
                    "path": ["type": "string", "description": "相对路径"]
                ],
                required: ["path"]
            ))
        }

        // JavaScript sandbox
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

        // Persistent memory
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
                    "content": ["type": "string", "description": "要保存的精炼 Markdown 文本"],
                    "append": ["type": "boolean", "description": "true 为追加到末尾（推荐），false 为覆写全部记忆"]
                ],
                required: ["content"]
            ))
        }

        // iOS native utilities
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

    // MARK: - Tool Dispatcher

    func execute(
        toolName: String,
        argumentsJSON: String,
        workspace: String,
        settings: AppSettings,
        skills: [AgentSkill]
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
                isError: true,
                updatedPlan: nil,
                didModifyWorkspace: false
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
                updatedPlan: parsed,
                didModifyWorkspace: false
            )

        case "read_skill":
            let name = (args["name"] as? String) ?? ""
            let refFile = args["reference_file"] as? String
            do {
                let text = try SkillManager.shared.readSkillForAgent(nameOrSlug: name, referenceFile: refFile, skills: skills)
                return ToolExecutionResult(output: text, isError: false, updatedPlan: nil, didModifyWorkspace: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "web_search":
            let query = (args["query"] as? String) ?? ""
            let count = (args["max_results"] as? Int) ?? 6
            let result = await WebToolsService.shared.webSearch(query: query, maxResults: count, settings: settings)
            return ToolExecutionResult(output: result, isError: result.hasPrefix("联网搜索失败"), updatedPlan: nil, didModifyWorkspace: false)

        case "fetch_url":
            let url = (args["url"] as? String) ?? ""
            let maxChars = (args["max_chars"] as? Int) ?? 10000
            let result = await WebToolsService.shared.fetchURL(url, maxChars: maxChars)
            return ToolExecutionResult(output: result, isError: result.hasPrefix("抓取网页失败") || result.hasPrefix("无效的 URL"), updatedPlan: nil, didModifyWorkspace: false)

        case "list_files":
            let sub = (args["subdirectory"] as? String) ?? ""
            do {
                let entries = try WorkspaceManager.shared.listFiles(workspace: workspace, subdirectory: sub)
                if entries.isEmpty {
                    return ToolExecutionResult(output: "工作区「\(workspace)」当前为空。", isError: false, updatedPlan: nil, didModifyWorkspace: false)
                }
                let lines = entries.map { entry in
                    entry.isDirectory ? "[DIR]  \(entry.relativePath)/" : "[FILE] \(entry.relativePath) (\(entry.formattedSize))"
                }
                return ToolExecutionResult(output: lines.joined(separator: "\n"), isError: false, updatedPlan: nil, didModifyWorkspace: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "read_file":
            let path = (args["path"] as? String) ?? ""
            let start = args["start_line"] as? Int
            let end = args["end_line"] as? Int
            do {
                let text = try WorkspaceManager.shared.readFile(workspace: workspace, relativePath: path, startLine: start, endLine: end)
                return ToolExecutionResult(output: text, isError: false, updatedPlan: nil, didModifyWorkspace: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "write_file":
            let path = (args["path"] as? String) ?? ""
            let content = (args["content"] as? String) ?? ""
            let diff = makeDiffPreview(toolName: "write_file", argumentsJSON: argumentsJSON, workspace: workspace)
            do {
                let msg = try WorkspaceManager.shared.writeFile(workspace: workspace, relativePath: path, content: content)
                return ToolExecutionResult(
                    output: msg,
                    isError: false,
                    updatedPlan: nil,
                    didModifyWorkspace: true,
                    diffSummary: diff?.summary,
                    diffPreview: diff?.preview
                )
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "edit_file":
            let path = (args["path"] as? String) ?? ""
            let target = (args["target"] as? String) ?? ""
            let replacement = (args["replacement"] as? String) ?? ""
            let diff = makeDiffPreview(toolName: "edit_file", argumentsJSON: argumentsJSON, workspace: workspace)
            do {
                let msg = try WorkspaceManager.shared.editFile(workspace: workspace, relativePath: path, target: target, replacement: replacement)
                return ToolExecutionResult(
                    output: msg,
                    isError: false,
                    updatedPlan: nil,
                    didModifyWorkspace: true,
                    diffSummary: diff?.summary,
                    diffPreview: diff?.preview
                )
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "search_files":
            let query = (args["query"] as? String) ?? ""
            do {
                let res = try WorkspaceManager.shared.searchFiles(workspace: workspace, query: query)
                return ToolExecutionResult(output: res, isError: false, updatedPlan: nil, didModifyWorkspace: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "delete_file":
            let path = (args["path"] as? String) ?? ""
            do {
                let msg = try WorkspaceManager.shared.deleteFile(workspace: workspace, relativePath: path)
                return ToolExecutionResult(output: msg, isError: false, updatedPlan: nil, didModifyWorkspace: true)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "run_javascript":
            let code = (args["code"] as? String) ?? ""
            let res = await JavaScriptSandbox.shared.evaluate(code: code, workspace: workspace)
            return ToolExecutionResult(output: res, isError: res.contains("执行报错:"), updatedPlan: nil, didModifyWorkspace: false)

        case "memory_read":
            let mem = WorkspaceManager.shared.readMemory()
            return ToolExecutionResult(output: mem.isEmpty ? "当前长期记忆为空。" : mem, isError: false, updatedPlan: nil, didModifyWorkspace: false)

        case "memory_write":
            let content = (args["content"] as? String) ?? ""
            let append = (args["append"] as? Bool) ?? true
            do {
                let msg = try WorkspaceManager.shared.writeMemory(content, append: append)
                return ToolExecutionResult(output: msg, isError: false, updatedPlan: nil, didModifyWorkspace: false)
            } catch {
                return ToolExecutionResult(output: error.localizedDescription, isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }

        case "get_clipboard":
            let text = await MainActor.run { UIPasteboard.general.string ?? "" }
            return ToolExecutionResult(
                output: text.isEmpty ? "剪贴板当前为空或不包含纯文本。" : text,
                isError: false,
                updatedPlan: nil,
                didModifyWorkspace: false
            )

        case "set_clipboard":
            let text = (args["text"] as? String) ?? ""
            await MainActor.run { UIPasteboard.general.string = text }
            return ToolExecutionResult(output: "已将文本（\(text.count) 字符）写入 iPhone 剪贴板。", isError: false, updatedPlan: nil, didModifyWorkspace: false)

        case "run_shortcut":
            let name = (args["name"] as? String) ?? ""
            let input = (args["input"] as? String) ?? ""
            guard !name.isEmpty else {
                return ToolExecutionResult(output: "快捷指令名称不能为空。", isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }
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
                return ToolExecutionResult(output: "无法构造快捷指令链接。", isError: true, updatedPlan: nil, didModifyWorkspace: false)
            }
            let opened: Bool = await MainActor.run {
                if UIApplication.shared.canOpenURL(url) {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    return true
                }
                return false
            }
            if opened {
                return ToolExecutionResult(output: "已请求 iOS 快捷指令运行「\(name)」。", isError: false, updatedPlan: nil, didModifyWorkspace: false)
            } else {
                return ToolExecutionResult(output: "无法拉起快捷指令（请确认 iPhone 已安装「快捷指令」App）。", isError: true, updatedPlan: nil, didModifyWorkspace: false)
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
            return ToolExecutionResult(output: ctx, isError: false, updatedPlan: nil, didModifyWorkspace: false)

        default:
            return ToolExecutionResult(output: "未知工具：\(toolName)", isError: true, updatedPlan: nil, didModifyWorkspace: false)
        }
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

    /// Builds a compact unified red/green line diff preview for `edit_file` and `write_file`
    /// used both in Pre-Execution Approval Cards and Inline Tool History Cards.
    func makeDiffPreview(toolName: String, argumentsJSON: String, workspace: String) -> (summary: String, preview: String)? {
        let args = parseJSONObject(argumentsJSON)
        switch toolName {
        case "edit_file":
            let path = (args["path"] as? String) ?? "file"
            let target = (args["target"] as? String) ?? ""
            let replacement = (args["replacement"] as? String) ?? ""
            let oldLines = target.isEmpty ? [] : target.components(separatedBy: .newlines)
            let newLines = replacement.isEmpty ? [] : replacement.components(separatedBy: .newlines)

            var previewLines: [String] = ["@@ \(path) @@"]
            for line in oldLines.prefix(18) {
                previewLines.append("- \(line)")
            }
            if oldLines.count > 18 {
                previewLines.append("- ...(省略 \(oldLines.count - 18) 行)")
            }
            for line in newLines.prefix(18) {
                previewLines.append("+ \(line)")
            }
            if newLines.count > 18 {
                previewLines.append("+ ...(省略 \(newLines.count - 18) 行)")
            }
            return (summary: "+\(newLines.count) -\(oldLines.count)", preview: previewLines.joined(separator: "\n"))

        case "write_file":
            let path = (args["path"] as? String) ?? "file"
            let content = (args["content"] as? String) ?? ""
            let newLines = content.isEmpty ? [] : content.components(separatedBy: .newlines)
            let existing = (try? WorkspaceManager.shared.readFile(workspace: workspace, relativePath: path))
            let oldCount = existing.map { $0.isEmpty ? 0 : $0.components(separatedBy: .newlines).count } ?? 0

            var previewLines: [String] = [oldCount > 0 ? "@@ 覆写 \(path) (原 \(oldCount) 行) @@" : "@@ 新建 \(path) @@"]
            for line in newLines.prefix(22) {
                previewLines.append("+ \(line)")
            }
            if newLines.count > 22 {
                previewLines.append("+ ...(共 \(newLines.count) 行)")
            }
            let summary = oldCount > 0 ? "+\(newLines.count) -\(oldCount)" : "+\(newLines.count)"
            return (summary: summary, preview: previewLines.joined(separator: "\n"))

        default:
            return nil
        }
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
