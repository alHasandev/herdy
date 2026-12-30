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
