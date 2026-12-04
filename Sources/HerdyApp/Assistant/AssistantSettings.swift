import Foundation
import HerdyCore
import Security

struct AssistantSettings: Codable {
    var activeProvider: AssistantProvider = .openAI
    var openAI = AssistantProfile(provider: .openAI)
    var anthropic = AssistantProfile(provider: .anthropic)
    var decision: DecisionModelProfile?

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

enum DecisionModelConnection: String, CaseIterable, Codable, Identifiable {
    case off, chatGateway, jev, clef, custom

    var id: Self { self }

    var title: String {
        switch self {
        case .off: return "Off"
        case .chatGateway: return "Use Active Chat Gateway"
        case .jev: return "Jev · TypeSafe"
        case .clef: return "Clef · Cloudflare Workers AI"
        case .custom: return "Custom System One Endpoint"
        }
    }

    var defaultModel: String {
        switch self {
        case .jev: return "jev-latest"
        case .clef: return "@cf/cloudflare/clef-flash"
        default: return ""
        }
    }
}

struct DecisionModelProfile: Codable, Equatable {
    var connection: DecisionModelConnection = .off
    var model = ""
    var baseURL = ""
    var cloudflareAccountID = ""

    var endpoint: String {
        switch connection {
        case .jev: return "https://api.typesafe.ai"
        case .clef: return "https://api.cloudflare.com"
        default: return baseURL
        }
    }

    func credentialAccount(for endpoint: AssistantEndpoint) -> String {
        let account = connection == .clef ? "\n\(cloudflareAccountID)" : ""
        return "decision/\(connection.rawValue)\n\(endpoint.baseURL.absoluteString)\(account)"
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
        try key(account: "\(provider.rawValue)\n\(endpoint.baseURL.absoluteString)")
    }

    func key(account: String) throws -> String? {
        var query = keyQuery(account: account)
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
        try setKey(key, account: "\(provider.rawValue)\n\(endpoint.baseURL.absoluteString)", label: "\(provider.title) · \(endpoint.host)")
    }

    func setKey(_ key: String?, account: String, label: String) throws {
        var query = keyQuery(account: account)
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try checkKeychain(status) }
            return
        }
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrLabel as String] = "Herdy AI Assistant · \(label)"
            try checkKeychain(SecItemAdd(query as CFDictionary, nil))
        } else {
            try checkKeychain(status)
        }
    }

    private func keyQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.herdy.app.assistant",
            kSecAttrAccount as String: "\(file.path)\n\(account)"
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
