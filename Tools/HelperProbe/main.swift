import Foundation
import Security

let args = CommandLine.arguments
let account = "/tmp/herdy-test/assistant.json\nprobe-" + args[2]
let fixture = Data("non-secret-test".utf8)
do {
    guard let helper = CredentialHelper.bundled else { exit(2) }
    if args[1] == "deny" {
        // Bypass the client check to test the server's caller requirement independently.
        let connection = NSXPCConnection(serviceName: HelperTicket.service)
        connection.remoteObjectInterface = NSXPCInterface(with: HerdyCredentialService.self)
        connection.resume()
        var replied = false
        var rejected = false
        let proxy = connection.synchronousRemoteObjectProxyWithErrorHandler { _ in rejected = true } as! HerdyCredentialService
        proxy.perform("exists", account: account, value: nil, label: nil) { _, _ in replied = true }
        connection.invalidate()
        exit(rejected && !replied ? 0 : 3)
    }
    if args[1] == "create" {
        guard try helper.call("exists", account: account).0 == errSecItemNotFound else { exit(4) }
        let status = try helper.call("save", account: account, value: fixture, label: "Disposable integration test").0; guard status == errSecSuccess else { print("Save failed",status); exit(5) }
    }
    let credentials = HelperCredentials(invoke: helper.call)
    let result = try credentials.call("read", account: account)
    guard try helper.call("exists", account: account).0 == errSecItemNotFound else { exit(9) }
    guard try credentials.call("exists", account: account).0 == errSecSuccess else { exit(10) }
    guard result.0 == errSecSuccess, result.1 == fixture else { exit(6) }
    if args[1] == "remove" {
        guard try credentials.call("remove", account: account).0 == errSecSuccess else { exit(7) }
        guard try credentials.call("exists", account: account).0 == errSecItemNotFound else { exit(11) }
    }
    print("XPC \(args[1]) passed")
} catch { print(error); exit(8) }
