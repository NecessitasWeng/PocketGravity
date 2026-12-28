import Foundation

enum ProviderAuthMode: String, Codable, CaseIterable, Identifiable {
    case apiKey = "api_key"
    case openRouterOAuth = "openrouter_oauth"
    case oauth2PKCE = "oauth2_pkce"
    case oauth2DeviceFlow = "oauth2_device_flow"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .apiKey:
            return "API Key (通用)"
        case .openRouterOAuth:
            return "OpenRouter OAuth (PKCE)"
        case .oauth2PKCE:
            return "通用 OAuth 2.0 (PKCE)"
        case .oauth2DeviceFlow:
            return "OAuth 2.0 设备码 (Device Flow)"
        }
    }

    var shortBadge: String {
        switch self {
        case .apiKey: return "API Key"
        case .openRouterOAuth: return "OR OAuth"
        case .oauth2PKCE: return "OAuth2 PKCE"
        case .oauth2DeviceFlow: return "Device OAuth"
        }
    }

    var isOAuth: Bool {
        self != .apiKey
    }
}

struct OAuth2Configuration: Codable, Equatable {
    var authorizationURL: String = ""
    var tokenURL: String = ""
    var deviceAuthorizationURL: String = ""
    var clientID: String = ""
    var scopes: String = "openid profile offline_access"
    var useLoopbackRedirect: Bool = true
    var loopbackPort: Int = 14555
    var customRedirectURI: String = "pocketgravity://oauth/callback"
    var extraAuthParams: [String: String] = [:]

    var effectiveRedirectURI: String {
        if useLoopbackRedirect {
            let port = (loopbackPort >= 1024 && loopbackPort <= 65535) ? loopbackPort : 14555
            return "http://127.0.0.1:\(port)/callback"
        }
        let trimmed = customRedirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "pocketgravity://oauth/callback" : trimmed
    }
}

struct OAuthTokenSet: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var tokenType: String
    var expiresAt: Date?
    var scope: String?
    var obtainedAt: Date

    var isExpiringSoon: Bool {
        guard let expiresAt = expiresAt else { return false }
        return Date().addingTimeInterval(60) >= expiresAt
    }

    var statusSummary: String {
        if let expiresAt = expiresAt {
            let remaining = Int(expiresAt.timeIntervalSinceNow)
            if remaining <= 0 {
                return refreshToken != nil ? "已过期（可自动刷新）" : "已过期（需重新授权）"
            } else if remaining < 3600 {
                return "有效（剩余 \(max(1, remaining / 60)) 分钟）"
            } else {
                return "有效（剩余 \(remaining / 3600) 小时）"
            }
        }
        return "已授权（长期有效）"
    }
}

enum ReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case off = "off"
    case none = "none"
    case minimal = "minimal"
    case low = "low"
    case medium = "medium"
    case high = "high"
    case xhigh = "xhigh"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "默认（不传参数，兼容普通模型）"
        case .none: return "关闭思考 (none)"
        case .minimal: return "极低 (minimal)"
        case .low: return "低 (low)"
        case .medium: return "中 (medium)"
        case .high: return "高 (high)"
        case .xhigh: return "极高 (xhigh)"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return "默认"
        case .none: return "none"
        case .minimal: return "minimal"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .xhigh: return "xhigh"
        }
    }
}

enum ReasoningSummaryMode: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case detailed = "detailed"
    case concise = "concise"
    case none = "none"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动 (auto)"
        case .detailed: return "详细 (detailed)"
        case .concise: return "精简 (concise)"
        case .none: return "不返回摘要 (none)"
        }
    }
}

struct ProviderProfile: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var baseURL: String
    var model: String
    var authMode: ProviderAuthMode
    var temperature: Double = 0.7
    var maxTokens: Int = 4096
    var streamEnabled: Bool = true
    var supportsTools: Bool = true
    var supportsVision: Bool = true
    var reasoningEffort: ReasoningEffort = .off
    var reasoningSummary: ReasoningSummaryMode = .auto
    var customHeaders: [String: String] = [:]
    var oauthConfig: OAuth2Configuration = OAuth2Configuration()

    enum CodingKeys: String, CodingKey {
        case id, name, baseURL, model, authMode, temperature, maxTokens
        case streamEnabled, supportsTools, supportsVision
        case reasoningEffort, reasoningSummary
        case customHeaders, oauthConfig
    }

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        model: String,
        authMode: ProviderAuthMode,
        temperature: Double = 0.7,
        maxTokens: Int = 4096,
        streamEnabled: Bool = true,
        supportsTools: Bool = true,
        supportsVision: Bool = true,
        reasoningEffort: ReasoningEffort = .off,
        reasoningSummary: ReasoningSummaryMode = .auto,
        customHeaders: [String: String] = [:],
        oauthConfig: OAuth2Configuration = OAuth2Configuration()
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.authMode = authMode
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.streamEnabled = streamEnabled
        self.supportsTools = supportsTools
        self.supportsVision = supportsVision
        self.reasoningEffort = reasoningEffort
        self.reasoningSummary = reasoningSummary
        self.customHeaders = customHeaders
        self.oauthConfig = oauthConfig
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decode(String.self, forKey: .name)
        self.baseURL = try c.decode(String.self, forKey: .baseURL)
        self.model = try c.decode(String.self, forKey: .model)
        self.authMode = try c.decodeIfPresent(ProviderAuthMode.self, forKey: .authMode) ?? .apiKey
        self.temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
        self.maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 4096
        self.streamEnabled = try c.decodeIfPresent(Bool.self, forKey: .streamEnabled) ?? true
        self.supportsTools = try c.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? true
        self.supportsVision = try c.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? true
        self.reasoningEffort = try c.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort) ?? .off
        self.reasoningSummary = try c.decodeIfPresent(ReasoningSummaryMode.self, forKey: .reasoningSummary) ?? .auto
        self.customHeaders = try c.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
        self.oauthConfig = try c.decodeIfPresent(OAuth2Configuration.self, forKey: .oauthConfig) ?? OAuth2Configuration()
    }

    var normalizedBaseURL: String {
        var url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") {
            url.removeLast()
        }
        return url
    }

    var responsesURL: URL? {
        let base = normalizedBaseURL
        if base.hasSuffix("/responses") {
            return URL(string: base)
        }
        if base.hasSuffix("/chat/completions") {
            let stripped = String(base.dropLast("/chat/completions".count))
            return URL(string: stripped + "/responses")
        }
        return URL(string: base + "/responses")
    }

    var modelsURL: URL? {
        let base = normalizedBaseURL
        if base.hasSuffix("/responses") {
            let stripped = String(base.dropLast("/responses".count))
            return URL(string: stripped + "/models")
        }
        if base.hasSuffix("/chat/completions") {
            let stripped = String(base.dropLast("/chat/completions".count))
            return URL(string: stripped + "/models")
        }
        if base.hasSuffix("/models") {
            return URL(string: base)
        }
        return URL(string: base + "/models")
    }
}

