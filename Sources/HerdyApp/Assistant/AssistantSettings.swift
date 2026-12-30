import Foundation
import HerdyCore
import LocalAuthentication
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

@MainActor
final class AssistantSettingsStore {
    typealias KeychainRead = (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus

    let file: URL
    private let useDataProtection: Bool
    private let helper: HelperCredentials?
    private let readKeychain: KeychainRead
    private let updateKeychain: (CFDictionary, CFDictionary) -> OSStatus
    private let addKeychain: KeychainRead
    private let deleteKeychain: (CFDictionary) -> OSStatus
    private var cachedKeys: [String: String] = [:]

    private var pendingReads = Set<String>()

    init(
        file: URL,
        useDataProtection: Bool = Bundle.main.object(forInfoDictionaryKey: "HerdyUsesDataProtectionKeychain") as? Bool == true,
        helper: CredentialHelper? = nil,
        updateKeychain: @escaping (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
        addKeychain: @escaping KeychainRead = SecItemAdd,
        deleteKeychain: @escaping (CFDictionary) -> OSStatus = SecItemDelete,
        readKeychain: @escaping KeychainRead = SecItemCopyMatching
    ) {
        self.file = file
        self.helper = useDataProtection ? nil : helper.map { HelperCredentials(invoke: $0.call) }
        self.useDataProtection = useDataProtection
        self.updateKeychain = updateKeychain
        self.addKeychain = addKeychain
        self.deleteKeychain = deleteKeychain
        self.readKeychain = readKeychain
    }

    func load() throws -> AssistantSettings {
        guard FileManager.default.fileExists(atPath: file.path) else { return AssistantSettings() }
        return try JSONDecoder().decode(AssistantSettings.self, from: Data(contentsOf: file))
    }

    func save(_ settings: AssistantSettings) throws {
        let data = try JSONEncoder().encode(settings)
        try data.write(to: file, options: .atomic)
    }

    func hasKey(for provider: AssistantProvider, endpoint: AssistantEndpoint) throws -> Bool {
        try hasKey(account: credentialAccount(for: provider, endpoint: endpoint))
    }

    func hasKey(account: String) throws -> Bool {
        if cachedKeys[account] != nil { return true }
        if let helper {
            let (status, _) = try helper.call("exists", account: itemAccount(account))
            if status == errSecItemNotFound { return false }
            try checkKeychain(status)
            return true
        }
        if try containsKey(matching: keyQuery(account: account, dataProtection: useDataProtection)) { return true }
        return useDataProtection ? try containsKey(matching: keyQuery(account: account)) : false
    }

    private func containsKey(matching attributes: [String: Any]) throws -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = attributes
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = readKeychain(query as CFDictionary, &item)
        if status == errSecItemNotFound { return false }
        try checkKeychain(status)
        return true
    }

    func cachedKey(for provider: AssistantProvider, endpoint: AssistantEndpoint) -> String? {
        cachedKeys[credentialAccount(for: provider, endpoint: endpoint)]
    }

    func key(for provider: AssistantProvider, endpoint: AssistantEndpoint, migrate: Bool = true) throws -> String? {
        try key(
            account: credentialAccount(for: provider, endpoint: endpoint),
            migrationLabel: migrate ? "\(provider.title) · \(endpoint.host)" : nil)
    }

    func key(account: String, migrationLabel: String? = nil) throws -> String? {
        if let key = cachedKeys[account] { return key }
        // A modal Keychain dialog can reenter the main run loop before the cache is filled.
        guard pendingReads.insert(account).inserted else {
            throw KeychainError(status: errSecInteractionNotAllowed)
        }
        defer { pendingReads.remove(account) }
        if let helper {
            let (status, data) = try helper.call("read", account: itemAccount(account), label: migrationLabel)
            if status == errSecItemNotFound { return nil }
            try checkKeychain(status)
            guard let data, let key = String(data: data, encoding: .utf8) else {
                throw KeychainError(status: errSecDecode)
            }
            cachedKeys[account] = key
            return key
        }
        let key = try readKey(matching: keyQuery(account: account, dataProtection: useDataProtection))
        if let key {
            cachedKeys[account] = key
            return key
        }
        guard useDataProtection, let legacy = try readKey(matching: keyQuery(account: account)) else {
            return nil
        }
        if let migrationLabel {
            // Add only. Never overwrite a newer credential saved by another instance.
            try addKey(legacy, account: account, label: migrationLabel)
        }
        cachedKeys[account] = legacy
        return legacy
    }

    private func readKey(matching attributes: [String: Any]) throws -> String? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        var status: OSStatus
        if attributes[kSecUseDataProtectionKeychain as String] == nil {
            // Reuse an existing login Keychain authorization without showing UI.
            let context = LAContext()
            context.interactionNotAllowed = true
            var silent = query
            silent[kSecUseAuthenticationContext as String] = context
            status = readKeychain(silent as CFDictionary, &item)
            if status == errSecInteractionNotAllowed {
                item = nil
                status = readKeychain(query as CFDictionary, &item)
            }
        } else {
            status = readKeychain(query as CFDictionary, &item)
        }
        if status == errSecItemNotFound { return nil }
        try checkKeychain(status)
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return key
    }

    func setKey(_ key: String?, for provider: AssistantProvider, endpoint: AssistantEndpoint) throws {
        try setKey(key, account: credentialAccount(for: provider, endpoint: endpoint), label: "\(provider.title) · \(endpoint.host)")
    }

    func setKey(_ key: String?, account: String, label: String) throws {
        if let helper {
            let (status, _) = try helper.call(key == nil ? "remove" : "save", account: itemAccount(account),
                                              value: key.map { Data($0.utf8) }, label: label)
            if key != nil || status != errSecItemNotFound { try checkKeychain(status) }
            cachedKeys[account] = key
            return
        }
        let legacyQuery = keyQuery(account: account)
        let query = keyQuery(account: account, dataProtection: useDataProtection)
        guard let key else {
            // Remove the fallback first so a failed deletion cannot restore an old credential.
            if useDataProtection { try deleteKey(matching: legacyQuery) }
            try deleteKey(matching: query)
            cachedKeys.removeValue(forKey: account)
            return
        }
        let data = Data(key.utf8)
        let status = updateKeychain(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            try addKey(key, account: account, label: label)
        } else {
            try checkKeychain(status)
        }
        cachedKeys[account] = key
    }

    private func addKey(_ key: String, account: String, label: String) throws {
        let query = keyQuery(account: account, dataProtection: useDataProtection)
        let legacyQuery = keyQuery(account: account)
        let data = Data(key.utf8)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Herdy AI Assistant · \(label)"
        if useDataProtection { item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
        try checkKeychain(addKeychain(item as CFDictionary, nil))
        if useDataProtection {
            do {
                try deleteKey(matching: legacyQuery)
            } catch {
                try deleteKey(matching: query)
                throw error
            }
        }
    }

    private func credentialAccount(for provider: AssistantProvider, endpoint: AssistantEndpoint) -> String {
        "\(provider.rawValue)\n\(endpoint.baseURL.absoluteString)"
    }

    private func itemAccount(_ account: String) -> String { "\(file.path)\n\(account)" }

    private func keyQuery(account: String, dataProtection: Bool = false) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.herdy.app.assistant",
            kSecAttrAccount as String: itemAccount(account)
        ]
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        return query
    }

    private func deleteKey(matching query: [String: Any]) throws {
        let status = deleteKeychain(query as CFDictionary)
        if status != errSecItemNotFound { try checkKeychain(status) }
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
