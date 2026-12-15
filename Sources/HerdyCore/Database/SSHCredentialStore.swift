import Foundation
import LocalAuthentication
import Security

public enum SSHSecretKind: String, CaseIterable, Sendable {
    case password
    case passphrase
}

public final class SSHCredentialStore: @unchecked Sendable {
    public typealias KeychainRead = (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus

    private let service: String
    private let useDataProtection: Bool
    private let readKeychain: KeychainRead
    private let updateKeychain: (CFDictionary, CFDictionary) -> OSStatus
    private let addKeychain: KeychainRead
    private let deleteKeychain: (CFDictionary) -> OSStatus
    private let lock = NSLock()
    private var cachedSecrets: [String: String] = [:]

    public init(
        service: String = "dev.herdy.app.ssh",
        useDataProtection: Bool = Bundle.main.object(forInfoDictionaryKey: "HerdyUsesDataProtectionKeychain") as? Bool == true,
        updateKeychain: @escaping (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
        addKeychain: @escaping KeychainRead = SecItemAdd,
        deleteKeychain: @escaping (CFDictionary) -> OSStatus = SecItemDelete,
        readKeychain: @escaping KeychainRead = SecItemCopyMatching
    ) {
        self.service = service
        self.useDataProtection = useDataProtection
        self.updateKeychain = updateKeychain
        self.addKeychain = addKeychain
        self.deleteKeychain = deleteKeychain
        self.readKeychain = readKeychain
    }

    public func hasSecret(for connectionID: String, kind: SSHSecretKind) throws -> Bool {
        let account = accountKey(for: connectionID, kind: kind)
        lock.lock()
        let cached = cachedSecrets[account] != nil
        lock.unlock()
        if cached { return true }

        if try containsSecret(matching: keyQuery(account: account, dataProtection: useDataProtection)) {
            return true
        }
        return useDataProtection ? try containsSecret(matching: keyQuery(account: account, dataProtection: false)) : false
    }

    public func secret(for connectionID: String, kind: SSHSecretKind) throws -> String? {
        let account = accountKey(for: connectionID, kind: kind)
        lock.lock()
        if let cached = cachedSecrets[account] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let primary = try readSecret(matching: keyQuery(account: account, dataProtection: useDataProtection))
        let resolved = try primary ?? (useDataProtection ? readSecret(matching: keyQuery(account: account, dataProtection: false)) : nil)

        if let resolved {
            lock.lock()
            cachedSecrets[account] = resolved
            lock.unlock()
        }
        return resolved
    }

    public func setSecret(
        _ secret: String?,
        for connectionID: String,
        kind: SSHSecretKind,
        label: String
    ) throws {
        let account = accountKey(for: connectionID, kind: kind)
        let legacyQuery = keyQuery(account: account, dataProtection: false)
        let query = keyQuery(account: account, dataProtection: useDataProtection)

        guard let secret, !secret.isEmpty else {
            // Remove fallback first so a failed delete cannot revive an older credential.
            if useDataProtection {
                try deleteSecret(matching: legacyQuery)
            }
            try deleteSecret(matching: query)
            lock.lock()
            cachedSecrets.removeValue(forKey: account)
            lock.unlock()
            return
        }

        let data = Data(secret.utf8)
        let status = updateKeychain(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Herdy DB SSH (\(kind.rawValue)) · \(label)"
            if useDataProtection {
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            try checkKeychain(addKeychain(item as CFDictionary, nil))
            if useDataProtection {
                do {
                    try deleteSecret(matching: legacyQuery)
                } catch {
                    try deleteSecret(matching: query)
                    throw error
                }
            }
        } else {
            try checkKeychain(status)
        }

        lock.lock()
        cachedSecrets[account] = secret
        lock.unlock()
    }

    public func deleteAllSecrets(for connectionID: String) throws {
        for kind in SSHSecretKind.allCases {
            try setSecret(nil, for: connectionID, kind: kind, label: "")
        }
    }

    private func accountKey(for connectionID: String, kind: SSHSecretKind) -> String {
        "\(connectionID)/\(kind.rawValue)"
    }

    private func keyQuery(account: String, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    private func containsSecret(matching attributes: [String: Any]) throws -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = attributes
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = readKeychain(query as CFDictionary, &item)
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed {
            return false
        }
        try checkKeychain(status)
        return true
    }

    private func readSecret(matching attributes: [String: Any]) throws -> String? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = readKeychain(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        try checkKeychain(status)
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return value
    }

    private func deleteSecret(matching query: [String: Any]) throws {
        let status = deleteKeychain(query as CFDictionary)
        if status != errSecItemNotFound {
            try checkKeychain(status)
        }
    }

    private func checkKeychain(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw KeychainError(status: status)
        }
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
            return "Could not access SSH credential in Keychain. \(reason)"
        }
    }
}
