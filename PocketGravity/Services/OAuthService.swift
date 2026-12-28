import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

enum OAuthError: LocalizedError {
    case invalidConfiguration(String)
    case cancelled
    case stateMismatch
    case missingAuthorizationCode
    case tokenExchangeFailed(String)
    case noTokenAvailable
    case deviceFlowPending
    case deviceFlowExpired(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let msg): return "OAuth 配置错误：\(msg)"
        case .cancelled: return "已取消 OAuth 授权"
        case .stateMismatch: return "OAuth 安全校验失败（state 不匹配）"
        case .missingAuthorizationCode: return "回调中未找到授权码 (code)"
        case .tokenExchangeFailed(let msg): return "换取 Token 失败：\(msg)"
        case .noTokenAvailable: return "尚未完成 OAuth 授权，请先在设置中登录"
        case .deviceFlowPending: return "等待用户在浏览器中确认授权..."
        case .deviceFlowExpired(let msg): return "设备码授权失败：\(msg)"
        }
    }
}

struct DeviceCodeChallenge {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let verificationURIComplete: String?
    let expiresIn: Int
    let interval: Int
}

final class OAuthService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = OAuthService()

    private var activeSession: ASWebAuthenticationSession?
    private let loopbackServer = LoopbackCallbackServer()

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }

        if let window = scenes.first?.windows.first(where: { $0.isKeyWindow }) {
            return window
        }
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first {
            return window
        }
        return ASPresentationAnchor()
    }

    // MARK: - Unified Token Resolver

    func resolveBearerToken(for profile: ProviderProfile) async throws -> String {
        switch profile.authMode {
        case .apiKey, .openRouterOAuth:
            let key = SecureVault.shared.apiKey(for: profile.id)
            return key
        case .oauth2PKCE, .oauth2DeviceFlow:
            return try await validOAuthAccessToken(for: profile)
        }
    }

    // MARK: - 1. OpenRouter PKCE OAuth (1-Tap API Key Provisioning)

    @MainActor
    func authenticateOpenRouter(profile: ProviderProfile) async throws -> String {
        let verifier = generateCodeVerifier()
        let challenge = generateCodeChallenge(from: verifier)

        var loopbackCapturedURL: URL?
        let boundPort = try loopbackServer.start(preferredPort: profile.oauthConfig.loopbackPort) { url in
            loopbackCapturedURL = url
        }
        defer { loopbackServer.stop() }

        let callbackURL = "http://127.0.0.1:\(boundPort)/callback"
        var components = URLComponents(string: "https://openrouter.ai/auth")
        components?.queryItems = [
            URLQueryItem(name: "callback_url", value: callbackURL),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let authURL = components?.url else {
            throw OAuthError.invalidConfiguration("无法构造 OpenRouter 授权链接")
        }

        let returnedURL = try await startWebAuthSession(url: authURL, callbackScheme: "pocketgravity")
        let finalURL = returnedURL ?? loopbackCapturedURL
        guard let finalURL = finalURL,
              let code = extractQueryParam("code", from: finalURL),
              !code.isEmpty else {
            throw OAuthError.missingAuthorizationCode
        }

        // Exchange code for an OpenRouter API Key
        guard let exchangeURL = URL(string: "https://openrouter.ai/api/v1/auth/keys") else {
            throw OAuthError.invalidConfiguration("无效的 OpenRouter Keys 接口地址")
        }

        var request = URLRequest(url: exchangeURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = [
            "code": code,
            "code_verifier": verifier,
            "code_challenge_method": "S256"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "未知错误"
            throw OAuthError.tokenExchangeFailed(body)
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apiKey = json["key"] as? String, !apiKey.isEmpty else {
            throw OAuthError.tokenExchangeFailed("响应中未包含 key 字段")
        }

        SecureVault.shared.setAPIKey(apiKey, for: profile.id)
        return apiKey
    }

    // MARK: - 2. Generic OAuth 2.0 Authorization Code + PKCE

    @MainActor
    func authenticateGenericPKCE(profile: ProviderProfile) async throws -> OAuthTokenSet {
        let cfg = profile.oauthConfig
        let authEndpoint = cfg.authorizationURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenEndpoint = cfg.tokenURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = cfg.clientID.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !authEndpoint.isEmpty, var components = URLComponents(string: authEndpoint) else {
            throw OAuthError.invalidConfiguration("请填写有效的 Authorization URL")
        }
        guard !tokenEndpoint.isEmpty, let tokenURL = URL(string: tokenEndpoint) else {
            throw OAuthError.invalidConfiguration("请填写有效的 Token URL")
        }
        guard !clientID.isEmpty else {
            throw OAuthError.invalidConfiguration("请填写 Client ID")
        }

        let verifier = generateCodeVerifier()
        let challenge = generateCodeChallenge(from: verifier)
        let state = generateRandomState()

        var redirectURI = cfg.effectiveRedirectURI
        var callbackScheme = "pocketgravity"
        var loopbackCapturedURL: URL?

        if cfg.useLoopbackRedirect {
            let boundPort = try loopbackServer.start(preferredPort: cfg.loopbackPort) { url in
                loopbackCapturedURL = url
            }
            redirectURI = "http://127.0.0.1:\(boundPort)/callback"
        } else if let scheme = URL(string: redirectURI)?.scheme, !scheme.isEmpty {
            callbackScheme = scheme
        }

        defer { loopbackServer.stop() }

        var queryItems = components.queryItems ?? []
        queryItems.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ])
        let trimmedScopes = cfg.scopes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedScopes.isEmpty {
            queryItems.append(URLQueryItem(name: "scope", value: trimmedScopes))
        }
        for (k, v) in cfg.extraAuthParams where !k.isEmpty {
            queryItems.append(URLQueryItem(name: k, value: v))
        }
        components.queryItems = queryItems

        guard let authURL = components.url else {
            throw OAuthError.invalidConfiguration("无法构造 OAuth 授权地址")
        }

        let returnedURL = try await startWebAuthSession(url: authURL, callbackScheme: callbackScheme)
        let finalURL = returnedURL ?? loopbackCapturedURL
        guard let finalURL = finalURL else {
            throw OAuthError.missingAuthorizationCode
        }

        if let oauthErr = extractQueryParam("error", from: finalURL) {
            let desc = extractQueryParam("error_description", from: finalURL) ?? oauthErr
            throw OAuthError.tokenExchangeFailed(desc)
        }

        if let returnedState = extractQueryParam("state", from: finalURL), returnedState != state {
            throw OAuthError.stateMismatch
        }

        guard let code = extractQueryParam("code", from: finalURL), !code.isEmpty else {
            throw OAuthError.missingAuthorizationCode
        }

        var formParams: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientID,
            "code_verifier": verifier
        ]
        let secret = SecureVault.shared.oauthClientSecret(for: profile.id)
        if !secret.isEmpty {
            formParams["client_secret"] = secret
        }

        let tokenSet = try await postTokenRequest(url: tokenURL, params: formParams, fallbackRefreshToken: nil)
        SecureVault.shared.setOAuthTokenSet(tokenSet, for: profile.id)
        return tokenSet
    }

    // MARK: - 3. Generic OAuth 2.0 Device Flow (RFC 8628)

    func startDeviceAuthorization(profile: ProviderProfile) async throws -> DeviceCodeChallenge {
        let cfg = profile.oauthConfig
        guard let deviceURL = URL(string: cfg.deviceAuthorizationURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw OAuthError.invalidConfiguration("请填写有效的 Device Authorization URL")
        }
        let clientID = cfg.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            throw OAuthError.invalidConfiguration("请填写 Client ID")
        }

        var params: [String: String] = ["client_id": clientID]
        let scopes = cfg.scopes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !scopes.isEmpty {
            params["scope"] = scopes
        }

        var request = URLRequest(url: deviceURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncode(params)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deviceCode = json["device_code"] as? String,
              let userCode = json["user_code"] as? String,
              let verificationURI = (json["verification_uri"] as? String) ?? (json["verification_url"] as? String) else {
            let body = String(data: data, encoding: .utf8) ?? "响应解析失败"
            throw OAuthError.tokenExchangeFailed(body)
        }

        let expiresIn = (json["expires_in"] as? Int) ?? 900
        let interval = max(3, (json["interval"] as? Int) ?? 5)
        let completeURI = json["verification_uri_complete"] as? String

        return DeviceCodeChallenge(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURI: verificationURI,
            verificationURIComplete: completeURI,
            expiresIn: expiresIn,
            interval: interval
        )
    }

    func pollDeviceToken(profile: ProviderProfile, challenge: DeviceCodeChallenge) async throws -> OAuthTokenSet {
        let cfg = profile.oauthConfig
        guard let tokenURL = URL(string: cfg.tokenURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw OAuthError.invalidConfiguration("请填写有效的 Token URL")
        }

        let deadline = Date().addingTimeInterval(TimeInterval(challenge.expiresIn))
        var pollInterval = UInt64(challenge.interval)

        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: pollInterval * 1_000_000_000)

            var params: [String: String] = [
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                "device_code": challenge.deviceCode,
                "client_id": cfg.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            ]
            let secret = SecureVault.shared.oauthClientSecret(for: profile.id)
            if !secret.isEmpty {
                params["client_secret"] = secret
            }

            var request = URLRequest(url: tokenURL)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = formEncode(params)

            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let accessToken = json["access_token"] as? String, !accessToken.isEmpty {
                let tokenSet = parseTokenSet(json: json, fallbackRefreshToken: nil)
                SecureVault.shared.setOAuthTokenSet(tokenSet, for: profile.id)
                return tokenSet
            }

            if let err = json["error"] as? String {
                switch err {
                case "authorization_pending":
                    continue
                case "slow_down":
                    pollInterval += 5
                    continue
                case "expired_token":
                    throw OAuthError.deviceFlowExpired("设备码已过期，请重新获取")
                case "access_denied":
                    throw OAuthError.cancelled
                default:
                    let desc = (json["error_description"] as? String) ?? err
                    throw OAuthError.tokenExchangeFailed(desc)
                }
            }
        }

        throw OAuthError.deviceFlowExpired("等待授权超时")
    }

    // MARK: - Token Refresh

    func validOAuthAccessToken(for profile: ProviderProfile) async throws -> String {
        guard let current = SecureVault.shared.oauthTokenSet(for: profile.id) else {
            throw OAuthError.noTokenAvailable
        }
        if !current.isExpiringSoon {
            return current.accessToken
        }
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            return current.accessToken
        }
        let refreshed = try await refreshOAuthToken(profile: profile, refreshToken: refreshToken)
        return refreshed.accessToken
    }

    func refreshOAuthToken(profile: ProviderProfile, refreshToken: String? = nil) async throws -> OAuthTokenSet {
        let cfg = profile.oauthConfig
        guard let tokenURL = URL(string: cfg.tokenURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw OAuthError.invalidConfiguration("无效的 Token URL")
        }
        let existingRefresh = refreshToken ?? SecureVault.shared.oauthTokenSet(for: profile.id)?.refreshToken
        guard let tokenToUse = existingRefresh, !tokenToUse.isEmpty else {
            throw OAuthError.tokenExchangeFailed("缺少 refresh_token，请重新授权")
        }

        var params: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": tokenToUse,
            "client_id": cfg.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        let secret = SecureVault.shared.oauthClientSecret(for: profile.id)
        if !secret.isEmpty {
            params["client_secret"] = secret
        }

        let newSet = try await postTokenRequest(url: tokenURL, params: params, fallbackRefreshToken: tokenToUse)
        SecureVault.shared.setOAuthTokenSet(newSet, for: profile.id)
        return newSet
    }

    // MARK: - Internal Helpers

    @MainActor
    private func startWebAuthSession(url: URL, callbackScheme: String) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                self?.activeSession = nil
                guard !resumed else { return }
                resumed = true

                if let error = error {
                    if let authErr = error as? ASWebAuthenticationSessionError,
                       authErr.code == .canceledLogin {
                        continuation.resume(throwing: OAuthError.cancelled)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                if !resumed {
                    resumed = true
                    continuation.resume(throwing: OAuthError.invalidConfiguration("无法拉起系统授权页面"))
                }
            }
        }
    }

    private func postTokenRequest(url: URL, params: [String: String], fallbackRefreshToken: String?) async throws -> OAuthTokenSet {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncode(params)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OAuthError.tokenExchangeFailed("无效的 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw OAuthError.tokenExchangeFailed("HTTP \(http.statusCode): \(body)")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OAuthError.tokenExchangeFailed("响应中未找到 access_token：\(body)")
        }

        return parseTokenSet(json: json, fallbackRefreshToken: fallbackRefreshToken)
    }

    private func parseTokenSet(json: [String: Any], fallbackRefreshToken: String?) -> OAuthTokenSet {
        let accessToken = (json["access_token"] as? String) ?? ""
        let refresh = (json["refresh_token"] as? String) ?? fallbackRefreshToken
        let tokenType = (json["token_type"] as? String) ?? "Bearer"
        let scope = json["scope"] as? String
        var expiresAt: Date? = nil
        if let expiresIn = json["expires_in"] as? TimeInterval, expiresIn > 0 {
            expiresAt = Date().addingTimeInterval(expiresIn)
        } else if let expiresInInt = json["expires_in"] as? Int, expiresInInt > 0 {
            expiresAt = Date().addingTimeInterval(TimeInterval(expiresInInt))
        }
        return OAuthTokenSet(
            accessToken: accessToken,
            refreshToken: refresh,
            tokenType: tokenType,
            expiresAt: expiresAt,
            scope: scope,
            obtainedAt: Date()
        )
    }

    private func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private func generateCodeChallenge(from verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(hash))
    }

    private func generateRandomState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func extractQueryParam(_ name: String, from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }

    private func formEncode(_ params: [String: String]) -> Data? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?/")
        let pairs = params.map { key, value -> String in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(ek)=\(ev)"
        }
        return pairs.joined(separator: "&").data(using: .utf8)
    }
}
