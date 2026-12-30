import Foundation

enum AgentMode: String, Codable, CaseIterable, Identifiable {
    case agent = "agent"
    case chat = "chat"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .agent: return "Agent 自主"
        case .chat: return "纯对话"
        }
    }

    var iconName: String {
        switch self {
        case .agent: return "sparkles"
        case .chat: return "bubble.left.and.bubble.right"
        }
    }
}

enum ApprovalPolicy: String, Codable, CaseIterable, Identifiable {
    case autoExecute = "auto"
    case askBeforeMutate = "ask_mutate"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoExecute: return "自动执行全部工具"
        case .askBeforeMutate: return "写入/系统操作前确认"
        }
    }

    var shortLabel: String {
        switch self {
        case .autoExecute: return "Auto"
        case .askBeforeMutate: return "Ask"
        }
    }
}

enum PlanStepStatus: String, Codable {
    case pending
    case inProgress = "in_progress"
    case done
    case failed
}

struct PlanStep: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var status: PlanStepStatus
}

enum ToolCallStatus: String, Codable {
    case awaitingApproval = "awaiting_approval"
    case running
    case completed
    case failed
    case rejected
}

struct ToolCallRecord: Identifiable, Codable, Equatable {
    var id: String
    var toolName: String
    var argumentsJSON: String
    var output: String = ""
    var isError: Bool = false
    var status: ToolCallStatus = .running
    var startedAt: Date = Date()
    var finishedAt: Date?
    var diffSummary: String? = nil
    var diffPreview: String? = nil
    var fullDiffPreview: String? = nil
    var fileChangeID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case id, toolName, argumentsJSON, output, isError, status, startedAt, finishedAt
        case diffSummary, diffPreview, fullDiffPreview, fileChangeID
    }

    init(
        id: String,
        toolName: String,
        argumentsJSON: String,
        output: String = "",
        isError: Bool = false,
        status: ToolCallStatus = .running,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        diffSummary: String? = nil,
        diffPreview: String? = nil,
        fullDiffPreview: String? = nil,
        fileChangeID: UUID? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.output = output
        self.isError = isError
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.diffSummary = diffSummary
        self.diffPreview = diffPreview
        self.fullDiffPreview = fullDiffPreview
        self.fileChangeID = fileChangeID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.toolName = try c.decode(String.self, forKey: .toolName)
        self.argumentsJSON = try c.decodeIfPresent(String.self, forKey: .argumentsJSON) ?? "{}"
        self.output = try c.decodeIfPresent(String.self, forKey: .output) ?? ""
        self.isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        self.status = try c.decodeIfPresent(ToolCallStatus.self, forKey: .status) ?? .completed
        self.startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        self.finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        self.diffSummary = try c.decodeIfPresent(String.self, forKey: .diffSummary)
        self.diffPreview = try c.decodeIfPresent(String.self, forKey: .diffPreview)
        self.fullDiffPreview = try c.decodeIfPresent(String.self, forKey: .fullDiffPreview)
        self.fileChangeID = try c.decodeIfPresent(UUID.self, forKey: .fileChangeID)
    }

    var durationText: String? {
        guard let end = finishedAt else { return nil }
        let sec = end.timeIntervalSince(startedAt)
        if sec < 1.0 {
            return String(format: "%.0fms", sec * 1000)
        }
        return String(format: "%.1fs", sec)
    }

    var displayTitle: String {
        switch toolName {
        case "web_search": return "联网搜索"
        case "fetch_url": return "抓取网页正文"
        case "read_skill": return "加载 SKILL.md 技能"
        case "list_files": return "浏览工作区文件"
        case "read_file": return "读取文件"
        case "write_file": return "写入文件"
        case "edit_file": return "精准修改文件"
        case "search_files": return "搜索工作区"
        case "delete_file": return "删除文件"
        case "run_javascript": return "运行 JS 沙盒"
        case "update_plan": return "更新任务清单"
        case "ask_user": return "向你提问确认"
        case "memory_read": return "读取长期记忆"
        case "memory_write": return "更新长期记忆"
        case "get_clipboard": return "读取剪贴板"
        case "set_clipboard": return "写入剪贴板"
        case "run_shortcut": return "调用快捷指令"
        case "get_device_context": return "获取设备上下文"
        default: return toolName
        }
    }

    var iconName: String {
        switch toolName {
        case "web_search": return "magnifyingglass.circle.fill"
        case "fetch_url": return "globe"
        case "read_skill": return "puzzlepiece.extension.fill"
        case "list_files": return "folder.fill"
        case "read_file": return "doc.text"
        case "write_file": return "doc.badge.plus"
        case "edit_file": return "pencil.and.outline"
        case "search_files": return "doc.text.magnifyingglass"
        case "delete_file": return "trash"
        case "run_javascript": return "chevron.left.forwardslash.chevron.right"
        case "update_plan": return "checklist"
        case "ask_user": return "questionmark.bubble.fill"
        case "memory_read", "memory_write": return "brain.head.profile"
        case "get_clipboard", "set_clipboard": return "doc.on.clipboard"
        case "run_shortcut": return "bolt.circle.fill"
        case "get_device_context": return "iphone"
        default: return "wrench.and.screwdriver"
        }
    }
}

