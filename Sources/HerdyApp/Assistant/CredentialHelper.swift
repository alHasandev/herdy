import Foundation
import Security

struct CredentialHelper {
    let publicKey: String
    static var bundled: Self? {
        (Bundle.main.object(forInfoDictionaryKey: "HerdyHelperSigner") as? String).map(Self.init)
    }

    func verify(_ bundle: URL) throws -> HelperTicket {
        guard let key = Data(base64Encoded: publicKey),
              let ticket = try? HelperTicket.verified(bundle: bundle, publicKey: key) else {
            throw Failure.invalidBuild
        }
        return ticket
    }

    enum Failure: LocalizedError {
        case invalidBuild, unavailable
        var errorDescription: String? {
            switch self {
            case .invalidBuild: return "Herdy could not verify the credential helper or this build."
            case .unavailable: return "The Herdy credential helper did not respond. Reopen Herdy and try again."
            }
        }
    }

    func call(_ operation: String, account: String, value: Data? = nil, label: String? = nil) throws -> (OSStatus, Data?) {
        let ticket = try verify(Bundle.main.bundleURL)
        let connection = NSXPCConnection(serviceName: HelperTicket.service)
        connection.setCodeSigningRequirement("identifier \"\(HelperTicket.service)\" and cdhash H\"\(ticket.helper)\"")
        connection.remoteObjectInterface = NSXPCInterface(with: HerdyCredentialService.self)
        connection.resume()
        defer { connection.invalidate() }
        // The synchronous proxy delivers its reply before returning to the caller.
        var result: (OSStatus, Data?)?
        guard let proxy = connection.synchronousRemoteObjectProxyWithErrorHandler({ _ in }) as? HerdyCredentialService else {
            throw Failure.unavailable
        }
        proxy.perform(operation, account: account, value: value, label: label) { result = ($0, $1) }
        guard let result else { throw Failure.unavailable }
        return result
    }
}

/// Keep the signed XPC executable stable. Only the account namespace changes.
/// The helper creates the replacement item with its own default Keychain ACL.
struct HelperCredentials {
    typealias Result = (OSStatus, Data?)
    let invoke: (String, String, Data?, String?) throws -> Result

    func call(_ operation: String, account: String, value: Data? = nil, label: String? = nil) throws -> Result {
        let current = "herdy-xpc-v1:" + account
        guard current.utf8.count <= 16384 else { return (errSecParam, nil) }

        if operation == "remove" {
            // A failed removal must not make an obsolete credential visible again.
            let legacy = try invoke("remove", account, nil, nil).0
            guard legacy == errSecSuccess || legacy == errSecItemNotFound else { return (legacy, nil) }
            return try invoke("remove", current, nil, nil)
        }
        if operation == "save" {
            guard let value else { return (errSecParam, nil) }
            let saved = try invoke("save", current, value, label)
            guard saved.0 == errSecSuccess else { return saved }
            return try verify(current, expected: value)
        }
        guard operation == "read" || operation == "exists" else { return (errSecParam, nil) }
        let result = try invoke(operation, current, nil, nil)
        guard result.0 == errSecItemNotFound else { return result }
        let legacy = try invoke(operation, account, nil, nil)
        guard operation == "read", legacy.0 == errSecSuccess else { return legacy }
        guard let data = legacy.1, !data.isEmpty, String(data: data, encoding: .utf8) != nil else {
            return (errSecDecode, nil)
        }
        // Another instance may have saved a newer key while the OS dialog was open.
        let latest = try invoke("read", current, nil, nil)
        guard latest.0 == errSecItemNotFound else { return latest }
        let saved = try invoke("save", current, data, label ?? "AI")
        guard saved.0 == errSecSuccess else { return saved }
        let verified = try verify(current, expected: data)
        guard verified.0 == errSecSuccess else { return verified }
        // A cleanup error must not cause a second interactive read of the old item.
        // Explicit removal also clears any surviving legacy entry.
        _ = try? invoke("remove", account, nil, nil)
        return verified
    }

    private func verify(_ account: String, expected: Data) throws -> Result {
        let check = try invoke("read", account, nil, nil)
        guard check.0 == errSecSuccess else { return (check.0 == errSecItemNotFound ? errSecDecode : check.0, nil) }
        guard check.1 == expected else { return (errSecDecode, nil) }
        return check
    }
}
