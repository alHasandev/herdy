import Foundation
import LocalAuthentication
import Security

final class Credentials: NSObject, HerdyCredentialService {
    func perform(_ operation: String, account: String, value: Data?, label: String?,
                 reply: @escaping (Int32, Data?) -> Void) {
        guard account.contains("/assistant.json\n"), account.utf8.count <= 16384 else {
            reply(errSecParam, nil)
            return
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.herdy.app.assistant",
            kSecAttrAccount as String: account
        ]
        switch operation {
        case "exists", "read":
            if operation == "exists" {
                let context = LAContext()
                context.interactionNotAllowed = true
                query[kSecUseAuthenticationContext as String] = context
                query[kSecReturnAttributes as String] = true
            } else {
                query[kSecReturnData as String] = true
            }
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            reply(status, operation == "read" && status == errSecSuccess ? result as? Data : nil)
        case "save":
            guard let value, !value.isEmpty, value.count <= 65536 else { reply(errSecParam, nil); return }
            let attributes = [kSecValueData as String: value]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                query[kSecAttrLabel as String] = "Herdy AI Assistant · " + (label ?? "AI")
                query[kSecValueData as String] = value
                status = SecItemAdd(query as CFDictionary, nil)
            }
            reply(status, nil)
        case "remove":
            reply(SecItemDelete(query as CFDictionary), nil)
        default:
            reply(errSecParam, nil)
        }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let key = Data(base64Encoded: signerPublicKey),
              let ticket = try? HelperTicket.verified(bundle: root, publicKey: key) else { return false }
        connection.setCodeSigningRequirement("identifier \"dev.herdy.app\" and cdhash H\"\(ticket.app)\"")
        connection.exportedInterface = NSXPCInterface(with: HerdyCredentialService.self)
        connection.exportedObject = Credentials()
        connection.resume()
        return true
    }
}

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
