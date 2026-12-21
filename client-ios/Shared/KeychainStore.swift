import Foundation
import Security

/// Secure credential & configuration storage backed by iOS Keychain + UserDefaults.
///
/// Designed to work out-of-the-box with BOTH:
/// - Paid Apple Developer accounts (when App Group `group.com.notifyvault.ios` is enabled in Xcode Signing & Capabilities,
///   main app and Share Extension automatically share server URL & tokens).
/// - Free Personal Apple IDs (no App Groups entitlement required; each target stores its own config safely in Keychain).
public final class VaultCredentialsStore: @unchecked Sendable {
    public static let shared = VaultCredentialsStore()
    public static let appGroupID = "group.com.notifyvault.ios"

    private let service = "com.notifyvault.ios"
    private let defaults: UserDefaults

    private enum Keys {
        static let serverURL = "vault_server_url"
        static let username = "vault_username"
        static let password = "vault_password"
        static let sessionToken = "vault_session_token"
        static let vaultToken = "vault_ingest_token"
        static let rememberPassword = "vault_remember_password"
        static let biometricLock = "vault_biometric_lock"
    }

    private init() {
        // Use App Group suite if the provisioning profile grants it, otherwise fall back to standard defaults.
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID),
           FileManager.default.isWritableFile(atPath: containerURL.path),
           let groupDefaults = UserDefaults(suiteName: Self.appGroupID) {
            self.defaults = groupDefaults
        } else {
            self.defaults = .standard
        }
    }

    // MARK: - Non-sensitive preferences

    public var serverURL: String {
        get { defaults.string(forKey: Keys.serverURL) ?? "" }
        set {
            let cleaned = Self.normalizeServerURL(newValue)
            defaults.set(cleaned, forKey: Keys.serverURL)
        }
    }

    public var rememberPassword: Bool {
        get {
            if defaults.object(forKey: Keys.rememberPassword) == nil { return true }
            return defaults.bool(forKey: Keys.rememberPassword)
        }
        set { defaults.set(newValue, forKey: Keys.rememberPassword) }
    }

    public var biometricLockEnabled: Bool {
        get { defaults.bool(forKey: Keys.biometricLock) }
        set { defaults.set(newValue, forKey: Keys.biometricLock) }
    }

    public var isUsingAppGroup: Bool {
        defaults != UserDefaults.standard
    }

    // MARK: - Sensitive values in Keychain

    public var username: String {
        get { readKeychain(account: Keys.username) ?? defaults.string(forKey: Keys.username) ?? "" }
        set {
            if newValue.isEmpty {
                deleteKeychain(account: Keys.username)
                defaults.removeObject(forKey: Keys.username)
            } else {
                writeKeychain(account: Keys.username, value: newValue)
                defaults.set(newValue, forKey: Keys.username)
            }
        }
    }

    public var password: String? {
        get { readKeychain(account: Keys.password) }
        set {
            if let value = newValue, !value.isEmpty {
                writeKeychain(account: Keys.password, value: value)
            } else {
                deleteKeychain(account: Keys.password)
            }
        }
    }

    public var sessionToken: String? {
        get {
            if let token = readKeychain(account: Keys.sessionToken), !token.isEmpty {
                return token
            }
            // Fallback for App Group shared session when Keychain Access Groups isn't configured
            if isUsingAppGroup, let shared = defaults.string(forKey: Keys.sessionToken), !shared.isEmpty {
                return shared
            }
            return nil
        }
        set {
            if let value = newValue, !value.isEmpty {
                writeKeychain(account: Keys.sessionToken, value: value)
                if isUsingAppGroup {
                    defaults.set(value, forKey: Keys.sessionToken)
                }
            } else {
                deleteKeychain(account: Keys.sessionToken)
                defaults.removeObject(forKey: Keys.sessionToken)
            }
        }
    }

    /// Optional write-only `VAULT_TOKEN` (useful for Share Extension quick setup without full login).
    public var vaultToken: String? {
        get {
            if let token = readKeychain(account: Keys.vaultToken), !token.isEmpty {
                return token
            }
            if isUsingAppGroup, let shared = defaults.string(forKey: Keys.vaultToken), !shared.isEmpty {
                return shared
            }
            return nil
        }
        set {
            if let value = newValue, !value.isEmpty {
                writeKeychain(account: Keys.vaultToken, value: value)
                if isUsingAppGroup {
                    defaults.set(value, forKey: Keys.vaultToken)
                }
            } else {
                deleteKeychain(account: Keys.vaultToken)
                defaults.removeObject(forKey: Keys.vaultToken)
            }
        }
    }

    public func clearSession(keepSavedCredentials: Bool) {
        sessionToken = nil
        if !keepSavedCredentials {
            password = nil
        }
    }

    public static func normalizeServerURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    // MARK: - Low-level Keychain helpers

    private func writeKeychain(account: String, value: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(insert as CFDictionary, nil)
    }

    private func readKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
