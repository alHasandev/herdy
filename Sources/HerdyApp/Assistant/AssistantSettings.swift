import Foundation
import HerdyCore
import Security

struct AssistantSettings: Codable {
    var activeProvider: AssistantProvider = .openAI
    var openAI = AssistantProfile(provider: .openAI)
    var anthropic = AssistantProfile(provider: .anthropic)

    subscript(provider: AssistantProvider) -> AssistantProfile {
        get { provider == .openAI ? openAI : anthropic }
        set {
            switch provider {
            case .openAI: openAI = newValue
            case .anthropic: anthropic = newValue
            }
        }
    }
}

struct AssistantSettingsStore {
    let file: URL

    func load() throws -> AssistantSettings {
        guard FileManager.default.fileExists(atPath: file.path) else { return AssistantSettings() }
        return try JSONDecoder().decode(AssistantSettings.self, from: Data(contentsOf: file))
    }

    func save(_ settings: AssistantSettings) throws {
        let data = try JSONEncoder().encode(settings)
        try data.write(to: file, options: .atomic)
    }

    func key(for provider: AssistantProvider, endpoint: AssistantEndpoint) throws -> String? {
        var query = keyQuery(for: provider, endpoint: endpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try checkKeychain(status)
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return key
    }

    func setKey(_ key: String?, for provider: AssistantProvider, endpoint: AssistantEndpoint) throws {
        var query = keyQuery(for: provider, endpoint: endpoint)
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try checkKeychain(status) }
            return
        }
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrLabel as String] = "Herdy AI Assistant · \(provider.title) · \(endpoint.host)"
            try checkKeychain(SecItemAdd(query as CFDictionary, nil))
        } else {
            try checkKeychain(status)
        }
    }

    private func keyQuery(for provider: AssistantProvider, endpoint: AssistantEndpoint) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.herdy.app.assistant",
            kSecAttrAccount as String: "\(file.path)\n\(provider.rawValue)\n\(endpoint.baseURL.absoluteString)"
        ]
    }

    private func checkKeychain(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)"
            return "Could not access the Herdy API key in Keychain. \(reason)"
        }
    }
}
