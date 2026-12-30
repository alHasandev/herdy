import CryptoKit
import Foundation
import Security

typealias SigningKey = Curve25519.Signing.PrivateKey
enum Failure: Error {
    case keychain(OSStatus), invalidSignature, commandFailed(String), changedHelper
}

let arguments = CommandLine.arguments
let testing = arguments[1] == "--test"
let directory = URL(fileURLWithPath: arguments[2])
let marker = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/HerdyBuild/helper.json")
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "dev.herdy.build.approval",
    kSecAttrAccount as String: "release-v1"
]

func loadKey() throws -> SigningKey {
    if testing || arguments[1] == "--init" { return SigningKey() }
    var request = query
    request[kSecReturnData as String] = true
    var raw: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &raw)
    guard status == errSecSuccess, let data = raw as? Data else { throw Failure.keychain(status) }
    return try SigningKey(rawRepresentation: data)
}

func store(_ key: SigningKey) throws {
    // No application is implicitly trusted to retrieve the publisher's private key.
    let label = "Herdy local build signing key" as CFString
    var access: SecAccess?
    let status = SecAccessCreate(label, [] as CFArray, &access)
    guard status == errSecSuccess, let access else { throw Failure.keychain(status) }
    var item = query
    item[kSecAttrAccess as String] = access
    item[kSecAttrLabel as String] = label
    item[kSecValueData as String] = key.rawRepresentation
    let result = SecItemAdd(item as CFDictionary, nil)
    guard result == errSecSuccess else { throw Failure.keychain(result) }
}

func run(_ executable: String, _ args: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure.commandFailed(executable) }
}

func sign(_ app: URL, key: SigningKey, publicKey: String) throws -> String {
    let service = HelperTicket.service
    let xpc = app.appendingPathComponent("Contents/XPCServices/\(service).xpc")
    let mac = xpc.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
    let info: [String: Any] = [
        "CFBundleIdentifier": service, "CFBundleExecutable": "HerdyCredentials",
        "CFBundleName": "Herdy Credentials", "CFBundlePackageType": "XPC!",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
        "XPCService": ["ServiceType": "Application", "RunLoopType": "dispatch_main", "JoinExistingSession": true]
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: xpc.appendingPathComponent("Contents/Info.plist"))
    try FileManager.default.copyItem(at: directory.appendingPathComponent("HerdyCredentials"),
                                     to: mac.appendingPathComponent("HerdyCredentials"))
    try run("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", xpc.path])
    let helper = try HelperTicket.hash(xpc)
    if !testing && arguments[1] != "--init" {
        let prior = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: marker))
        guard prior["key"] == publicKey, prior["helper"] == helper else { throw Failure.changedHelper }
    }
    try run("/usr/bin/plutil", ["-insert", "HerdyHelperSigner", "-string", publicKey, app.appendingPathComponent("Contents/Info.plist").path])
    try run("/usr/bin/codesign", ["--force", "--options", "runtime", "--sign", "-", app.path])
    let hash = try HelperTicket.hash(app)
    let signature = try key.signature(for: HelperTicket.payload(app: hash, helper: helper))
    let approval = HelperTicket(app: hash, helper: helper, signature: signature)
    try JSONEncoder().encode(approval).write(to: app.appendingPathComponent(HelperTicket.path))
    _ = try HelperTicket.verified(bundle: app, publicKey: key.publicKey.rawRepresentation)
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    print("Herdy \(hash) / helper \(helper)")
    return helper
}

do {
    let key = try loadKey()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    let source = directory.appendingPathComponent("Publisher.swift")
    try "let signerPublicKey = \"\(publicKey)\"\n".write(to: source, atomically: true, encoding: .utf8)
    func compileHelper() throws {
        try run("/usr/bin/swiftc", ["-O", "-whole-module-optimization", "-module-name", "HerdyCredentials",
        "-target", "\(arguments[3])-apple-macos14.0", "Sources/HerdyApp/Assistant/HelperProtocol.swift",
        "Tools/KeychainHelper/main.swift", source.path, "-o", directory.appendingPathComponent("HerdyCredentials").path])
    }
    try compileHelper()
    var hashes = Set<String>()
    for app in arguments.dropFirst(4) {
        if testing && !hashes.isEmpty { try compileHelper() }
        hashes.insert(try sign(URL(fileURLWithPath: app), key: key, publicKey: publicKey))
    }
    guard hashes.count == 1, let hash = hashes.first else { throw Failure.changedHelper }
    if arguments[1] == "--init" {
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try store(key)
        try JSONEncoder().encode(["key":publicKey, "helper":hash]).write(to: marker, options: .atomic)
    }
} catch {
    fputs("Herdy build approval failed: \(error)\n", stderr)
    exit(1)
}