enum AttachmentKind: String, Codable {
    case image
    case textFile = "text_file"
}

struct MessageAttachment: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: AttachmentKind
    var fileName: String
    var mimeType: String
    var base64Data: String = ""
    var localRelativePath: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, fileName, mimeType, base64Data, localRelativePath
    }

    init(
        id: UUID = UUID(),
        kind: AttachmentKind,
        fileName: String,
        mimeType: String,
        base64Data: String = "",
        localRelativePath: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.base64Data = base64Data
        self.localRelativePath = localRelativePath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try c.decodeIfPresent(AttachmentKind.self, forKey: .kind) ?? .image
        self.fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? "attachment.jpg"
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "image/jpeg"
        self.base64Data = try c.decodeIfPresent(String.self, forKey: .base64Data) ?? ""
        self.localRelativePath = try c.decodeIfPresent(String.self, forKey: .localRelativePath)
    }
}

enum MessageRole: String, Codable {
    case system
    case user
    case assistant
    case tool
}

struct ChatMessage: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var role: MessageRole
    var content: String
    var reasoning: String = ""
    var toolCalls: [ToolCallRecord] = []
    var toolCallID: String?
    var toolName: String?
    var attachments: [MessageAttachment] = []
    var createdAt: Date = Date()
    var isStreaming: Bool = false
}

