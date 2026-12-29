import XCTest

@testable import HerdyCore

final class NativeQuickConfigTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }
    private func write(_ name: String, _ contents: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }
    func testBoundaries() {
        for scores in [[], [84], [95, 85], [86, 96, 10]] {
            XCTAssertTrue(CandidateRanker.needsAI(scores))
        }
        for scores in [[85], [95, 84], [10, 100, 85]] {
            XCTAssertFalse(CandidateRanker.needsAI(scores))
        }
    }
    func testValidationAndContext() throws {
        try write(".env", "SECRET=private-value")
        try write("README.md", "npm run dev; never-send-private")
        try write("package.json", #"{"scripts":{"dev":"do not send script body","token":"secret"}}"#)
        try write("Cargo.toml", "[package]\nname='core'\n[features]\ndev=[]")
        try write("src/bin/api.rs", "")
        let context = ProjectScanner.scan(root.path).context
        for value in ["private", "token", "script body", root.path] {
            XCTAssertFalse(context.contains(value))
        }
        XCTAssertTrue(context.contains("api"))
        XCTAssertNil(
            CommandValidator.issue(
                command: "cargo run --bin api --features dev", port: 8080, path: root.path))
        for cmd in [
            "cargo run --bin other", "cargo run --bin api --features missing", "npm run dev; exit",
            "npm run $(id)", "cd .. && cargo run",
        ] {
            XCTAssertNotNil(CommandValidator.issue(command: cmd, port: nil, path: root.path))
        }
        XCTAssertNotNil(CommandValidator.issue(command: "npm run dev", port: 65536, path: root.path))
        XCTAssertThrowsError(try QuickSuggestion.decode("not JSON"))
        XCTAssertEqual(
            try QuickSuggestion.decode(#"{"command":"npm run dev","reason":"dev script"}"#).command,
            "npm run dev")
    }

    func testMailpitAvoidsConflictingPortsAndRejectsExplicitCollision() throws {
        let site = DetectedSite(
            id: "demo", name: "demo", domain: "demo.test", path: root.path,
            runtime: .rust, documentRoot: ".", port: 1025)
        let chosen = try NativeStack.mailPorts(for: site)
        XCTAssertNotEqual(chosen.smtp, 1025)
        XCTAssertNotEqual(chosen.smtp, chosen.ui)
        let conflict = DetectedSite(
            id: "demo", name: "demo", domain: "demo.test", path: root.path,
            runtime: .rust, documentRoot: ".", port: 1025, env: ["MAIL_PORT": "1025"])
        XCTAssertThrowsError(try NativeStack.mailPorts(for: conflict))
    }

    func testGenericPairOverridesAndProxy() throws {
        try write("ui/nsh.json", #"{"name":"Sample App","id":"org.example.other"}"#)
        try write("api/Cargo.toml", "[package]\nname = \"demo\"\n[dependencies]\npostgres=\"1\"")
        try write("apps/second/nsh.json", #"{"name":"Other"}"#)
        XCTAssertNil(NativeProfile.discover(root.path))
        try write(
            "herdy.toml",
            "profile='nsh-rust'\nclient_dir='ui'\nserver_dir='api'\napi_prefix='/v1/'\nweb_mode='static-proxy'\ndatabase='shared-postgres'\n"
        )
        let scan = ProjectScanner.scan(root.path)
        XCTAssertEqual(scan.candidates.first?.command, NativeProfile.command)
        XCTAssertEqual(scan.native?.package, "demo")
        let site = ProjectDetector.detectProject(
            name: "demo", path: root.path, config: HerdyConfig(), installedPHPs: [], assignedPort: 8901)
        XCTAssertEqual(site.nativeProfile, scan.native)
        let caddy = CaddyManager.generateCaddyfile(
            config: HerdyConfig(), sites: [site], phpManager: PHPManager(paths: HerdyPaths(rootDir: root))
        )
        XCTAssertTrue(caddy.contains("handle /v1/*"))
        XCTAssertTrue(caddy.contains("dist/web/Sample App"))
        let args = try NativeStack.arguments(site, paths: HerdyPaths(rootDir: root))
        XCTAssertFalse(args[1].contains("docker compose"))
        try run(["-n", "-c", args[1]])
        var config = HerdyConfig()
        config.siteOverrides["demo"] = SiteOverride(command: "custom")
        XCTAssertNil(
            ProjectDetector.detectProject(
                name: "demo", path: root.path, config: config, installedPHPs: [], assignedPort: 8901
            ).nativeProfile)
    }

    @discardableResult private func run(_ arguments: [String], expected: Int32 = 0) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = arguments
        p.currentDirectoryURL = root
        p.environment = ["PATH": NativeStack.search.joined(separator: ":"), "HOME": root.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(p.terminationStatus, expected, output)
        return output
    }

    func testRecoveryBudget() throws {
        let script =
            NativeStack.recovery
            + "\nsleep() { :; }\nfail() { echo attempt; return 1; }\nrecover Worker fail\n"
        let output = try run(["-fc", script])
        XCTAssertEqual(output.components(separatedBy: "attempt").count, 5)
        XCTAssertTrue(output.contains("[Degraded]"))
    }

    func testIsolatedPostgres() throws {
        guard ProcessInfo.processInfo.environment["HERDY_TEST_POSTGRES"] == "1" else {
            throw XCTSkip("Opt in with HERDY_TEST_POSTGRES=1")
        }
        let paths = HerdyPaths(rootDir: root)
        let db = root.appendingPathComponent("native-postgres").path
        let key = NativeDatabase.key(root.path)
        defer { _ = try? run(["-fc", "pg_ctl -D \"$1/data\" -m fast -w stop", "stop", db]) }
        @discardableResult func prepare(
            _ id: String, _ revision: String, _ query: String, _ code: Int32 = 0
        ) throws -> String {
            try run(
                [
                    "-fc", NativeStack.prelude + "\n" + NativeDatabase.prepare + "\n" + query,
                    "test", db, id, root.path + "/old", "start", revision,
                ], expected: code)
        }
        try write("ui/nsh.json", #"{"name":"Demo"}"#)
        try write("api/Cargo.toml", "[package]\nname='demo'")
        try write("api/src/main.rs", #"c.batch_execute(include_str!("../schema.sql"))"#)
        try write("api/schema.sql", "CREATE TABLE demo(id int)")
        let profile = try XCTUnwrap(NativeProfile.discover(root.path))
        let first = String(repeating: "a", count: 20)
        let next = try NativeDatabase.fingerprint(NativeDatabase.schema(root.path, profile))
        try prepare(
            key, first,
            #"psql "$DATABASE_URL" -c "CREATE TABLE demo (id int); INSERT INTO demo VALUES (1)"; printf %s "$revision" > "$project/reviewed""#
        )
        try prepare("bbbb", first, #"psql "$DATABASE_URL" -c "CREATE TABLE demo (id int)""#)
        try prepare(key, next, "exit 42", 1)
        XCTAssertEqual(NativeDatabase.pending(paths, root.path), next)
        try write("api/schema.sql", "ALTER TABLE demo ADD COLUMN version int")
        XCTAssertThrowsError(try NativeDatabase.approve(paths, root.path, revision: next))
        try write("api/schema.sql", "CREATE TABLE demo(id int)")
        try NativeDatabase.approve(paths, root.path, revision: next)
        XCTAssertTrue(
            try prepare(key, next, #"psql "$DATABASE_URL" -At -c "SELECT count(*) FROM demo""#).contains(
                "1"))
    }

    func testLegacyImportPreservesSource() throws {
        guard ProcessInfo.processInfo.environment["HERDY_TEST_POSTGRES"] == "1" else {
            throw XCTSkip("Requires temporary PostgreSQL instances")
        }
        let data = root.appendingPathComponent("old/data").path
        let db = root.appendingPathComponent("native-postgres").path
        try run([
            "-fc",
            #"""
            set -e
            export LC_ALL=C
            initdb -D "$1" --auth-local=trust --auth-host=reject -U herdy --locale=C >/dev/null
            socket=$(mktemp -d /tmp/herdy-old.XXXXXXXX)
            pg_ctl -D "$1" -l old.log -o "-h '' -k $socket" -w start
            trap 'pg_ctl -D "$1" -m fast -w stop' EXIT
            psql -X -h "$socket" -p 5432 -U herdy -d postgres -v ON_ERROR_STOP=1 -c 'CREATE TABLE demo(id serial); INSERT INTO demo DEFAULT VALUES'
            """#, "old", data,
        ])
        defer { _ = try? run(["-fc", "pg_ctl -D \"$1/data\" -m fast -w stop", "stop", db]) }
        let script = NativeStack.prelude + "\n" + NativeDatabase.prepare
        let output = try run(["-fc", script, "import", db, "abcd", root.path + "/old", "import", ""])
        XCTAssertTrue(output.contains("Import verified"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: data + "/PG_VERSION"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: db + "/projects/abcd/database"))
    }

    func testNativeStackWithDisposableCopies() throws {
        guard let fixtures = ProcessInfo.processInfo.environment["HERDY_NATIVE_FIXTURES"],
            fixtures.hasPrefix("/private/tmp/herdy-native.")
        else {
            throw XCTSkip("Requires sanitized development fixtures and local toolchains")
        }
        let paths = HerdyPaths(rootDir: root)
        let supervisor = ProcessSupervisor(paths: paths)
        let db = root.appendingPathComponent("native-postgres").path
        let mailpit = ProcessInfo.processInfo.environment["HERDY_TEST_MAILPIT_BIN"] ?? "/opt/homebrew/bin"
        let proxy = Process()
        defer {
            if proxy.isRunning {
                proxy.terminate()
                proxy.waitUntilExit()
            }
            supervisor.stopAll()
            if FileManager.default.fileExists(atPath: db + "/data/postmaster.pid") {
                _ = try? run(["-fc", "pg_ctl -D \"$1/data\" -m fast -w stop", "stop", db])
            }
        }
        supervisor.onLog = { entry in print(entry.source, entry.message.prefix(400)) }
        var config = HerdyConfig()
        let secret = "base64:" + Data(repeating: 45, count: 32).base64EncodedString()
        config.siteOverrides["first"] = SiteOverride(
            domain: "lms.test", env: ["LOCAL_PILOT_PORT": "18871"])
        config.siteOverrides["second"] = SiteOverride(
            https: false,
            env: [
                "MAIL_PORT": "18872", "HERDY_MAIL_UI_PORT": "18873",
                "APP_KEY": secret, "PII_ENCRYPTION_KEY": secret, "CARGO_NET_OFFLINE": "true",
                "OTEL_SDK_DISABLED": "true",
            ])
        let first = ProjectDetector.detectProject(
            name: "first", path: fixtures + "/one", config: config, installedPHPs: [], assignedPort: 18871
        )
        let second = ProjectDetector.detectProject(
            name: "second", path: fixtures + "/two", config: config, installedPHPs: [],
            assignedPort: 18874)
        XCTAssertEqual(first.nativeProfile?.embedded, true)
        XCTAssertEqual(first.nativeProfile?.laravel, false)
        XCTAssertEqual(second.nativeProfile?.worker, true)
        XCTAssertEqual(second.nativeProfile?.workerOptions, ["--queue=mail,default", "--concurrency=2"])
        XCTAssertEqual(second.nativeProfile?.scheduler, true)
        XCTAssertEqual(first.port, 18871)
        let file = CaddyManager.generateExposeCaddyfile(
            site: second, port: 18875, config: config, phpManager: PHPManager(paths: paths))
        try write("Caddyfile", file)
        proxy.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/caddy")
        proxy.arguments = ["run", "--config", root.appendingPathComponent("Caddyfile").path]
        proxy.environment = ["HOME": root.path, "PATH": NativeStack.search.joined(separator: ":")]
        try proxy.run()
        XCTAssertTrue(try supervisor.start(site: first, extraPathDirs: [mailpit]))
        XCTAssertTrue(try supervisor.start(site: second, extraPathDirs: [mailpit]))
        func ready(_ port: Int, _ path: String) -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = [
                "-sf", "--max-time", "2", "-o", "/dev/null", "http://127.0.0.1:\(port)" + path,
            ]
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch { return false }
        }
        for _ in 0..<150 {
            if ready(18871, "/") && ready(18875, "/api/v1/health") && ready(18873, "/") { break }
            if !supervisor.state(for: first.id).isRunning || !supervisor.state(for: second.id).isRunning {
                break
            }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(ready(18871, "/"))
        XCTAssertTrue(ready(18875, "/"))
        XCTAssertTrue(ready(18875, "/nested/route"))
        XCTAssertTrue(ready(18875, "/api/v1/health"))
        XCTAssertTrue(ready(18873, "/"))
        if ready(18873, "/") {
            try run([
                "-fc",
                #"""
                set -e
                printf 'Subject: Herdy smoke test\r\n\r\nLocal test only.\r\n' | curl -fsS --max-time 5 --url smtp://127.0.0.1:18872 --mail-from test@example.invalid --mail-rcpt guest@example.invalid --upload-file -
                curl -fsS --max-time 5 http://127.0.0.1:18873/api/v1/messages | grep -q 'Herdy smoke test'
                """#,
            ])
        }
        try supervisor.stop(siteId: second.id)
        XCTAssertTrue(ready(18871, "/"))
        try supervisor.stop(siteId: first.id)
        XCTAssertTrue(try supervisor.start(site: first, extraPathDirs: [mailpit]))
        for _ in 0..<90 {
            if ready(18871, "/") { break }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(ready(18871, "/"))
    }
}
