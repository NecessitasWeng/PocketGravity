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
    var customHeaders: [String: String] = [:]
    var oauthConfig: OAuth2Configuration = OAuth2Configuration()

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