extension ProviderProfile {
    static func defaultProfiles() -> [ProviderProfile] {
        [
            openAIPreset(),
            openRouterOAuthPreset(),
            deepSeekPreset(),
            customOAuthPKCEPreset()
        ]
    }

    static func openAIPreset() -> ProviderProfile {
        ProviderProfile(
            name: "OpenAI / 通用中转",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            authMode: .apiKey,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: true
        )
    }

    static func openRouterOAuthPreset() -> ProviderProfile {
        ProviderProfile(
            name: "OpenRouter (一键 OAuth)",
            baseURL: "https://openrouter.ai/api/v1",
            model: "openai/gpt-4o-mini",
            authMode: .openRouterOAuth,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: true,
            customHeaders: [
                "HTTP-Referer": "https://pocketgravity.local",
                "X-Title": "PocketGravity iOS Agent"
            ],
            oauthConfig: OAuth2Configuration(
                authorizationURL: "https://openrouter.ai/auth",
                tokenURL: "https://openrouter.ai/api/v1/auth/keys",
                clientID: "",
                scopes: "",
                useLoopbackRedirect: true,
                loopbackPort: 14555
            )
        )
    }

    static func deepSeekPreset() -> ProviderProfile {
        ProviderProfile(
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-chat",
            authMode: .apiKey,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: false
        )
    }

    static func siliconFlowPreset() -> ProviderProfile {
        ProviderProfile(
            name: "硅基流动 SiliconFlow",
            baseURL: "https://api.siliconflow.cn/v1",
            model: "deepseek-ai/DeepSeek-V3",
            authMode: .apiKey,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: true
        )
    }

    static func moonshotPreset() -> ProviderProfile {
        ProviderProfile(
            name: "Moonshot Kimi",
            baseURL: "https://api.moonshot.cn/v1",
            model: "moonshot-v1-32k",
            authMode: .apiKey,
            temperature: 0.5,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: false
        )
    }

    static func ollamaLocalPreset() -> ProviderProfile {
        ProviderProfile(
            name: "局域网 Ollama",
            baseURL: "http://192.168.1.100:11434/v1",
            model: "qwen2.5:7b",
            authMode: .apiKey,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: false
        )
    }

    static func customOAuthPKCEPreset() -> ProviderProfile {
        ProviderProfile(
            name: "自定义 OAuth 2.0 (PKCE)",
            baseURL: "https://your-gateway.example.com/v1",
            model: "gpt-4o",
            authMode: .oauth2PKCE,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: true,
            oauthConfig: OAuth2Configuration(
                authorizationURL: "https://auth.example.com/oauth/authorize",
                tokenURL: "https://auth.example.com/oauth/token",
                clientID: "",
                scopes: "openid profile offline_access",
                useLoopbackRedirect: true,
                loopbackPort: 14555,
                customRedirectURI: "pocketgravity://oauth/callback"
            )
        )
    }

    static func customDeviceFlowPreset() -> ProviderProfile {
        ProviderProfile(
            name: "自定义 OAuth 设备码",
            baseURL: "https://models.inference.ai.azure.com",
            model: "gpt-4o-mini",
            authMode: .oauth2DeviceFlow,
            temperature: 0.7,
            maxTokens: 4096,
            streamEnabled: true,
            supportsTools: true,
            supportsVision: true,
            oauthConfig: OAuth2Configuration(
                authorizationURL: "",
                tokenURL: "https://github.com/login/oauth/access_token",
                deviceAuthorizationURL: "https://github.com/login/device/code",
                clientID: "",
                scopes: "read:user"
            )
        )
    }
}
