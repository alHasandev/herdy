import Foundation
import XCTest
@testable import HerdyCore

final class VarlockSecretTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { root.appendingPathComponent(".env.local") }
    private var cli: URL { root.appendingPathComponent("node_modules/.bin/varlock") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# @sensitive @required\nHERDY_TEST_KEY=\n".utf8).write(to: root.appendingPathComponent(".env.schema"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func integration(enabled: Bool = true) -> Varlock {
        Varlock(site: DetectedSite(id: "sample", name: "sample", domain: "sample.test", path: root.path,
                                   runtime: .rust, documentRoot: ".", command: "true",
                                   varlockSecrets: enabled, varlockEnabled: true))
    }

    private func installStub() throws {
        let stub = """
        #!/bin/sh
        if [ "$1" = load ]; then
          echo '{"config":{"HERDY_TEST_KEY":{"isSensitive":true},"PUBLIC":{"isSensitive":false}}}'
          exit 0
        fi
        [ "$(cat)" = 'synthetic-only' ] || exit 1
        case "$*" in *synthetic-only*) exit 1;; esac
        if [ "$1" = encrypt ]; then echo synthetic-only; exit 0; fi
        [ "$1" = keychain ] && [ "$2" = set ] && [ "$3" = HERDY_TEST_KEY ] || exit 1
        [ "$4" = --service ] && [ "$5" = varlock ] && [ "$6" = --account ] || exit 1
        echo "$7" > account
        echo 'Ref: keychain(service="varlock", account="'"$7"'")'
        """
        try Data(stub.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    }

    func testKeychainReferenceAndProjectOptIn() throws {
        try installStub()
        let app = integration()
        let report = app.validate()
        XCTAssertEqual(report.sensitiveKeys, ["HERDY_TEST_KEY"])
        func add(_ integration: Varlock, key: String = "HERDY_TEST_KEY") throws {
            try integration.addSecret(key: key, value: "synthetic-only", storage: .keychain, report: report)
        }
        XCTAssertThrowsError(try add(integration(enabled: false)))
        XCTAssertThrowsError(try add(app, key: "PUBLIC"))
        XCTAssertThrowsError(try add(app, key: "BAD\nOTHER"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("KEEP=1".utf8).write(to: file)
        try add(app)
        let account = try String(contentsOf: root.appendingPathComponent("account"), encoding: .utf8).trimmingCharacters(in: .newlines)
        let expected = "KEEP=1\nHERDY_TEST_KEY=keychain(service=\"varlock\", account=\"\(account)\")\n"
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
        XCTAssertThrowsError(try add(app))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
    }

    func testRejectsPlaintextOutputAndSymlinks() throws {
        try installStub()
        let app = integration()
        let report = app.validate()
        XCTAssertThrowsError(try app.addSecret(key: "HERDY_TEST_KEY", value: "synthetic-only", storage: .encrypted, report: report))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let other = root.appendingPathComponent("other")
        try Data().write(to: other)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        XCTAssertThrowsError(try app.addSecret(key: "HERDY_TEST_KEY", value: "synthetic-only", storage: .keychain, report: report))
        XCTAssertEqual(try Data(contentsOf: other), Data())
    }

    func testRealEncryptionRoundTrip() throws {
        guard let real = ProcessInfo.processInfo.environment["HERDY_TEST_VARLOCK"] else {
            throw XCTSkip("Requires Varlock CLI")
        }
        let wrapper = """
        #!/bin/sh
        export HOME="$PWD" _VARLOCK_FORCE_FILE_ENCRYPTION_FALLBACK=1
        exec "$HERDY_TEST_VARLOCK" "$@"
        """
        try Data(wrapper.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: real))
        let app = integration()
        let report = app.validate()
        XCTAssertFalse(report.valid)
        try app.addSecret(key: "HERDY_TEST_KEY", value: "synthetic-only", storage: .encrypted, report: report)
        let content = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(content.hasPrefix("HERDY_TEST_KEY=varlock(\"local:"))
        XCTAssertFalse(content.contains("synthetic-only"))
        XCTAssertTrue(app.validate().valid)
    }
}