struct ConversationSession: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "新对话"
    var workspaceName: String = "Default"
    var mode: AgentMode = .agent
    var messages: [ChatMessage] = []
    var planSteps: [PlanStep] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    var previewText: String {
        if let lastVisible = messages.last(where: { ($0.role == .user || $0.role == .assistant) && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return lastVisible.content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "空会话"
    }
}

struct AgentSkill: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var slug: String = ""
    var name: String
    var summary: String
    var instructions: String
    var isEnabled: Bool = true
    var alwaysInjectFullBody: Bool = false
    var isBuiltIn: Bool = false
    var sourceURL: String? = nil
    var referenceFiles: [String] = []

    var effectiveSlug: String {
        if !slug.isEmpty { return slug }
        let cleaned = name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\u4e00-\\u9fa5_-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? id.uuidString.prefix(8).lowercased() : cleaned
    }

    static func defaultSkills() -> [AgentSkill] {
        [
            AgentSkill(
                slug: "deep-web-research",
                name: "深度联网调研",
                summary: "复杂问题先搜索多源信息再抓取正文核验，输出带引用链接的结构化报告",
                instructions: "当用户询问实时资讯、技术文档、产品对比或事实核查时：先调用 web_search 检索多个角度的关键词，再挑 2-3 个高权威链接调用 fetch_url 阅读正文，交叉验证后给出清晰结论并附上来源链接。复杂调研任务可先调用 update_plan 列出调研步骤，并将长报告通过 write_file 保存到工作区。",
                isEnabled: true,
                alwaysInjectFullBody: false,
                isBuiltIn: true
            ),
            AgentSkill(
                slug: "workspace-architect",
                name: "工作区代码与文档架构",
                summary: "在本地沙盒工作区规划、编写、精准修改代码与 Markdown 文档",
                instructions: "处理代码编写、脚本整理或文档撰写时：先用 list_files 了解工作区现状；创建新文件用 write_file，修改既有文件优先用 edit_file 做局部精准替换；涉及复杂计算、JSON/CSV 解析或算法验证时，主动调用 run_javascript 验证结果后再回复用户。",
                isEnabled: true,
                alwaysInjectFullBody: false,
                isBuiltIn: true
            ),
            AgentSkill(
                slug: "html-artifact-builder",
                name: "交互式 HTML Artifact 生成",
                summary: "将图表、看板、小工具生成为单文件 HTML 保存到工作区供内置浏览器预览",
                instructions: "当用户要求生成可视化图表、信息卡片、交互小工具、网页原型或精美报告时，可直接生成自包含的单文件 HTML（内联 CSS 和 JS，适配手机竖屏暗黑/亮色视口），并用 write_file 保存为 .html 文件到工作区，提醒用户在「工作区」页一键预览。",
                isEnabled: true,
                alwaysInjectFullBody: false,
                isBuiltIn: true
            ),
            AgentSkill(
                slug: "ios-shortcuts-memory",
                name: "iOS 手机效率联动",
                summary: "结合长期记忆、剪贴板与 Apple 快捷指令完成移动端自动化任务",
                instructions: "记住用户在对话中提到的长期偏好（使用 memory_write 记录简洁要点）；仅在用户明确要求读取/写入剪贴板或执行快捷指令时，才调用 get_clipboard / set_clipboard / run_shortcut。",
                isEnabled: false,
                alwaysInjectFullBody: false,
                isBuiltIn: true
            )
        ]
    }
}

enum SearchEngineKind: String, Codable, CaseIterable, Identifiable {
    case bingRSS = "bing_rss"
    case duckDuckGoHTML = "ddg_html"
    case searxng = "searxng"
    case tavily = "tavily"
    case brave = "brave"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bingRSS: return "Bing 免费检索（推荐，直连友好）"
        case .duckDuckGoHTML: return "DuckDuckGo 免费检索"
        case .searxng: return "自建 SearXNG 实例"
        case .tavily: return "Tavily AI Search (需 Key)"
        case .brave: return "Brave Search API (需 Key)"
        }
    }

    var requiresAPIKey: Bool {
        self == .tavily || self == .brave
    }
}

struct AppSettings: Codable, Equatable {
    var activeProfileID: UUID?
    var searchEngine: SearchEngineKind = .bingRSS
    var searxngURL: String = ""
    var maxAgentSteps: Int = 12
    var approvalPolicy: ApprovalPolicy = .autoExecute
    var systemPromptOverride: String = ""
    var webToolsEnabled: Bool = true
    var workspaceToolsEnabled: Bool = true
    var jsSandboxEnabled: Bool = true
    var memoryEnabled: Bool = true
    var clipboardToolEnabled: Bool = true
    var shortcutsToolEnabled: Bool = true
    var hapticsEnabled: Bool = true
    var keepAliveInBackground: Bool = true
    var notifyOnBackgroundComplete: Bool = true

