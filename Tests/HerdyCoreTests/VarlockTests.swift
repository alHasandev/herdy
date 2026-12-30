import Foundation
import XCTest
@testable import HerdyCore

final class VarlockTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("node_modules/.bin"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func site(_ enabled: Bool) -> DetectedSite {
        DetectedSite(id: "demo", name: "demo", domain: "demo.test", path: root.path,
                     runtime: .rust, documentRoot: ".", command: "echo \"$DEMO_VALUE:$HOST\" > marker",
                     varlockEnabled: enabled)
    }

    private func run(_ enabled: Bool) throws -> ProcessState {
        let supervisor = ProcessSupervisor(paths: HerdyPaths(rootDir: root.appendingPathComponent("herdy")))
        let started = try supervisor.start(site: site(enabled))
        XCTAssertTrue(started)
        let deadline = Date().addingTimeInterval(6)
        while supervisor.state(for: "demo").isRunning && Date() < deadline { usleep(20_000) }
        return supervisor.state(for: "demo")
    }

    func testFragmentedDiagnosticsExcludeValuesAndChildErrors() {
        let diagnostics = VarlockStartupDiagnostics()
        let block = """
        🚨 Configuration is currently invalid
        🛑 DEMO_NUM*
           └ undefined < coerced from "private-value"
           - Unable to coerce string to number
        ❌ SITE_URL*
           - Invalid URL
        💥 [varlock] Invalid env vars: DEMO_NUM, SITE_URL 💥
        """
        for byte in block.utf8 { diagnostics.receive(Data([byte])) }
        diagnostics.receive(Data())
        XCTAssertEqual(diagnostics.failure(), "Varlock validation failed\nDEMO_NUM — Expected number\nSITE_URL — Expected a valid URL")
        let child = VarlockStartupDiagnostics()
        child.receive(Data("Server exited unexpectedly\n".utf8))
        XCTAssertNil(child.failure())
    }

    func testLocalOptInAndMissingSchema() throws {
        var config = HerdyConfig()
        func detect(_ name: String) -> DetectedSite {
            ProjectDetector.detectProject(name: name, path: root.path, config: config, installedPHPs: [], assignedPort: 5000)
        }
        XCTAssertFalse(detect("demo").varlockEnabled)
        config.siteOverrides["demo", default: SiteOverride()].varlockSecrets = true
        XCTAssertFalse(detect("demo").varlockSecrets)
        config.siteOverrides["demo", default: SiteOverride()].varlockEnabled = true
        config = try JSONDecoder().decode(HerdyConfig.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(detect("demo").varlockEnabled)
        XCTAssertTrue(detect("demo").varlockSecrets)
        XCTAssertFalse(detect("other").varlockSecrets)
        XCTAssertFalse(detect("other").varlockEnabled)
        XCTAssertThrowsError(try run(true))
        XCTAssertEqual(try run(false), .stopped)
    }

    func testValidationAndLaunch() throws {
        let cli = root.appendingPathComponent("node_modules/.bin/varlock")
        if let real = ProcessInfo.processInfo.environment["HERDY_TEST_VARLOCK"] {
            try FileManager.default.createSymbolicLink(atPath: cli.path, withDestinationPath: real)
        } else {
            let script = """
            #!/bin/sh
            if grep -q DEMO_VALUE=ok .env.schema; then
                if [ "$1" = load ]; then echo '{"config":{"DEMO_VALUE":{"value":"hidden"},"HOST":{}}}'; exit 0; fi
                [ "$1" = run ] || exit 2
                shift 5
                export DEMO_VALUE=ok
                exec "$@"
            fi
            if [ "$1" = run ]; then
                echo 'Configuration is currently invalid
            ❓ DEMO_VALUE*
               - Value is required but is currently empty
            [varlock] Invalid env vars: DEMO_VALUE' >&2
                exit 1
            fi
            echo '{"config":{"DEMO_VALUE":{}},"errors":{"configItems":{"DEMO_VALUE":"hidden"}}}'
            exit 1
            """
            try script.write(to: cli, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        }
        let integration = Varlock(site: site(true))
        let marker = root.appendingPathComponent("marker")
        try "# @required\nDEMO_VALUE=\n".write(to: integration.schema, atomically: true, encoding: .utf8)
        XCTAssertNil(integration.issue)
        let failed = integration.validate()
        XCTAssertFalse(failed.valid)
        XCTAssertEqual(failed.invalid, ["DEMO_VALUE"])
        let startup = try run(true)
        XCTAssertEqual(startup, .failed("Varlock validation failed\nDEMO_VALUE — Required value missing"))
        let snapshot = VarlockDiagnosis.snapshot(integration, state: startup)
        XCTAssertEqual(snapshot.source, .startup)
        XCTAssertEqual(snapshot.issues.first?.reason, .missing)
        let unsafe = VarlockDiagnosis.snapshot(integration, state: .failed("Varlock validation failed\nBAD=secret — Invalid value\nOTHER — raw secret"))
        XCTAssertTrue(unsafe.issues.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try "DEMO_VALUE=ok\nHOST=other\n".write(to: integration.schema, atomically: true, encoding: .utf8)
        let passed = integration.validate()
        XCTAssertTrue(passed.valid)
        XCTAssertTrue(VarlockDiagnosis.validation(passed).issues.isEmpty)
        XCTAssertEqual(passed.keys, ["DEMO_VALUE", "HOST"])
        XCTAssertEqual(try run(true), .stopped)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "ok:127.0.0.1\n")
    }
}
