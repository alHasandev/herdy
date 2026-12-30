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

extension NativeQuickConfigTests {
    func testQuickConfigManagersAndScriptPorts() throws {
        try write("package.json", #"{"scripts":{"dev":"vite --port=4321","start":"PORT=3277 node server.js"}}"#)
        for (marker, runner) in [("package-lock.json","npm"), ("yarn.lock","yarn"), ("pnpm-lock.yaml","pnpm"), ("bun.lockb","bun"), ("bun.lock","bun")] {
            try write(marker, "")
            let scan = ProjectScanner.scan(root.path)
            XCTAssertEqual(scan.candidates.first?.command, runner + " run dev")
            XCTAssertEqual(scan.candidates.first?.port, 4321)
            XCTAssertEqual(scan.candidates.last?.port, 3277)
            XCTAssertNil(CommandValidator.issue(command: runner + " run dev", port: 4321, path: root.path))
            try FileManager.default.removeItem(at: root.appendingPathComponent(marker))
        }
        try write("bun.lock", "")
        try write("package.json", #"{"packageManager":"yarn@4.0","scripts":{"dev":"vite","preview":"vite preview"}}"#)
        try write("vite.config.ts", "export default { server: { port: 5234 }, preview: { port: 4277 } }")
        let scan = ProjectScanner.scan(root.path)
        XCTAssertEqual(scan.candidates.first?.command, "yarn run dev")
        XCTAssertEqual(scan.candidates.first?.port, 5234)
        XCTAssertEqual(scan.candidates.last?.port, 4277)
    }

    func testBunEntryPortAndSummary() throws {
        try write("bun.lock", "")
        try write("package.json", #"{"scripts":{"dev":"NODE_ENV=development bun apps/api/src/index.ts"}}"#)
        try write("apps/api/src/index.ts", "// app.listen(1234)\napp.listen({ hostname: '127.0.0.1', port: 3000 }); // SENTINEL")
        let scan = ProjectScanner.scan(root.path)
        XCTAssertEqual(scan.candidates.first?.command, "bun run dev")
        XCTAssertEqual(scan.candidates.first?.port, 3000)
        XCTAssertTrue(scan.context.contains("bun run dev port 3000"))
        XCTAssertFalse(scan.context.contains("SENTINEL"))
        XCTAssertFalse(scan.context.contains("apps/api/src/index.ts"))
        XCTAssertNotNil(CommandValidator.issue(command: "npm run dev", port: 3000, path: root.path))
        XCTAssertNotNil(CommandValidator.issue(command: "bun run dev", port: 4237, path: root.path))
        try write("apps/api/src/index.ts", "Bun.serve({ port: 4567, fetch })")
        XCTAssertEqual(ProjectScanner.scan(root.path).candidates.first?.port, 4567)
    }

    func testNodePortFallbackAndUnknownPort() throws {
        try write("package.json", #"{"scripts":{"dev":"node server.js"}}"#)
        for (source, port) in [("app.listen(4000)", 4000), ("const PORT = 4040; app.listen(PORT)", 4040),
                               ("app.listen(process.env.PORT || 4041)", 4041), ("app.listen(90000)", nil),
                               ("app.listen(resolvePort())", nil)] {
            try write("server.js", source)
            XCTAssertEqual(ProjectScanner.scan(root.path).candidates.first?.port, port, source)
        }
    }
}

extension NativeQuickConfigTests {
    func testWebAPIScriptRoundTrip() throws {
        try write("package.json", #"{"scripts":{"dev":"NODE_ENV=development bun apps/api/src/index.ts","web":"cd apps/web && bun run vite"}}"#)
        try write("bun.lock", "")
        try write("apps/api/src/index.ts", "app.listen({hostname:'127.0.0.1', port:3000})")
        try write("apps/web/package.json", "{}")
        try write("apps/web/vite.config.ts", "export default {server:{port:5173,strictPort:true}}")
        try write("herdy.toml", "# preserve\n[env]\nLANG = 'en'\n[scripts]\nlint = 'bun run lint'\n")
        let scan = ProjectScanner.scan(root.path)
        let pair = try XCTUnwrap(scan.webAPI)
        XCTAssertEqual(pair.web, "bun run web")
        XCTAssertEqual(pair.api, "bun run dev")
        XCTAssertEqual(scan.candidates.first?.command, "herdy:run web-api")
        XCTAssertEqual(scan.candidates.first?.port, 5173)
        XCTAssertFalse(scan.hasWebAPIScript)
        let file = try SiteConfigFile(projectPath: root.path).saveWebAPI(pair)
        let text = try String(contentsOf: file.url, encoding: .utf8)
        XCTAssertTrue(text.contains("# preserve"))
        XCTAssertEqual(HerdyTomlParser.script("herdy:run lint", in: text)?.web, "bun run lint")
        XCTAssertNil(HerdyTomlParser.script("herdy:run lint; echo oops", in: text))
        XCTAssertThrowsError(try file.saveWebAPI(pair))
        let saved = ProjectScanner.scan(root.path)
        XCTAssertTrue(saved.hasWebAPIScript)
        XCTAssertEqual(saved.webAPI, pair)
        let site = ProjectDetector.detectProject(name: "demo", path: root.path, config: HerdyConfig(), installedPHPs: [], assignedPort: 4141)
        XCTAssertEqual(site.command, WebAPIScript.command)
        XCTAssertEqual(site.port, 5173)
        XCTAssertEqual(site.apiPort, 3000)
    }

    func testIndependentPackageFoldersAndPortConflicts() throws {
        try write("frontend/package.json", #"{"packageManager":"yarn@4","scripts":{"dev":"vite --port 4321"}}"#)
        try write("backend/package.json", #"{"scripts":{"start":"node server.js"}}"#)
        try write("backend/pnpm-lock.yaml", "")
        try write("backend/server.js", "app.listen(4567)")
        let pair = try XCTUnwrap(ProjectScanner.scan(root.path).webAPI)
        XCTAssertEqual(pair.web, "cd frontend && yarn run dev")
        XCTAssertEqual(pair.api, "cd backend && pnpm run start")
        XCTAssertEqual(pair.webPort, 4321)
        XCTAssertEqual(pair.apiPort, 4567)
        try write("backend/server.js", "app.listen(4321)")
        XCTAssertNil(ProjectScanner.scan(root.path).webAPI)
        try write("backend/server.js", "app.listen(dynamicPort)")
        XCTAssertNil(ProjectScanner.scan(root.path).webAPI)
    }
}

extension NativeQuickConfigTests {
    func testSavedCustomScriptAndSupervisorLaunch() throws {
        try write("herdy.toml", "# existing\n[env]\nMODE = 'test'\n")
        let file = try SiteConfigFile(projectPath: root.path)
        XCTAssertThrowsError(try file.saveScript(name: "a] #", command: "true", port: 49180))
        let custom = try file.saveScript(name: "local", command: #"echo "$MODE # ok" > result"#, port: 49180)
        let text = try String(contentsOf: custom.url, encoding: .utf8)
        XCTAssertEqual(custom.settings.command, "herdy:run local")
        XCTAssertEqual(HerdyTomlParser.script("herdy:run local", in: text)?.web, #"echo "$MODE # ok" > result"#)
        XCTAssertThrowsError(try custom.saveScript(name: "local", command: "false", port: 49180))
        XCTAssertThrowsError(try file.saveScript(name: "other", command: "true", port: 49180))
    }

    func testNamedWebAPIStartsBothProcessesWithSeparatePorts() throws {
        try write("package.json", "{}")
        let pair = WebAPIScript(web: #"echo "$PORT $__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS" > web-port; sleep 10"#,
                               api: #"echo "$PORT" > api-port; sleep 10"#, webPort: 49181, apiPort: 49182)
        _ = try SiteConfigFile(projectPath: root.path).saveWebAPI(pair)
        let site = ProjectDetector.detectProject(name: "example", path: root.path, config: HerdyConfig(), installedPHPs: [], assignedPort: 4123)
        let supervisor = ProcessSupervisor(paths: HerdyPaths(rootDir: root.appendingPathComponent("herdy")))
        defer { supervisor.stopAll() }
        XCTAssertTrue(try supervisor.start(site: site))
        let files = ProjectFiles(root.path)
        for _ in 0..<100 {
            if files.read("api-port") != nil && files.read("web-port") != nil { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(files.read("api-port"), "49182\n")
        XCTAssertEqual(files.read("web-port"), "49181 example.test\n")
        try supervisor.stop(siteId: site.id)
    }
}
