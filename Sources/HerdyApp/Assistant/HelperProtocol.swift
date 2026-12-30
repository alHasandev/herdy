import Foundation
import CryptoKit
import Security

@objc(HerdyCredentialService)
protocol HerdyCredentialService {
    func perform(_ operation: String, account: String, value: Data?, label: String?,
                 reply: @escaping (Int32, Data?) -> Void)
}

struct HelperTicket: Codable {
    static let service = "dev.herdy.app.credentials"
    static let path = "Contents/CodeResources"
    let app: String
    let helper: String
    let signature: Data

    static func payload(app: String, helper: String) -> Data {
        Data("Herdy XPC v1\n\(app)\n\(helper)".utf8)
    }

    static func hash(_ bundle: URL) throws -> String {
        var code: SecStaticCode?
        var attributes: CFDictionary?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(bundle as CFURL, flags, &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &attributes) == errSecSuccess,
              let digest = (attributes as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              digest.count == 20 else { throw CocoaError(.fileReadCorruptFile) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func verified(bundle: URL, publicKey: Data) throws -> HelperTicket {
        let url = bundle.appendingPathComponent(path)
        let ticket = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        let helper = bundle.appendingPathComponent("Contents/XPCServices/\(service).xpc")
        guard key.isValidSignature(ticket.signature, for: payload(app: ticket.app, helper: ticket.helper)),
              try hash(bundle) == ticket.app, try hash(helper) == ticket.helper else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return ticket
    }
}