    enum CodingKeys: String, CodingKey {
        case activeProfileID, searchEngine, searxngURL, maxAgentSteps
        case approvalPolicy, systemPromptOverride
        case webToolsEnabled, workspaceToolsEnabled, jsSandboxEnabled
        case memoryEnabled, clipboardToolEnabled, shortcutsToolEnabled
        case hapticsEnabled, keepAliveInBackground, notifyOnBackgroundComplete
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        self.searchEngine = try c.decodeIfPresent(SearchEngineKind.self, forKey: .searchEngine) ?? .bingRSS
        self.searxngURL = try c.decodeIfPresent(String.self, forKey: .searxngURL) ?? ""
        self.maxAgentSteps = try c.decodeIfPresent(Int.self, forKey: .maxAgentSteps) ?? 12
        self.approvalPolicy = try c.decodeIfPresent(ApprovalPolicy.self, forKey: .approvalPolicy) ?? .autoExecute
        self.systemPromptOverride = try c.decodeIfPresent(String.self, forKey: .systemPromptOverride) ?? ""
        self.webToolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .webToolsEnabled) ?? true
        self.workspaceToolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .workspaceToolsEnabled) ?? true
        self.jsSandboxEnabled = try c.decodeIfPresent(Bool.self, forKey: .jsSandboxEnabled) ?? true
        self.memoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .memoryEnabled) ?? true
        self.clipboardToolEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardToolEnabled) ?? true
        self.shortcutsToolEnabled = try c.decodeIfPresent(Bool.self, forKey: .shortcutsToolEnabled) ?? true
        self.hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true
        self.keepAliveInBackground = try c.decodeIfPresent(Bool.self, forKey: .keepAliveInBackground) ?? true
        self.notifyOnBackgroundComplete = try c.decodeIfPresent(Bool.self, forKey: .notifyOnBackgroundComplete) ?? true
    }
}

struct PendingToolApproval: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let toolCallID: String
    let toolName: String
    let displayTitle: String
    let argumentsPretty: String
    let diffSummary: String?
    let diffPreview: String?
    let fullDiffPreview: String?
    let matchCount: Int?
    let baseFingerprint: String?
    let targetPath: String?
}

struct PendingAgentQuestion: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let toolCallID: String
    let question: String
    let options: [String]
}

struct QueuedPrompt: Identifiable, Equatable {
    let id: UUID
    var text: String
    var attachments: [MessageAttachment]
    let createdAt: Date

    init(id: UUID = UUID(), text: String, attachments: [MessageAttachment] = [], createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.createdAt = createdAt
    }
}

struct SessionDraft: Equatable {
    var text: String = ""
    var attachments: [MessageAttachment] = []
}

enum SessionOperation: Equatable {
    case reply
    case compact
}

/// Decoupled per-session execution, approval, queue, error, and context state.
struct SessionRuntimeState {
    var isRunning: Bool = false
    var liveFocusText: String = ""
    var currentStepIndex: Int = 0
    var activeRunStartedAt: Date? = nil
    var pendingApproval: PendingToolApproval? = nil
    var pendingQuestion: PendingAgentQuestion? = nil
    var queuedPrompts: [QueuedPrompt] = []
    var bannerError: String? = nil
    var lastOperation: SessionOperation = .reply
    var lastContextUsagePercent: Int = 0
    var pinnedWorkspace: String? = nil
    var lastCompletedAt: Date? = nil
    var lastCompletedSummary: String? = nil
}

struct TokenUsageSnapshot: Codable, Equatable {
    var inputTokens: Int
    var outputTokens: Int
    var reasoningTokens: Int

    var totalTokens: Int {
        inputTokens + outputTokens
    }
}

struct DailyUsageRecord: Identifiable, Codable, Equatable {
    var id: String { dayKey }
    var dayKey: String // yyyy-MM-dd
    var requests: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var reasoningTokens: Int = 0

    var totalTokens: Int {
        inputTokens + outputTokens
    }
}

struct ModelUsageRecord: Identifiable, Codable, Equatable {
    var id: String { model }
    var model: String
    var requests: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var reasoningTokens: Int = 0

    var totalTokens: Int {
        inputTokens + outputTokens
    }
}
