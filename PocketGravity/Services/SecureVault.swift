import Foundation
import Security
import CryptoKit

/// Keychain-first credential store with transparent AES-GCM encrypted file fallback
/// so TrollStore / unsigned / re-signed builds NEVER fail with errSecMissingEntitlement (-34018).
final class SecureVault {
    static let shared = SecureVault()

    private let service = "com.pocketgravity.agent.vault"
    private let lock = NSLock()
    private let fallbackFileURL: URL
    private let fallbackKeyURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("PocketGravity/Vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fallbackFileURL = dir.appendingPathComponent("secrets.enc")
        self.fallbackKeyURL = dir.appendingPathComponent(".vault.key")
    }

    // MARK: - Convenience Keys

    func apiKey(for profileID: UUID) -> String {
        readString(forKey: "apikey_\(profileID.uuidString)") ?? ""
    }

    func setAPIKey(_ key: String, for profileID: UUID) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteValue(forKey: "apikey_\(profileID.uuidString)")
        } else {
            saveString(trimmed, forKey: "apikey_\(profileID.uuidString)")
        }
    }

    func oauthClientSecret(for profileID: UUID) -> String {
        readString(forKey: "oauth_secret_\(profileID.uuidString)") ?? ""
    }

    func setOAuthClientSecret(_ secret: String, for profileID: UUID) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteValue(forKey: "oauth_secret_\(profileID.uuidString)")
        } else {
            saveString(trimmed, forKey: "oauth_secret_\(profileID.uuidString)")
        }
    }

    func oauthTokenSet(for profileID: UUID) -> OAuthTokenSet? {
        guard let raw = readData(forKey: "oauth_token_\(profileID.uuidString)") else { return nil }
        return try? JSONDecoder().decode(OAuthTokenSet.self, from: raw)
    }

    func setOAuthTokenSet(_ tokenSet: OAuthTokenSet?, for profileID: UUID) {
        let key = "oauth_token_\(profileID.uuidString)"
        guard let tokenSet = tokenSet, let data = try? JSONEncoder().encode(tokenSet) else {
            deleteValue(forKey: key)
            return
        }
        saveData(data, forKey: key)
    }

    func searchAPIKey(for engine: SearchEngineKind) -> String {
        readString(forKey: "search_key_\(engine.rawValue)") ?? ""
    }

    func setSearchAPIKey(_ value: String, for engine: SearchEngineKind) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "search_key_\(engine.rawValue)"
        if trimmed.isEmpty {
            deleteValue(forKey: key)
        } else {
            saveString(trimmed, forKey: key)
        }
    }

    func clearSecrets(for profileID: UUID) {
        deleteValue(forKey: "apikey_\(profileID.uuidString)")
        deleteValue(forKey: "oauth_secret_\(profileID.uuidString)")
        deleteValue(forKey: "oauth_token_\(profileID.uuidString)")
    }

    // MARK: - Low-Level Storage

    func saveString(_ value: String, forKey key: String) {
        guard let data = value.data(using: .utf8) else { return }
        saveData(data, forKey: key)
    }

    func readString(forKey key: String) -> String? {
        guard let data = readData(forKey: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveData(_ data: Data, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }

        let status = keychainWrite(data: data, key: key)
        if status == errSecSuccess {
            // Keep fallback clean if keychain succeeded
            var dict = readFallbackStore()
            if dict.removeValue(forKey: key) != nil {
                writeFallbackStore(dict)
            }
        } else {
            // Fallback to AES-GCM sandbox vault (handles TrollStore -34018 gracefully)
            var dict = readFallbackStore()
            dict[key] = data.base64EncodedString()
            writeFallbackStore(dict)
        }
    }

    func readData(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        if let kcData = keychainRead(key: key) {
            return kcData
        }
        let dict = readFallbackStore()
        if let b64 = dict[key], let decoded = Data(base64Encoded: b64) {
            return decoded
        }
        return nil
    }

    func deleteValue(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }

        keychainDelete(key: key)
        var dict = readFallbackStore()
        if dict.removeValue(forKey: key) != nil {
            writeFallbackStore(dict)
        }
    }

    // MARK: - Keychain Operations

    private func keychainWrite(data: Data, key: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func keychainRead(key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func keychainDelete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - AES-GCM Fallback Store

    private func loadOrCreateSymmetricKey() -> SymmetricKey {
        if let existing = try? Data(contentsOf: fallbackKeyURL), existing.count == 32 {
            return SymmetricKey(data: existing)
        }
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }
        try? keyData.write(to: fallbackKeyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return key
    }

    private func readFallbackStore() -> [String: String] {
        guard let encrypted = try? Data(contentsOf: fallbackFileURL) else { return [:] }
        let key = loadOrCreateSymmetricKey()
        guard let sealedBox = try? AES.GCM.SealedBox(combined: encrypted),
              let decrypted = try? AES.GCM.open(sealedBox, using: key),
              let dict = try? JSONDecoder().decode([String: String].self, from: decrypted) else {
            return [:]
        }
        return dict
    }

    private func writeFallbackStore(_ dict: [String: String]) {
        let key = loadOrCreateSymmetricKey()
        guard let raw = try? JSONEncoder().encode(dict),
              let sealed = try? AES.GCM.seal(raw, using: key),
              let combined = sealed.combined else {
            return
        }
        try? combined.write(to: fallbackFileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
