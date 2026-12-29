import Foundation
import Network
import XCTest
@testable import HerdyCore

final class HerdyCoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("herdy-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testPilotReusesRunningDatabaseWithoutSupervisingIt() throws {
        try createFiles(in: tempRoot, files: ["apps/client/nsh.json": "{}"])
        let process = Process()
        process.currentDirectoryURL = tempRoot
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        let setup = #"""
        set -e
        export HOME="$PWD"
        unset DATABASE_URL
        typeset -a children
        nsh() { return 0 }
        initdb() { touch "$PWD/initialized" }
        postgres() { touch "$PWD/started" }
        pg_isready() { return 0 }
        psql() { [[ "$2" == "host='$db' port=5432 dbname=postgres user=herdy" ]] }
        """#
        process.arguments = ["-c", setup + "\n" + ProjectServices.pilotSetup + "\n(( ${#children} == 0 ))"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        for marker in ["initialized", "started"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(marker).path))
        }
    }

    func testSingleLinkedPilotUsesLocalOriginWithoutProxyingSiblings() throws {
        let project = tempRoot.appendingPathComponent("renamed")
        try createFiles(in: project, files: [
            "apps/client/nsh.json": #"{"name":"Renamed","id":"example.another"}"#,
            "apps/server/Cargo.toml": "[package]\nname = \"another-server\"",
            "apps/server/src/main.rs": #"""
            const WEB_ROOT: &str = "../../dist/web/Renamed";
            fn local() -> bool {
                var("LOCAL_PILOT") == "1" && matches!(var("ORIGIN"), "http://127.0.0.1:8731" | "https://lms.test")
            }
            """#
        ])
        try createFiles(in: tempRoot, files: ["other/index.html": "other"])
        var config = HerdyConfig()
        config.linkedSites = ["lms": project.path]
        let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: [])
        XCTAssertEqual(sites.map(\.id), ["lms"])
        let site = try XCTUnwrap(sites.first)
        XCTAssertTrue(site.isLocalPilot)
        XCTAssertTrue(site.isLinked)
        XCTAssertEqual(site.port, 8731)
        XCTAssertEqual(site.urlString(httpPort: 8888), "https://lms.test")
        XCTAssertEqual(site.env["ORIGIN"], site.urlString())
        XCTAssertEqual(SiteHealthChecker.url(for: site, httpPort: 80, httpsPort: 443)?.path, "/")
        let php = PHPManager(paths: HerdyPaths(rootDir: tempRoot))
        let proxy = CaddyManager.generateCaddyfile(config: config, sites: sites, phpManager: php)
        XCTAssertTrue(proxy.contains("https://lms.test {"))
        XCTAssertTrue(proxy.contains("tls internal"))
        XCTAssertTrue(proxy.contains("@offMachine not remote_ip 127.0.0.1 ::1"))
        XCTAssertTrue(proxy.contains("respond @offMachine 403"))
        XCTAssertTrue(proxy.contains("reverse_proxy 127.0.0.1:8731"))

        for override in [SiteOverride(domain: "other.test"), SiteOverride(https: false)] {
            config.siteOverrides["lms"] = override
            let direct = try XCTUnwrap(ProjectDetector.scanAllSites(config: config, installedPHPs: []).first)
            XCTAssertEqual(direct.urlString(), "http://127.0.0.1:8731")
            XCTAssertEqual(direct.env["ORIGIN"], direct.urlString())
            XCTAssertFalse(CaddyManager.generateCaddyfile(config: config, sites: [direct], phpManager: php).contains("8731"))
        }
        config.siteOverrides["lms"] = SiteOverride(command: "exec custom", port: 9211)
        let custom = try XCTUnwrap(ProjectDetector.scanAllSites(config: config, installedPHPs: []).first)
        XCTAssertFalse(custom.isLocalPilot)
        XCTAssertEqual(custom.port, 9211)
    }

    func testPilotCanTakeOverServerRunningFromItsRustDirectory() throws {
        try createFiles(in: tempRoot, files: [
            "apps/client/nsh.json": #"{"id":"dev.ruangskd.pilot"}"#,
            "apps/server/Cargo.toml": "[package]\nname = \"ruang-skd\""
        ])
        let external = Process()
        external.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        external.arguments = ["-rsocket", "-e", """
            server = TCPServer.new('127.0.0.1', 0)
            STDOUT.syswrite(server.addr[1].to_s)
            sleep 30
            """]
        external.currentDirectoryURL = tempRoot.appendingPathComponent("apps/server")
        let output = Pipe()
        external.standardOutput = output
        try external.run()
        defer {
            if external.isRunning { external.terminate() }
            external.waitUntilExit()
        }
        let port = try XCTUnwrap(Int(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)))
        let site = DetectedSite(
            id: "lms", name: "lms", domain: "lms.test", path: tempRoot.path, runtime: .rust,
            documentRoot: ".", command: ProjectServices.pilotCommand, port: port
        )
        let supervisor = ProcessSupervisor(paths: HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy")))
        let genericSite = DetectedSite(
            id: "generic", name: "generic", domain: "generic.test", path: tempRoot.path, runtime: .rust,
            documentRoot: ".", command: "cargo run", port: port
        )
        XCTAssertThrowsError(try supervisor.attach(site: genericSite))
        XCTAssertThrowsError(try supervisor.start(site: site)) { error in
            XCTAssertEqual(supervisor.state(for: site.id), .attachablePortConflict(error.localizedDescription))
        }
        try supervisor.attach(site: site)
        XCTAssertEqual(supervisor.state(for: site.id), .runningExternally(pid: external.processIdentifier))
        try supervisor.stop(siteId: site.id)
        XCTAssertEqual(supervisor.state(for: site.id), .stopped)
        XCTAssertNil(Diagnostics.checkPortConflict(port: port, ipv4Address: "127.0.0.1"))
    }

    func testNestedServerAndCompanionServiceExitTogether() throws {
        try createFiles(in: tempRoot, files: [
            "apps/server/Cargo.toml": "[package]\nname = \"api\"",
            "herdy.toml": "[services]\nworker = \"echo 'worker started' > ready && exec sleep 15\""
        ])
        let site = ProjectDetector.detectProject(name: "example", path: tempRoot.path, config: HerdyConfig(),
                                                 installedPHPs: [], assignedPort: 4000)
        XCTAssertTrue(site.command?.hasPrefix("cd apps/server && ") == true)
        XCTAssertEqual(site.serviceCommands.count, 1)
        let process = Process()
        process.currentDirectoryURL = tempRoot
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", ProjectServices.launch(command: "sleep 0.2 && exit 7", services: site.serviceCommands)]
        let finished = expectation(description: "Companion stopped after primary failed")
        process.terminationHandler = { _ in finished.fulfill() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        wait(for: [finished], timeout: 4)
        if !process.isRunning { XCTAssertEqual(process.terminationStatus, 7) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("ready").path))
    }

    func testSiteLifecycleIsSharedByIndependentEngines() throws {
        let project = tempRoot.appendingPathComponent("shared-site")
        try createFiles(in: project, files: [
            "herdy.toml": "runtime = \"node\"\ncommand = \"exec /bin/sleep 60\"\n",
            "package.json": #"{"scripts":{"dev":"sleep 60"}}"#
        ])
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy"))
        let cli = try HerdyEngine(paths: paths)
        try cli.link(name: "shared-site", path: project.path)
        let desktopBeforeUpdate = try HerdyEngine(paths: paths)
        defer {
            cli.supervisor.stopAll()
        }

        try cli.startSite("shared-site")
        let first = cli.supervisor.state(for: "shared-site")
        XCTAssertTrue(first.isRunning)
        XCTAssertEqual(desktopBeforeUpdate.supervisor.state(for: "shared-site"), first)
        desktopBeforeUpdate.shutdown()

        let desktop = try HerdyEngine(paths: paths)
        defer { desktop.supervisor.stopAll() }
        XCTAssertEqual(desktop.supervisor.state(for: "shared-site"), first)
        XCTAssertFalse(try desktop.startSite("shared-site"))
        XCTAssertEqual(desktop.supervisor.state(for: "shared-site"), first)
        try desktop.stopSite("shared-site")
        XCTAssertEqual(cli.supervisor.state(for: "shared-site"), .stopped)

        try desktop.startSite("shared-site")
        let second = desktop.supervisor.state(for: "shared-site")
        XCTAssertTrue(second.isRunning)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(cli.supervisor.state(for: "shared-site"), second)
        try cli.stopSite("shared-site")
        XCTAssertEqual(desktop.supervisor.state(for: "shared-site"), .stopped)
    }

    func testSiteStartReportsAnOccupiedUpstreamBeforeLaunchingTheCommand() throws {
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        let listening = expectation(description: "Existing listener has bound a TCP port")
        listener.stateUpdateHandler = { state in
            if case .ready = state { listening.fulfill() }
        }
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: DispatchQueue(label: "dev.herdy.tests.existing-listener"))
        wait(for: [listening], timeout: 5)
        let port = Int(try XCTUnwrap(listener.port).rawValue)
        XCTAssertEqual(Diagnostics.checkPortConflict(port: port)?.pid, getpid())
        let paths = HerdyPaths(rootDir: tempRoot)
        let starter = ProcessSupervisor(paths: paths)
        let observer = ProcessSupervisor(paths: paths)
        let site = DetectedSite(
            id: "occupied", name: "occupied", domain: "occupied.test", path: tempRoot.path,
            runtime: .node, documentRoot: ".", command: "exec /bin/sleep 60", port: port
        )

        XCTAssertThrowsError(try starter.start(site: site)) { error in
            XCTAssertTrue(error.localizedDescription.contains("127.0.0.1:\(port)"))
            XCTAssertEqual(observer.state(for: site.id), .failed(error.localizedDescription))
        }
        XCTAssertFalse(starter.ownsProcess(for: site.id))

        let apiSite = DetectedSite(
            id: "occupied-api", name: "occupied-api", domain: "occupied-api.test", path: tempRoot.path,
            runtime: .bun, documentRoot: ".", command: "exec /bin/sleep 60", apiPort: port
        )
        XCTAssertThrowsError(try starter.start(site: apiSite)) { error in
            XCTAssertTrue(error.localizedDescription.contains("127.0.0.1:\(port)"))
            XCTAssertEqual(observer.state(for: apiSite.id), .failed(error.localizedDescription))
        }
        XCTAssertFalse(starter.ownsProcess(for: apiSite.id))
    }

    func testSiteCanAttachToExternalProjectListeners() throws {
        let workspace = tempRoot.appendingPathComponent("apps/api")
        try createFiles(in: tempRoot, files: ["apps/api/package.json": "{}"])

        func startListener(in directory: URL) throws -> (Process, FileHandle) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
            process.arguments = ["-rsocket", "-e", """
                server = TCPServer.new('127.0.0.1', 0)
                STDOUT.syswrite(server.addr[1].to_s)
                sleep 30
                """]
            process.currentDirectoryURL = directory
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            addTeardownBlock {
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
            }
            return (process, pipe.fileHandleForReading)
        }

        let (web, webOutput) = try startListener(in: tempRoot)
        let (api, apiOutput) = try startListener(in: workspace)
        func readPort(_ output: FileHandle) throws -> Int {
            try XCTUnwrap(Int(String(decoding: output.availableData, as: UTF8.self)))
        }
        let site = DetectedSite(
            id: "external", name: "external", domain: "external.test", path: tempRoot.path,
            runtime: .bun, documentRoot: ".", command: "exit 17",
            port: try readPort(webOutput), apiPort: try readPort(apiOutput)
        )
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy"))
        let supervisor = ProcessSupervisor(paths: paths)
        let observer = ProcessSupervisor(paths: paths)

        XCTAssertThrowsError(try supervisor.attach(site: site))
        XCTAssertThrowsError(try supervisor.start(site: site)) { error in
            XCTAssertEqual(observer.state(for: site.id), .failed(error.localizedDescription))
        }

        try createFiles(in: tempRoot, files: ["package.json": #"{"workspaces":["apps/*"]}"#])
        XCTAssertThrowsError(try supervisor.start(site: site)) { error in
            XCTAssertEqual(observer.state(for: site.id), .attachablePortConflict(error.localizedDescription))
        }
        try supervisor.attach(site: site)
        let attached = ProcessState.runningExternally(pid: web.processIdentifier)
        XCTAssertTrue(attached.isRunning)
        XCTAssertEqual(observer.state(for: site.id), attached)
        XCTAssertFalse(try observer.start(site: site))
        try observer.detachSite(site.id)
        XCTAssertEqual(observer.state(for: site.id), .stopped)
        XCTAssertTrue(web.isRunning)
        XCTAssertTrue(api.isRunning)

        try supervisor.attach(site: site)
        let stopped = expectation(description: "Attached site stops when its API listener exits")
        observer.onStateChange = { id, state in
            if id == site.id && state == .stopped { stopped.fulfill() }
        }
        api.terminate()
        api.waitUntilExit()
        wait(for: [stopped], timeout: 5)
        observer.onStateChange = nil
        XCTAssertEqual(observer.state(for: site.id), .stopped)
        XCTAssertTrue(web.isRunning)
        XCTAssertThrowsError(try supervisor.attach(site: site))

        let (replacementAPI, replacementOutput) = try startListener(in: workspace)
        let replacementPort = try readPort(replacementOutput)
        let siteWithReplacementAPI = DetectedSite(
            id: site.id, name: site.name, domain: site.domain, path: site.path,
            runtime: site.runtime, documentRoot: site.documentRoot, command: site.command,
            port: site.port, apiPort: replacementPort
        )
        try supervisor.attach(site: siteWithReplacementAPI)
        try observer.stop(siteId: site.id)
        XCTAssertEqual(observer.state(for: site.id), .stopped)
        XCTAssertNil(Diagnostics.checkPortConflict(port: try XCTUnwrap(site.port), ipv4Address: "127.0.0.1"))
        XCTAssertNil(Diagnostics.checkPortConflict(port: replacementPort, ipv4Address: "127.0.0.1"))
        replacementAPI.waitUntilExit()
    }

    func testRestartReplacesAnExternalDevServerWithAHerdyProcess() throws {
        let project = tempRoot.appendingPathComponent("external-site")
        try createFiles(in: project, files: [
            "listen.rb": """
                require 'socket'
                server = TCPServer.new('127.0.0.1', Integer(ENV.fetch('PORT', '0')))
                STDOUT.syswrite(server.addr[1].to_s)
                sleep 30
                """
        ])
        let external = Process()
        external.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        external.arguments = ["listen.rb"]
        external.environment = [:]
        external.currentDirectoryURL = project
        let output = Pipe()
        external.standardOutput = output
        try external.run()
        defer {
            if external.isRunning { external.terminate() }
            external.waitUntilExit()
        }
        let port = try XCTUnwrap(Int(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)))
        try createFiles(in: project, files: [
            "herdy.toml": """
                runtime = "node"
                port = \(port)
                command = "exec /usr/bin/ruby listen.rb"
                """
        ])
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy"))
        let engine = try HerdyEngine(paths: paths)
        defer { engine.supervisor.stopAll() }
        try engine.link(name: "external-site", path: project.path)

        XCTAssertThrowsError(try engine.startSite("external-site"))
        try engine.attachSite("external-site")
        XCTAssertEqual(engine.supervisor.state(for: "external-site"), .runningExternally(pid: external.processIdentifier))
        try engine.restartSite("external-site")
        guard case let .running(pid) = engine.supervisor.state(for: "external-site") else {
            return XCTFail("Expected a Herdy-managed process after restart")
        }
        XCTAssertNotEqual(pid, external.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        var listener = Diagnostics.checkPortConflict(port: port, ipv4Address: "127.0.0.1")
        while listener?.pid != pid, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            listener = Diagnostics.checkPortConflict(port: port, ipv4Address: "127.0.0.1")
        }
        XCTAssertEqual(listener?.pid, pid)
        try engine.stopSite("external-site")
        XCTAssertEqual(engine.supervisor.state(for: "external-site"), .stopped)
    }

    func testBunMonorepoDetectsAndOverridesItsLocalAPIPort() throws {
        try createFiles(in: tempRoot, files: [
            "bun.lock": "",
            "package.json": #"""
            {
              "workspaces": ["apps/*"],
              "scripts": {
                "dev": "bun run --parallel dev:api dev:web",
                "dev:api": "bun --env-file=../../.env --cwd apps/api dev",
                "dev:web": "bun --cwd apps/web dev",
                "dev:web:herdy": "node --env-file=.env apps/web/build/index.js"
              }
            }
            """#,
            "apps/web/package.json": #"{"scripts":{"dev":"vite dev"},"devDependencies":{"@sveltejs/kit":"2","@sveltejs/adapter-node":"5"}}"#,
            "apps/web/vite.config.ts": "export default { server: { port: Number(process.env.PORT ?? 5173) } }",
            "apps/api/package.json": #"{"dependencies":{"elysia":"1"}}"#,
            ".env": "APP_PORT=3000\nAPI_BASE_URL='http://localhost:3000/base' # SSR endpoint\nDATABASE_URL=example\n"
        ])
        var config = HerdyConfig()
        func detect() -> DetectedSite {
            ProjectDetector.detectProject(
                name: "monorepo", path: tempRoot.path, config: config, installedPHPs: [], assignedPort: 4100
            )
        }

        XCTAssertEqual(detect().apiPort, 3000)
        try createFiles(in: tempRoot, files: [
            "herdy.toml": #"command = "bun --cwd apps/web build && bun run --parallel dev:api dev:web:herdy""#
        ])
        let base = detect()
        XCTAssertEqual(base.port, 4100)
        XCTAssertEqual(base.apiPort, 3000)
        XCTAssertTrue(base.env.isEmpty)

        config.siteOverrides["monorepo"] = SiteOverride(port: 4200, apiPort: 3100)
        config = try JSONDecoder().decode(HerdyConfig.self, from: JSONEncoder().encode(config))
        let updated = detect()
        XCTAssertEqual(updated.port, 4200)
        XCTAssertEqual(updated.apiPort, 3100)
        XCTAssertEqual(updated.env, ["APP_PORT": "3100", "API_BASE_URL": "http://localhost:3100/base"])

        config.siteOverrides["monorepo"]?.env = ["API_BASE_URL": "https://remote.example:3000"]
        XCTAssertNil(detect().apiPort)
        XCTAssertEqual(detect().env, ["API_BASE_URL": "https://remote.example:3000"])
    }

    func testSiteExitFailureIsPublishedToOtherSupervisors() throws {
        let paths = HerdyPaths(rootDir: tempRoot)
        let owner = ProcessSupervisor(paths: paths)
        let observer = ProcessSupervisor(paths: paths)
        let site = DetectedSite(
            id: "fails", name: "fails", domain: "fails.test", path: tempRoot.path,
            runtime: .node, documentRoot: ".", command: "exit 17"
        )
        let failure = expectation(description: "Observer receives the process exit status")
        let failedState = ProcessState.failed("Exited with status 17")
        observer.onStateChange = { id, state in
            if id == site.id && state == failedState { failure.fulfill() }
        }

        try owner.start(site: site)
        wait(for: [failure], timeout: 5)
        XCTAssertEqual(observer.allStates()[site.id], failedState)
        XCTAssertEqual(owner.state(for: site.id), failedState)
    }

    func testProjectScriptsAreGroupedByRootManifestAndKeepDuplicateNames() throws {
        try createFiles(in: tempRoot, files: [
            "package.json": #"{"scripts":{"test":"vitest","prebuild":"check","invalid":["echo nope"],"--help":"echo nope","\u001b":"echo nope","empty":" "}}"#,
            "composer.json": #"{"scripts":{"test":["@prepare","phpunit"],"post-install-cmd":"@setup","invalid":["phpunit",false]}}"#,
            "apps/web/package.json": #"{"scripts":{"dev":"vite"}}"#
        ])

        let scripts = ProjectScript.discover(in: tempRoot.path)
        XCTAssertEqual(scripts.map(\.name), ["prebuild", "test", "post-install-cmd", "test"])
        XCTAssertEqual(scripts.map(\.source), [.package, .package, .composer, .composer])
        XCTAssertEqual(Set(scripts.map(\.id)).count, scripts.count)
        let npm = try XCTUnwrap(scripts.first { $0.source == .package && $0.name == "test" })
        let composer = try XCTUnwrap(scripts.first { $0.source == .composer && $0.name == "test" })
        XCTAssertTrue(try npm.terminalCommand(in: tempRoot.path).hasSuffix(" && npm run 'test'"))
        XCTAssertTrue(try composer.terminalCommand(in: tempRoot.path).hasSuffix(" && composer run-script 'test'"))
    }

    func testProjectScriptDiscoveryIgnoresMalformedManifestsIndependently() throws {
        XCTAssertTrue(ProjectScript.discover(in: tempRoot.path).isEmpty)
        try createFiles(in: tempRoot, files: [
            "package.json": "{",
            "composer.json": #"{"scripts":{"test":"phpunit"}}"#
        ])
        XCTAssertEqual(ProjectScript.discover(in: tempRoot.path).map(\.source), [.composer])

        try createFiles(in: tempRoot, files: [
            "package.json": #"{"scripts":{"test":"vitest"}}"#,
            "composer.json": #"{"scripts":[]}"#
        ])
        XCTAssertEqual(ProjectScript.discover(in: tempRoot.path).map(\.source), [.package])
    }

    func testSitePackageManagerSelectionAndAutomaticReset() throws {
        try createFiles(in: tempRoot, files: [
            "package.json": #"{"packageManager":"npm@10","scripts":{"dev":"vite"}}"#
        ])
        func detect() -> DetectedSite {
            ProjectDetector.detectProject(name: "app", path: tempRoot.path, config: HerdyConfig(),
                                          installedPHPs: [], assignedPort: 4699)
        }
        var file = try SiteConfigFile(projectPath: tempRoot.path)
        for manager in [JavaScriptPackageManager.bun, .yarn, .pnpm, .npm, .bun] {
            var settings = file.settings
            settings.packageManager = manager
            file = try file.save(settings)
            XCTAssertEqual(file.settings.packageManager, manager)
            let site = detect()
            XCTAssertEqual(site.managerOverride, manager)
            XCTAssertTrue(site.command?.hasPrefix(manager.rawValue + " ") == true)
            XCTAssertEqual(site.usesBun, manager == .bun)
        }
        var settings = file.settings
        settings.command = "npm run custom"
        file = try file.save(settings)
        XCTAssertEqual(detect().command, "npm run custom")
        XCTAssertFalse(detect().usesBun)
        XCTAssertEqual(detect().managerOverride, .bun)
        settings.command = nil
        settings.packageManager = nil
        file = try file.save(settings)
        XCTAssertNil(file.settings.packageManager)
        XCTAssertNil(detect().managerOverride)
        XCTAssertTrue(detect().command?.hasPrefix("npm run dev") == true)
    }

    func testJavaScriptManagerPriorityAndFrameworkRunner() throws {
        var config = HerdyConfig()
        func detect() -> DetectedSite {
            ProjectDetector.detectProject(name: "app", path: tempRoot.path, config: config,
                                          installedPHPs: [], assignedPort: 4699)
        }
        try createFiles(in: tempRoot, files: [
            "bun.lock": "",
            "package.json": #"{"packageManager":"pnpm@9","scripts":{"dev":"serve"}}"#
        ])
        XCTAssertEqual(detect().runtime, .node)
        XCTAssertTrue(detect().command?.contains("pnpm dev") == true)
        config.siteOverrides["app"] = SiteOverride(command: "PORT=4699 exec /opt/bin/bun run dev")
        let site = detect()
        XCTAssertEqual(site.runtime, .bun)
        XCTAssertTrue(site.usesBun)
        let script = try XCTUnwrap(ProjectScript.discover(in: tempRoot.path, managerOverride: site.managerOverride).first)
        XCTAssertTrue(try script.terminalCommand(in: tempRoot.path, managerOverride: site.managerOverride)
            .hasSuffix("bun run 'dev'"))
        XCTAssertThrowsError(try script.terminalCommand(in: tempRoot.path))

        config.siteOverrides = [:]
        try FileManager.default.removeItem(at: tempRoot.appendingPathComponent("bun.lock"))
        try createFiles(in: tempRoot, files: [
            "package.json": #"{"packageManager":"bun@1","dependencies":{"next":"15"}}"#
        ])
        XCTAssertEqual(detect().runtime, .nextjs)
        XCTAssertTrue(detect().command?.hasPrefix("bunx next") == true)
        XCTAssertTrue(detect().usesBun)
        config.siteOverrides["app"] = SiteOverride(command: "cd apps/web && exec npm run dev")
        XCTAssertFalse(detect().usesBun)
        XCTAssertNil(JavaScriptPackageManager.fromCommand("echo bun run dev"))
    }

    func testProjectScriptsPreferDeclaredManagerAndRevalidateBeforeLaunch() throws {
        try createFiles(in: tempRoot, files: [
            "yarn.lock": "",
            "pnpm-lock.yaml": "",
            "bun.lockb": ""
        ])
        for manager in ["npm", "pnpm", "yarn", "bun"] {
            try createFiles(in: tempRoot, files: [
                "package.json": #"{"packageManager":"\#(manager)@1.2.3","scripts":{"build":"compile"}}"#
            ])
            let script = try XCTUnwrap(ProjectScript.discover(in: tempRoot.path).first)
            XCTAssertTrue(try script.terminalCommand(in: tempRoot.path).hasSuffix(" && \(manager) run 'build'"))
        }
        let original = try XCTUnwrap(ProjectScript.discover(in: tempRoot.path).first)
        try createFiles(in: tempRoot, files: [
            "package.json": #"{"packageManager":"unknown@1.0.0","scripts":{"build":"compile"}}"#
        ])
        for (manager, lockfile) in [("bun", "bun.lockb"), ("pnpm", "pnpm-lock.yaml"), ("yarn", "yarn.lock")] {
            let script = try XCTUnwrap(ProjectScript.discover(in: tempRoot.path).first)
            XCTAssertTrue(try script.terminalCommand(in: tempRoot.path).hasSuffix(" && \(manager) run 'build'"))
            try FileManager.default.removeItem(at: tempRoot.appendingPathComponent(lockfile))
        }
        XCTAssertThrowsError(try original.terminalCommand(in: tempRoot.path))

        let fallback = try XCTUnwrap(ProjectScript.discover(in: tempRoot.path).first)
        XCTAssertTrue(try fallback.terminalCommand(in: tempRoot.path).hasSuffix(" && npm run 'build'"))
        try createFiles(in: tempRoot, files: ["package.json": #"{"scripts":{}}"#])
        XCTAssertThrowsError(try fallback.terminalCommand(in: tempRoot.path))
    }

    func testProjectScriptCommandKeepsTheWorkingDirectoryAndNameAsLiteralArguments() throws {
        let project = tempRoot.appendingPathComponent("project's $dir\\", isDirectory: true).standardizedFileURL
        let name = "lint's; $(echo injected)\\"
        let bytes = try JSONSerialization.data(withJSONObject: ["scripts": [name: "echo ok"]])
        try createFiles(in: project, files: ["package.json": String(decoding: bytes, as: UTF8.self)])
        let script = try XCTUnwrap(ProjectScript.discover(in: project.path).first)
        let command = try script.terminalCommand(in: project.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-fc", "npm() { printf '%s\\n' \"$PWD\" \"$@\"; }; \(command)"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(result, "\(project.path)\nrun\n\(name)\n")
    }

    func testProjectScriptsFindAndRunShellFilesFromRootAndSubdirectories() throws {
        let project = tempRoot.appendingPathComponent("project", isDirectory: true)
        let outside = tempRoot.appendingPathComponent("outside.sh")
        let nested = "tools/shell's task.sh"
        try createFiles(in: tempRoot, files: ["outside.sh": "echo outside"])
        try createFiles(in: project, files: [
            "deploy.sh": "#!/bin/sh\npwd > shell-result\n",
            nested: "pwd > shell-result\n",
            "node_modules/pkg/setup.sh": "echo dependency",
            "vendor/package/setup.sh": "echo dependency",
            ".git/hooks/setup.sh": "echo hidden",
            "dist/generated.sh": "echo build output"
        ])
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: project.appendingPathComponent("deploy.sh").path)
        try fm.createSymbolicLink(at: project.appendingPathComponent("linked.sh"), withDestinationURL: outside)

        let scripts = ProjectScript.discover(in: project.path)
        XCTAssertEqual(scripts.map(\.name), ["deploy.sh", nested])
        XCTAssertEqual(scripts.map(\.source), [.shell, .shell])
        let executable = try XCTUnwrap(scripts.first { $0.name == "deploy.sh" })
        let nonExecutable = try XCTUnwrap(scripts.first { $0.name == nested })
        XCTAssertTrue(try executable.terminalCommand(in: project.path).hasSuffix(" && './deploy.sh'"))
        XCTAssertTrue(try nonExecutable.terminalCommand(in: project.path).contains(" && bash "))

        for script in scripts {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-fc", try script.terminalCommand(in: project.path)]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            let resultPath = project.appendingPathComponent("shell-result")
            XCTAssertEqual(try String(contentsOf: resultPath, encoding: .utf8), "\(project.path)\n")
            try fm.removeItem(at: resultPath)
        }

        let file = project.appendingPathComponent(nested)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertThrowsError(try nonExecutable.terminalCommand(in: project.path))
    }

    func testQuickConfigUpdatesOnlyTheVitePackageInABunMonorepo() throws {
        let rootManifest = """
        {"scripts":{"dev":"bun run --parallel dev:api dev:web","dev:api":"bun --env-file=../../.env --cwd apps/api dev","dev:web":"bun --cwd apps/web dev"}}
        """
        let webManifest = """
        {
          "scripts": { "dev": "vite dev", "build": "vite build" },
          "metadata": { "dev": "vite dev" }
        }
        """
        let viteConfig = "export default { plugins: [], server: { allowedHosts: ['existing.test'] } }"
        try createFiles(in: tempRoot, files: [
            "package.json": rootManifest,
            "apps/web/package.json": webManifest,
            "apps/web/vite.config.ts": viteConfig
        ])

        let plan = try ViteQuickConfig.plan(projectPath: tempRoot.path)
        XCTAssertEqual(plan.packagePath, "apps/web/package.json")
        XCTAssertEqual(plan.wrapperPath, "apps/web/.herdy-vite.config.mjs")
        XCTAssertEqual(try String(contentsOf: tempRoot.appendingPathComponent(plan.packagePath), encoding: .utf8), webManifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(plan.wrapperPath).path))

        try plan.apply()

        XCTAssertEqual(try String(contentsOf: tempRoot.appendingPathComponent("package.json"), encoding: .utf8), rootManifest)
        XCTAssertEqual(try String(contentsOf: tempRoot.appendingPathComponent("apps/web/vite.config.ts"), encoding: .utf8), viteConfig)
        let expected = webManifest.replacingOccurrences(
            of: "\"vite dev\", \"build\"",
            with: "\"vite dev --config .herdy-vite.config.mjs\", \"build\""
        )
        XCTAssertEqual(try String(contentsOf: tempRoot.appendingPathComponent(plan.packagePath), encoding: .utf8), expected)
        let wrapper = try String(contentsOf: tempRoot.appendingPathComponent(plan.wrapperPath), encoding: .utf8)
        XCTAssertTrue(wrapper.contains("import originalConfig from \"./vite.config.ts\""))
        XCTAssertTrue(wrapper.contains("strictPort: true"))
        XCTAssertThrowsError(try ViteQuickConfig.plan(projectPath: tempRoot.path))
    }

    func testQuickConfigLeavesEditsMadeAfterThePreviewIntact() throws {
        try createFiles(in: tempRoot, files: ["package.json": #"{"scripts":{"dev":"vite"}}"#])
        let plan = try ViteQuickConfig.plan(projectPath: tempRoot.path)
        let updatedManifest = #"{"scripts":{"dev":"vite serve"}}"#
        try updatedManifest.write(to: tempRoot.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try plan.apply())
        XCTAssertEqual(try String(contentsOf: tempRoot.appendingPathComponent("package.json"), encoding: .utf8), updatedManifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(plan.wrapperPath).path))
    }

    func testLaravelRustStarterProxiesTheBackendAndRunsTheFullDevScript() throws {
        try createFiles(in: tempRoot, files: [
            "Cargo.toml": """
                [package]
                name = "example-app"
                [dependencies]
                laravel-rust = { version = "0.1", features = ["database-postgres"] }
                """,
            "package.json": #"{"scripts":{"dev":"concurrently npm:dev:server npm:dev:queue npm:dev:vite"},"dependencies":{"vite":"npm:@voidzero-dev/vite-plus-core@8.3.8001"}}"#,
            "vite.config.ts": "export default {}"
        ])
        var config = HerdyConfig()
        config.httpPort = 8080
        let site = ProjectDetector.detectProject(
            name: "example-app", path: tempRoot.path, config: config, installedPHPs: [], assignedPort: 4699
        )

        XCTAssertEqual(site.runtime, .laravelRust)
        XCTAssertEqual(site.command, "npm run dev")
        XCTAssertEqual(site.port, 4699)
        XCTAssertEqual(site.env["SERVER_HOST"], "127.0.0.1")
        XCTAssertEqual(site.env["SERVER_PORT"], "4699")
        XCTAssertEqual(site.env["APP_URL"], "http://example-app.test:8080")
        XCTAssertFalse(site.https)
        let phpManager = PHPManager(paths: HerdyPaths(rootDir: tempRoot))
        let caddyfile = CaddyManager.generateCaddyfile(config: config, sites: [site], phpManager: phpManager)
        XCTAssertTrue(caddyfile.contains("http://example-app.test {"))
        XCTAssertTrue(caddyfile.contains("reverse_proxy 127.0.0.1:4699"))
    }

    func testLaravelRustCargoFallbackAndExistingOverrides() throws {
        try createFiles(in: tempRoot, files: [
            "Cargo.toml": "[dependencies.laravel-rust]\nversion = \"0.1\"",
            "package.json": #"{"scripts":{"build":"vp build"}}"#
        ])
        func detect() -> DetectedSite {
            ProjectDetector.detectProject(
                name: "example-app", path: tempRoot.path, config: HerdyConfig(), installedPHPs: [], assignedPort: 4699
            )
        }
        XCTAssertEqual(detect().command, "cargo run")
        try createFiles(in: tempRoot, files: [
            "herdy.toml": """
                domain = "rust-app.test"
                https = true
                port = 8000
                command = "laravel dev"
                [env]
                APP_URL = "https://custom.test"
                SERVER_PORT = "8000"
                """
        ])
        let site = detect()
        XCTAssertEqual(site.runtime, .laravelRust)
        XCTAssertEqual(site.command, "laravel dev")
        XCTAssertTrue(site.https)
        XCTAssertEqual(site.domain, "rust-app.test")
        XCTAssertEqual(site.port, 8000)
        XCTAssertEqual(site.env["SERVER_PORT"], "8000")
        XCTAssertEqual(site.env["APP_URL"], "https://custom.test")
    }

    func testRustPackageMetadataDoesNotOverrideViteDetection() throws {
        try createFiles(in: tempRoot, files: [
            "Cargo.toml": """
                [package]
                name = "laravel-rust"
                [dependencies]
                # laravel-rust = "0.1"
                [dev-dependencies]
                laravel-rust = "0.1"
                """,
            "package.json": #"{"scripts":{"dev":"vite"},"devDependencies":{"vite":"*"}}"#
        ])
        let site = ProjectDetector.detectProject(
            name: "vite-app", path: tempRoot.path, config: HerdyConfig(), installedPHPs: [], assignedPort: 4699
        )
        XCTAssertEqual(site.runtime, .vite)
        XCTAssertTrue(site.https)
    }

    func testProjectDetectorPolyglotStacks() throws {
        let projectsDir = tempRoot.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)

        // 1. Laravel
        let laravelDir = projectsDir.appendingPathComponent("my-laravel", isDirectory: true)
        try createFiles(in: laravelDir, files: [
            "artisan": "#!/usr/bin/env php",
            "composer.json": "{\"require\": {\"laravel/framework\": \"^11.0\"}}",
            "public/index.php": "<?php echo 'ok';"
        ])

        // 2. Symfony
        let symfonyDir = projectsDir.appendingPathComponent("symfony-api", isDirectory: true)
        try createFiles(in: symfonyDir, files: [
            "bin/console": "#!/usr/bin/env php",
            "composer.json": "{}",
            "public/index.php": "<?php"
        ])

        // 3. WordPress
        let wpDir = projectsDir.appendingPathComponent("blog-wp", isDirectory: true)
        try createFiles(in: wpDir, files: [
            "wp-config.php": "<?php"
        ])

        // 4. Bun
        let bunDir = projectsDir.appendingPathComponent("bun-api", isDirectory: true)
        try createFiles(in: bunDir, files: [
            "package.json": "{\"name\":\"bun-api\",\"scripts\":{\"dev\":\"bun --hot src/index.ts\"}}",
            "bun.lock": ""
        ])

        // 5. Vite + Node
        let viteDir = projectsDir.appendingPathComponent("vite-ui", isDirectory: true)
        try createFiles(in: viteDir, files: [
            "package.json": "{\"scripts\":{\"dev\":\"vite\"},\"devDependencies\":{\"vite\":\"^6.0.0\"}}"
        ])

        // 6. Next.js
        let nextDir = projectsDir.appendingPathComponent("next-web", isDirectory: true)
        try createFiles(in: nextDir, files: [
            "package.json": "{\"scripts\":{\"dev\":\"next dev\"},\"dependencies\":{\"next\":\"^15.0.0\"}}"
        ])

        // 7. Python Django
        let djangoDir = projectsDir.appendingPathComponent("shop-django", isDirectory: true)
        try createFiles(in: djangoDir, files: [
            "manage.py": "print('django')"
        ])

        // 8. Python FastAPI
        let fastapiDir = projectsDir.appendingPathComponent("ml-fastapi", isDirectory: true)
        try createFiles(in: fastapiDir, files: [
            "pyproject.toml": "[project]\ndependencies = [\"fastapi\", \"uvicorn\"]",
            "app/main.py": "app = None"
        ])

        // 9. Rust + Trunk
        let trunkDir = projectsDir.appendingPathComponent("wasm-trunk", isDirectory: true)
        try createFiles(in: trunkDir, files: [
            "Cargo.toml": "[package]\nname = \"wasm-trunk\"",
            "Trunk.toml": ""
        ])

        // 10. Rust Axum/Cargo
        let rustDir = projectsDir.appendingPathComponent("axum-service", isDirectory: true)
        try createFiles(in: rustDir, files: [
            "Cargo.toml": "[package]\nname = \"axum-service\""
        ])

        // 11. Static HTML
        let staticDir = projectsDir.appendingPathComponent("landing-static", isDirectory: true)
        try createFiles(in: staticDir, files: [
            "index.html": "<h1>Hello</h1>"
        ])

        // 12. herdy.toml override
        let customDir = projectsDir.appendingPathComponent("custom-toml", isDirectory: true)
        try createFiles(in: customDir, files: [
            "index.html": "<h1>Override</h1>",
            "herdy.toml": """
            # Custom override
            domain = "api.custom.test"
            https = false
            command = "bun run server.ts --port 4999"
            port = 4999
            auto_start = true

            [env]
            APP_ENV = "local"
            """
        ])

        let phps = [
            PHPInstallation(version: "8.4", fullVersion: "8.4.25", phpBinary: "/usr/bin/true", phpFpmBinary: "/usr/bin/true", source: "Test")
        ]
        let config = HerdyConfig(parkedPaths: [projectsDir.path], globalPHPVersion: "8.4")
        let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phps)

        let byName = Dictionary(uniqueKeysWithValues: sites.map { ($0.name, $0) })

        XCTAssertEqual(byName["my-laravel"]?.runtime, .laravel)
        XCTAssertEqual(byName["my-laravel"]?.documentRoot, "public")
        XCTAssertEqual(byName["my-laravel"]?.phpVersion, "8.4")
        XCTAssertEqual(byName["my-laravel"]?.domain, "my-laravel.test")

        XCTAssertEqual(byName["symfony-api"]?.runtime, .symfony)
        XCTAssertEqual(byName["blog-wp"]?.runtime, .wordpress)
        XCTAssertEqual(byName["blog-wp"]?.documentRoot, ".")

        XCTAssertEqual(byName["bun-api"]?.runtime, .bun)
        XCTAssertTrue(byName["bun-api"]?.command?.contains("bun run dev") == true)

        XCTAssertEqual(byName["vite-ui"]?.runtime, .vite)
        XCTAssertTrue(byName["vite-ui"]?.command?.contains("--strictPort") == true)

        XCTAssertEqual(byName["next-web"]?.runtime, .nextjs)
        XCTAssertEqual(byName["shop-django"]?.runtime, .django)
        XCTAssertEqual(byName["ml-fastapi"]?.runtime, .fastapi)
        XCTAssertTrue(byName["ml-fastapi"]?.command?.contains("app.main:app") == true)

        XCTAssertEqual(byName["wasm-trunk"]?.runtime, .rustTrunk)
        XCTAssertEqual(byName["axum-service"]?.runtime, .rust)
        XCTAssertEqual(byName["landing-static"]?.runtime, .staticSite)

        XCTAssertEqual(byName["custom-toml"]?.runtime, .custom)
        XCTAssertEqual(byName["custom-toml"]?.domain, "api.custom.test")
        XCTAssertEqual(byName["custom-toml"]?.https, false)
        XCTAssertEqual(byName["custom-toml"]?.port, 4999)
        XCTAssertEqual(byName["custom-toml"]?.autoStart, true)
        XCTAssertEqual(byName["custom-toml"]?.env["APP_ENV"], "local")
    }

    func testCaddyfileGenerationWithSpacesAndStacks() {
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("Herdy Data", isDirectory: true))
        let phpManager = PHPManager(paths: paths)
        let config = HerdyConfig(httpPort: 8080, httpsPort: 8443)

        let sites = [
            DetectedSite(
                id: "laravel-app",
                name: "laravel-app",
                domain: "laravel-app.test",
                path: "/Users/dev/My Projects/laravel-app",
                runtime: .laravel,
                documentRoot: "public",
                phpVersion: "8.4",
                https: true
            ),
            DetectedSite(
                id: "bun-app",
                name: "bun-app",
                domain: "bun-app.test",
                path: "/Users/dev/My Projects/bun-app",
                runtime: .bun,
                documentRoot: ".",
                command: "bun run dev",
                port: 4123,
                https: true
            ),
            DetectedSite(
                id: "docs",
                name: "docs",
                domain: "docs.test",
                path: "/Users/dev/docs",
                runtime: .staticSite,
                documentRoot: ".",
                https: false
            )
        ]

        let caddyfile = CaddyManager.generateCaddyfile(config: config, sites: sites, phpManager: phpManager)
        XCTAssertTrue(caddyfile.contains("http_port 8080"))
        XCTAssertTrue(caddyfile.contains("https_port 8443"))
        XCTAssertTrue(caddyfile.contains("https://laravel-app.test {"))
        XCTAssertTrue(caddyfile.contains("tls internal"))
        XCTAssertTrue(caddyfile.contains("root * \"/Users/dev/My Projects/laravel-app/public\""))
        XCTAssertTrue(caddyfile.contains("php_fastcgi \"unix//"))
        XCTAssertTrue(caddyfile.contains("php-84.sock\""))
        XCTAssertTrue(caddyfile.contains("reverse_proxy 127.0.0.1:4123"))
        XCTAssertTrue(caddyfile.contains("http://docs.test {"))
    }

    func testDNSPacketCodec() throws {
        let query = buildDNSQueryPacket(txID: 0xABCD, qname: "someweblocaldev.test", qtype: 1)
        let response = DNSPacketCodec.buildResponse(for: query, tld: "test")
        XCTAssertNotNil(response)
        if let response {
            let bytes = [UInt8](response)
            XCTAssertEqual(bytes[0], 0xAB)
            XCTAssertEqual(bytes[1], 0xCD)
            // QR=1 (0x80), RCODE=0
            XCTAssertEqual(bytes[2] & 0x80, 0x80)
            XCTAssertEqual(bytes[3] & 0x0F, 0)
            // ANCOUNT == 1
            XCTAssertEqual(bytes[6], 0)
            XCTAssertEqual(bytes[7], 1)
            // Last 4 bytes == 127.0.0.1
            XCTAssertEqual(Array(bytes.suffix(4)), [127, 0, 0, 1])
        }

        let aaaaQuery = buildDNSQueryPacket(txID: 0x1122, qname: "api.myapp.test", qtype: 28)
        let aaaaResponse = DNSPacketCodec.buildResponse(for: aaaaQuery, tld: "test")
        XCTAssertNotNil(aaaaResponse)
        if let aaaaResponse {
            let bytes = [UInt8](aaaaResponse)
            XCTAssertEqual(bytes[7], 1)
            XCTAssertEqual(Array(bytes.suffix(16)), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
        }

        let httpsQuery = buildDNSQueryPacket(txID: 0x2233, qname: "app.test", qtype: 65)
        let httpsResponse = DNSPacketCodec.buildResponse(for: httpsQuery, tld: "test")
        XCTAssertNotNil(httpsResponse)
        if let httpsResponse {
            let bytes = [UInt8](httpsResponse)
            XCTAssertEqual(bytes[3] & 0x0F, 0) // NOERROR
            XCTAssertEqual(bytes[7], 0) // ANCOUNT=0
        }

        let nxQuery = buildDNSQueryPacket(txID: 0x3344, qname: "example.com", qtype: 1)
        let nxResponse = DNSPacketCodec.buildResponse(for: nxQuery, tld: "test")
        XCTAssertNotNil(nxResponse)
        if let nxResponse {
            let bytes = [UInt8](nxResponse)
            // RCODE == 3 (NXDOMAIN)
            XCTAssertEqual(bytes[3] & 0x0F, 3)
            XCTAssertEqual(bytes[7], 0)
        }

        XCTAssertNil(DNSPacketCodec.buildResponse(for: Data([0x00, 0x01]), tld: "test"))
    }

    func testConfigStorePersistenceAndPortAllocation() throws {
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy-home", isDirectory: true))
        let store = ConfigStore(paths: paths)

        let parked = tempRoot.appendingPathComponent("Sites", isDirectory: true).path
        _ = try store.park(path: parked)
        _ = try store.link(name: "Custom App", path: parked)
        _ = try store.setSiteOverride(siteName: "custom-app") {
            $0.https = false
            $0.phpVersion = "8.2"
        }

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.parkedPaths, [URL(fileURLWithPath: parked).standardizedFileURL.path])
        XCTAssertEqual(reloaded.linkedSites["custom-app"], URL(fileURLWithPath: parked).standardizedFileURL.path)
        XCTAssertEqual(reloaded.siteOverrides["custom-app"]?.https, false)
        XCTAssertEqual(reloaded.siteOverrides["custom-app"]?.phpVersion, "8.2")

        var used = Set<Int>()
        let p1 = ConfigStore.allocatePort(for: "app-one", basePort: 4100, existingPorts: &used)
        let p2 = ConfigStore.allocatePort(for: "app-two", basePort: 4100, existingPorts: &used)
        XCTAssertNotEqual(p1, p2)
        XCTAssertTrue(p1 >= 4100 && p2 >= 4100)
    }

    func testPHPManagerDiscoveryAndConfigGeneration() {
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy-php", isDirectory: true))
        let manager = PHPManager(paths: paths)
        let conf = PHPManager.generateFPMConfig(
            version: "8.4",
            socketPath: "/tmp/herdy/php-84.sock",
            pidPath: "/tmp/herdy/php-84.pid",
            errorLogPath: "/tmp/herdy/php-84.log"
        )
        XCTAssertTrue(conf.contains("daemonize = no"))
        XCTAssertTrue(conf.contains("pm = ondemand"))
        XCTAssertTrue(conf.split(separator: "\n").contains("env[PGGSSENCMODE] = disable"))
        XCTAssertTrue(conf.contains("listen = \"/tmp/herdy/php-84.sock\""))

        // Discovery should work cleanly without throwing (on this host Homebrew PHPs exist)
        let installs = manager.discoverInstallations()
        for install in installs {
            XCTAssertFalse(install.version.isEmpty)
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: install.phpBinary))
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: install.phpFpmBinary))
        }
    }

    func testDependencyInstallerPlanIsIdempotent() throws {
        let allInstalled = [
            RequirementStatus(id: "homebrew", name: "Homebrew", installed: true, installedPath: "/opt/homebrew/bin/brew", brewFormula: nil, isRequired: false),
            RequirementStatus(id: "caddy", name: "Caddy", installed: true, installedPath: "/opt/homebrew/bin/caddy", brewFormula: "caddy", isRequired: true),
            RequirementStatus(id: "php", name: "PHP (PHP-FPM)", installed: true, installedPath: "/opt/homebrew/opt/php@8.4/bin/php", brewFormula: "php", isRequired: false)
        ]
        let completePlan = DependencyInstaller.buildInstallPlan(from: allInstalled)
        XCTAssertTrue(completePlan.isComplete)
        XCTAssertEqual(completePlan.missingFormulas, [])
        XCTAssertEqual(completePlan.skippedNames, ["Caddy", "PHP (PHP-FPM)"])

        // Calling installMissing with no missing formulas must be a no-op without invoking brew
        var messages: [String] = []
        try DependencyInstaller.installMissing(plan: completePlan) { messages.append($0) }
        XCTAssertTrue(messages.contains(where: { $0.contains("already installed") }))

        let onlyCaddyMissing = [
            RequirementStatus(id: "homebrew", name: "Homebrew", installed: true, installedPath: "/opt/homebrew/bin/brew", brewFormula: nil, isRequired: false),
            RequirementStatus(id: "caddy", name: "Caddy", installed: false, installedPath: nil, brewFormula: "caddy", isRequired: true),
            RequirementStatus(id: "php", name: "PHP (PHP-FPM)", installed: true, installedPath: "/opt/homebrew/opt/php@8.4/bin/php", brewFormula: "php", isRequired: false)
        ]
        let partialPlan = DependencyInstaller.buildInstallPlan(from: onlyCaddyMissing)
        XCTAssertFalse(partialPlan.isComplete)
        XCTAssertEqual(partialPlan.missingFormulas, ["caddy"])
        XCTAssertEqual(partialPlan.skippedNames, ["PHP (PHP-FPM)"])

        let bothMissing = [
            RequirementStatus(id: "homebrew", name: "Homebrew", installed: true, installedPath: "/opt/homebrew/bin/brew", brewFormula: nil, isRequired: false),
            RequirementStatus(id: "caddy", name: "Caddy", installed: false, installedPath: nil, brewFormula: "caddy", isRequired: true),
            RequirementStatus(id: "php", name: "PHP (PHP-FPM)", installed: false, installedPath: nil, brewFormula: "php", isRequired: false)
        ]
        let fullMissingPlan = DependencyInstaller.buildInstallPlan(from: bothMissing)
        XCTAssertEqual(fullMissingPlan.missingFormulas, ["caddy", "php"])
        XCTAssertEqual(fullMissingPlan.skippedNames, [])

        let resolverCmd = DependencyInstaller.buildResolverShellCommand(tld: "test", dnsPort: 10053)
        XCTAssertEqual(
            resolverCmd,
            "mkdir -p /etc/resolver && printf 'nameserver 127.0.0.1\\nport 10053\\n' > /etc/resolver/test"
        )
    }

    func testServiceCatalogEnvAndConfigBackwardsCompatibility() throws {
        // Every service type should have a category, default port, and non-empty env snippet
        var existing: [ManagedServiceInstance] = []
        for type in ManagedServiceType.allCases {
            let inst = ServiceCatalog.makeInstance(type: type, existingInstances: existing)
            existing.append(inst)
            XCTAssertFalse(inst.id.isEmpty)
            let env = ServiceCatalog.envSnippet(for: inst)
            XCTAssertFalse(env.isEmpty)
        }
        // MinIO and RustFS expose console ports and Web UI URLs
        let minio = existing.first(where: { $0.type == .minio })!
        let rustfs = existing.first(where: { $0.type == .rustfs })!
        XCTAssertNotNil(minio.consolePort)
        XCTAssertNotNil(rustfs.consolePort)
        XCTAssertNotEqual(minio.port, rustfs.port)
        XCTAssertNotNil(ServiceCatalog.webUIURL(for: minio))
        XCTAssertNotNil(ServiceCatalog.webUIURL(for: rustfs))

        // Backwards-compatible decoding of legacy HerdyConfig JSON without managedServices / cloudflareTunnelToken
        let legacyJSON = """
        {
          "tld": "test",
          "parkedPaths": ["/tmp/sites"],
          "linkedSites": {},
          "siteOverrides": {},
          "httpPort": 8080,
          "httpsPort": 8443,
          "dnsPort": 10053,
          "caddyAdminPort": 2019,
          "baseProxyPort": 4100
        }
        """
        let decoded = try JSONDecoder().decode(HerdyConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.httpPort, 8080)
        XCTAssertEqual(decoded.managedServices, [])
        XCTAssertNil(decoded.cloudflareTunnelToken)
    }

    func testDefaultServiceTypeForCategory() {
        for category in ManagedServiceCategory.allCases {
            XCTAssertFalse(category.serviceTypes.isEmpty)
            XCTAssertTrue(category.serviceTypes.allSatisfy { $0.category == category })
            XCTAssertEqual(category.defaultServiceType.category, category)
        }

        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: nil), .mysql)
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .database), .mysql)
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .cacheQueue), .redis)
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .broadcasting), .reverb)
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .search), .meilisearch)
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .storage), .minio)

        let rustfsOnlyAvailability: [ManagedServiceType: ServiceAvailability] = [
            .minio: ServiceAvailability(
                type: .minio,
                installed: false,
                versions: [],
                installStrategy: ServiceCatalog.installStrategy(for: .minio)
            ),
            .rustfs: ServiceAvailability(
                type: .rustfs,
                installed: true,
                versions: [ServiceBinaryVersion(version: "1.0.0", executablePath: "/tmp/rustfs", binDir: "/tmp", source: "Herdy")],
                installStrategy: ServiceCatalog.installStrategy(for: .rustfs)
            ),
        ]
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .storage, availability: rustfsOnlyAvailability), .rustfs)

        var bothStorageAvailability = rustfsOnlyAvailability
        bothStorageAvailability[.minio] = ServiceAvailability(
            type: .minio,
            installed: true,
            versions: [ServiceBinaryVersion(version: "1.0.0", executablePath: "/tmp/minio", binDir: "/tmp", source: "Herdy")],
            installStrategy: ServiceCatalog.installStrategy(for: .minio)
        )
        XCTAssertEqual(ServiceCatalog.defaultServiceType(for: .storage, availability: bothStorageAvailability), .minio)
    }

    func testManagedServiceCommandGeneration() throws {
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("Herdy Services", isDirectory: true))
        try paths.ensureDirectories()
        let manager = ManagedServiceManager(paths: paths)

        // Create fake executables inside paths.binDir so buildLaunchSpec finds binaries cleanly without host dependency
        for bin in ["centrifugo", "meilisearch", "typesense-server", "minio", "rustfs"] {
            let url = paths.binDir.appendingPathComponent(bin)
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let phpFake = tempRoot.appendingPathComponent("fake-php", isDirectory: false)
        try "#!/bin/sh\nexit 0\n".write(to: phpFake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: phpFake.path)
        let phps = [PHPInstallation(version: "8.4", fullVersion: "8.4.25", phpBinary: phpFake.path, phpFpmBinary: phpFake.path, source: "Test")]

        let laravelDir = tempRoot.appendingPathComponent("my-laravel", isDirectory: true)
        try createFiles(in: laravelDir, files: ["artisan": "<?php"])
        let site = DetectedSite(id: "my-laravel", name: "my-laravel", domain: "my-laravel.test", path: laravelDir.path, runtime: .laravel, documentRoot: "public", phpVersion: "8.4")

        // Centrifugo
        let cent = ServiceCatalog.makeInstance(type: .centrifugo, port: 8000)
        let centSpec = try manager.buildLaunchSpec(for: cent, sites: [site], phpInstallations: phps)
        XCTAssertTrue(centSpec.arguments.contains("--port=8000"))
        XCTAssertNotNil(centSpec.configFileContents)

        // Meilisearch
        let meili = ServiceCatalog.makeInstance(type: .meilisearch, port: 7700)
        let meiliSpec = try manager.buildLaunchSpec(for: meili, sites: [site], phpInstallations: phps)
        XCTAssertTrue(meiliSpec.arguments.contains("127.0.0.1:7700"))

        // Typesense
        let ts = ServiceCatalog.makeInstance(type: .typesense, port: 8108)
        let tsSpec = try manager.buildLaunchSpec(for: ts, sites: [site], phpInstallations: phps)
        XCTAssertTrue(tsSpec.arguments.contains("--listen-port=8108"))

        // MinIO
        let minio = ServiceCatalog.makeInstance(type: .minio, port: 9000, consolePort: 9001)
        let minioSpec = try manager.buildLaunchSpec(for: minio, sites: [site], phpInstallations: phps)
        XCTAssertEqual(minioSpec.environment["MINIO_ROOT_USER"], "minioadmin")
        XCTAssertTrue(minioSpec.arguments.contains("127.0.0.1:9001"))

        // RustFS
        let rustfs = ServiceCatalog.makeInstance(type: .rustfs, port: 9002, consolePort: 9003)
        let rustfsSpec = try manager.buildLaunchSpec(for: rustfs, sites: [site], phpInstallations: phps)
        XCTAssertTrue(rustfsSpec.arguments.contains("--console-address"))
        XCTAssertTrue(rustfsSpec.arguments.contains("127.0.0.1:9003"))
        XCTAssertEqual(rustfsSpec.environment["RUSTFS_ACCESS_KEY"], "rustfsadmin")

        // Reverb Project-linked
        let reverbProj = ServiceCatalog.makeInstance(type: .reverb, port: 8081, linkedSiteID: "my-laravel", reverbMode: "project")
        let reverbProjSpec = try manager.buildLaunchSpec(for: reverbProj, sites: [site], phpInstallations: phps)
        XCTAssertEqual(reverbProjSpec.workingDirectory, laravelDir.path)
        XCTAssertTrue(reverbProjSpec.arguments.contains("reverb:start"))

        // Reverb Standalone
        try createFiles(in: paths.reverbRuntimeDir, files: ["artisan": "<?php"])
        let reverbStandalone = ServiceCatalog.makeInstance(type: .reverb, port: 8082, reverbMode: "standalone")
        let reverbStdSpec = try manager.buildLaunchSpec(for: reverbStandalone, sites: [site], phpInstallations: phps)
        XCTAssertEqual(reverbStdSpec.workingDirectory, paths.reverbRuntimeDir.path)
        XCTAssertEqual(reverbStdSpec.environment["REVERB_PORT"], "8082")
    }

    func testLogFileParserAndTruncate() throws {
        let logContent = """
        [2026-11-27 23:45:10] local.ERROR: SQLSTATE[HY000] [2002] Connection refused {"exception":"[object] (PDOException)
        [stacktrace]
        #0 /app/vendor/laravel/framework/Connection.php(123): PDO->__construct()
        #1 /app/public/index.php(52): Kernel->handle()
        "}
        [2026-11-27 23:46:00] local.WARNING: Deprecated driver detected
        [2026-11-27 23:46:12] local.INFO: Cache warmed successfully
        """
        let entries = LogFileWatcher.parseLogText(logContent, source: "my-laravel", filePath: "/tmp/laravel.log")
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].level, .error)
        XCTAssertEqual(entries[0].timestamp, "2026-11-27 23:45:10")
        XCTAssertTrue(entries[0].summary.contains("SQLSTATE"))
        XCTAssertTrue(entries[0].details?.contains("#0 /app/vendor") == true)
        XCTAssertEqual(entries[1].level, .warning)
        XCTAssertEqual(entries[2].level, .info)

        // Truncate verification
        let logFile = tempRoot.appendingPathComponent("app.log")
        try logContent.write(to: logFile, atomically: true, encoding: .utf8)
        try LogFileWatcher.truncateFile(at: logFile.path)
        let after = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertEqual(after, "")
    }

    func testExposeParsersAndCaddyBridge() {
        let stderrLine = "2026-11-27T15:50:00Z INF +--------------------------------------------------------------------------------------------+ https://brave-otter-dev.trycloudflare.com"
        XCTAssertEqual(
            ExposeManager.parseCloudflareURL(from: stderrLine),
            "https://brave-otter-dev.trycloudflare.com"
        )
        XCTAssertNil(ExposeManager.parseCloudflareURL(from: "Starting metrics server on 127.0.0.1:49201"))
        XCTAssertNil(ExposeManager.parseCloudflareURL(from: #"failed to request quick Tunnel: Post "https://api.trycloudflare.com/tunnel": dial tcp"#))
        XCTAssertNil(ExposeManager.parseCloudflareURL(from: "Visit https://www.trycloudflare.com for details"))

        let quickArgs = ExposeManager.cloudflareQuickArguments(configPath: "/tmp/herdy/run/cloudflared-quick.yml", bridgePort: 18400)
        XCTAssertEqual(
            quickArgs,
            ["tunnel", "--config", "/tmp/herdy/run/cloudflared-quick.yml", "--no-autoupdate", "--url", "http://127.0.0.1:18400"]
        )
        XCTAssertFalse(quickArgs.contains("--http-host-header"))
        XCTAssertFalse(quickArgs.contains("--no-tls-verify"))

        XCTAssertTrue(ExposeProvider.cloudflareQuick.usesLocalBridge)
        XCTAssertTrue(ExposeProvider.tailscaleServe.usesLocalBridge)
        XCTAssertTrue(ExposeProvider.tailscaleFunnel.usesLocalBridge)
        XCTAssertFalse(ExposeProvider.cloudflareNamed.usesLocalBridge)

        let tsJSON = """
        {
          "BackendState": "Running",
          "Self": { "DNSName": "macbook.tail1234.ts.net." },
          "CurrentTailnet": { "Name": "tail1234.ts.net" }
        }
        """
        let tsStatus = ExposeManager.parseTailscaleStatusJSON(Data(tsJSON.utf8))
        XCTAssertTrue(tsStatus.running)
        XCTAssertEqual(tsStatus.dnsName, "macbook.tail1234.ts.net")
        XCTAssertEqual(tsStatus.tailnetName, "tail1234.ts.net")

        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy-bridge", isDirectory: true))
        XCTAssertEqual(paths.cloudflaredQuickConfigPath.lastPathComponent, "cloudflared-quick.yml")
        let phpManager = PHPManager(paths: paths)
        let site = DetectedSite(id: "app", name: "app", domain: "app.test", path: "/tmp/app", runtime: .laravel, documentRoot: "public", phpVersion: "8.4")
        let viteSite = DetectedSite(id: "web", name: "web", domain: "web.test", path: "/tmp/web", runtime: .vite, documentRoot: ".", port: 4100)
        let nextSite = DetectedSite(id: "next", name: "next", domain: "next.test", path: "/tmp/next", runtime: .nextjs, documentRoot: ".", port: 4101)
        let config = HerdyConfig()
        let caddyfile = CaddyManager.generateCaddyfile(
            config: config,
            sites: [site, viteSite, nextSite],
            phpManager: phpManager
        )
        let phpBridge = CaddyManager.generateExposeCaddyfile(site: site, port: 18400, config: config, phpManager: phpManager)
        let viteBridge = CaddyManager.generateExposeCaddyfile(site: viteSite, port: 18401, config: config, phpManager: phpManager)
        let nextBridge = CaddyManager.generateExposeCaddyfile(site: nextSite, port: 18402, config: config, phpManager: phpManager)
        XCTAssertTrue(phpBridge.contains("    admin off\n    persist_config off\n    auto_https off"))
        XCTAssertTrue(phpBridge.contains("http://:18400 {\n    bind 127.0.0.1"))
        XCTAssertTrue(phpBridge.contains("php_fastcgi"))
        XCTAssertTrue(viteBridge.contains("http://:18401 {\n    bind 127.0.0.1"))
        XCTAssertTrue(viteBridge.contains("header_up Host 127.0.0.1:4100"))
        XCTAssertTrue(nextBridge.contains("http://:18402 {\n    bind 127.0.0.1"))
        XCTAssertTrue(nextBridge.contains("header_up Host 127.0.0.1:4101"))
        XCTAssertFalse(caddyfile.contains("18400"))
        XCTAssertTrue(caddyfile.contains("https://web.test {\n    tls internal\n    encode gzip zstd\n    reverse_proxy 127.0.0.1:4100\n"))
        XCTAssertTrue(caddyfile.contains("https://next.test {\n    tls internal\n    encode gzip zstd\n    reverse_proxy 127.0.0.1:4101\n"))
    }

    func testCloudflaredPublishesURLFromImmediateOutput() async throws {
        let manager = ExposeManager()
        defer { manager.stopAll() }
        let url = "https://brave-otter-dev.trycloudflare.com"
        let published = expectation(description: "Quick Tunnel URL published")
        published.assertForOverFulfill = false
        manager.onSessionsChanged = { sessions in
            if sessions.first?.publicURL == url {
                published.fulfill()
            }
        }
        let session = ExposeSession(
            id: "immediate-url", siteID: "site", siteDomain: "site.test",
            provider: .cloudflareQuick, publicURL: nil, state: .starting
        )

        _ = try manager.launchCloudflared(
            binary: "/bin/sh",
            arguments: ["-c", "printf '%s\\n' \"$1\"; exec /bin/sleep 30", "cloudflared-test", url],
            session: session,
            bridge: nil
        )

        await fulfillment(of: [published], timeout: 3)
        XCTAssertEqual(manager.sessions().first?.publicURL, url)
    }

    func testTailscaleSharingConfigIdentifiesOccupiedPortsAndOwnedRoute() throws {
        let json = """
        {
          "TCP": {"443": {"HTTPS": true}, "8443": {"TCPForward": "127.0.0.1:8080"}},
          "Web": {"mac.tailnet.ts.net:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:18400"}}}},
          "Foreground": {"other": {"TCP": {"10000": {"HTTPS": true}}}}
        }
        """
        let config = try JSONDecoder().decode(ExposeManager.TailscaleServeConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.usedPorts, [443, 8443, 10000])
        XCTAssertTrue(config.proxies(on: 443, to: 18400))
        XCTAssertFalse(config.proxies(on: 443, to: 18401))
        XCTAssertFalse(config.proxies(on: 8443, to: 18400))
    }

    func testExposeBridgesKeepIndependentSitesAlive() async throws {
        guard ProcessInfo.processInfo.environment["HERDY_TEST_LIVE_EXPOSE"] == "1" else {
            throw XCTSkip("Set HERDY_TEST_LIVE_EXPOSE=1 to run the local Caddy and PHP-FPM integration test.")
        }
        let mainRoot = URL(fileURLWithPath: "/tmp/herdy-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mainRoot) }
        let paths = HerdyPaths(rootDir: mainRoot)
        let mainCaddy = CaddyManager(paths: paths)
        let mainPHP = PHPManager(paths: paths)
        let installations = mainPHP.discoverInstallations()
        let php = try XCTUnwrap(installations.first)
        defer { mainPHP.stopAllPools() }
        try mainPHP.startPool(for: php)
        try createFiles(in: tempRoot, files: [
            "first/index.php": "<?php echo 'first bridge';",
            "second/index.html": "second bridge"
        ])
        let phpSite = DetectedSite(
            id: "first", name: "first", domain: "first.test", path: tempRoot.appendingPathComponent("first").path,
            runtime: .php, documentRoot: ".", phpVersion: php.version
        )
        let staticSite = DetectedSite(
            id: "second", name: "second", domain: "second.test", path: tempRoot.appendingPathComponent("second").path,
            runtime: .staticSite, documentRoot: "."
        )

        let config = HerdyConfig()
        let original = try mainCaddy.writeCaddyfile(config: config, sites: [phpSite], phpManager: mainPHP)
        let gui = ExposeManager(paths: paths)
        let cli = ExposeManager(paths: paths)
        defer {
            gui.stopAll()
            cli.stopAll()
        }
        func start(_ site: DetectedSite, in manager: ExposeManager, caddy: CaddyManager) throws -> Int {
            let bridge = try ExposeBridge(
                site: site, config: config, caddyManager: caddy, phpInstallations: installations
            )
            let session = ExposeSession(
                id: site.id, siteID: site.id, siteDomain: site.domain, provider: .cloudflareQuick,
                publicURL: nil, state: .starting, bridgePort: bridge.port
            )
            _ = try manager.launchCloudflared(binary: "/bin/sleep", arguments: ["30"], session: session, bridge: bridge)
            return bridge.port
        }

        let firstPort = try start(phpSite, in: gui, caddy: mainCaddy)
        let secondPort = try start(staticSite, in: cli, caddy: CaddyManager(paths: paths))
        let firstBody = try await readExposeBridge(on: firstPort)
        let secondBody = try await readExposeBridge(on: secondPort)
        XCTAssertNotEqual(firstPort, secondPort)
        XCTAssertEqual(firstBody, "first bridge")
        XCTAssertEqual(secondBody, "second bridge")

        gui.stopExpose(sessionID: phpSite.id)

        XCTAssertTrue(gui.sessions().isEmpty)
        XCTAssertEqual(cli.sessions().count, 1)
        let survivingBody = try await readExposeBridge(on: secondPort)
        XCTAssertEqual(survivingBody, "second bridge")
        XCTAssertTrue(mainPHP.isPoolRunning(version: php.version))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainPHP.socketPath(for: php.version)))
        XCTAssertEqual(try String(contentsOf: paths.caddyfilePath, encoding: .utf8), original)
    }

    private func readExposeBridge(on port: Int) async throws -> String {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return String(decoding: data, as: UTF8.self)
    }

    func testRuntimeManagerParsingRecipesAndDefaults() throws {
        // 1. Node.js version parsing
        let nodeParsed = RuntimeManager.parseNodeVersion("v22.14.0\n")
        XCTAssertEqual(nodeParsed?.version, "22")
        XCTAssertEqual(nodeParsed?.fullVersion, "22.14.0")
        XCTAssertNil(RuntimeManager.parseNodeVersion("not-a-version"))
        XCTAssertNil(RuntimeManager.parseNodeVersion(""))

        // 2. Bun version parsing
        let bunParsed = RuntimeManager.parseBunVersion("1.2.4\n")
        XCTAssertEqual(bunParsed?.version, "1.2")
        XCTAssertEqual(bunParsed?.fullVersion, "1.2.4")

        // 3. Python version parsing
        let pyParsed = RuntimeManager.parsePythonVersion("Python 3.13.2\n")
        XCTAssertEqual(pyParsed?.version, "3.13")
        XCTAssertEqual(pyParsed?.fullVersion, "3.13.2")

        // 4. Version comparison
        XCTAssertGreaterThan(RuntimeManager.compareVersions("22.14.0", "20.18.0"), 0)
        XCTAssertGreaterThan(RuntimeManager.compareVersions("20.18.0", "18.20.4"), 0)
        XCTAssertGreaterThan(RuntimeManager.compareVersions("3.13.2", "3.12.7"), 0)
        XCTAssertGreaterThan(RuntimeManager.compareVersions("3.12.7", "3.9.1"), 0)

        // 5. Install recipes exist for every runtime kind
        for kind in ManagedRuntimeKind.allCases {
            XCTAssertFalse(RuntimeManager.installRecipes(for: kind).isEmpty, "Missing recipes for \(kind)")
        }

        // 6. Recipe matching
        let nodeRecipes = RuntimeManager.installRecipes(for: .node)
        let node22Recipe = nodeRecipes.first(where: { $0.matchVersion == "22" })!
        let node20Recipe = nodeRecipes.first(where: { $0.matchVersion == "20" })!
        let nodeInstallations = [
            RuntimeInstallation(
                kind: .node,
                version: "22",
                fullVersion: "22.14.0",
                binaryPath: "/opt/homebrew/opt/node@22/bin/node",
                binDir: "/opt/homebrew/opt/node@22/bin",
                source: "Homebrew (node@22)"
            ),
            RuntimeInstallation(
                kind: .node,
                version: "18",
                fullVersion: "18.20.4",
                binaryPath: "/Users/dev/.nvm/versions/node/v18.20.4/bin/node",
                binDir: "/Users/dev/.nvm/versions/node/v18.20.4/bin",
                source: "nvm"
            )
        ]
        XCTAssertTrue(RuntimeManager.isRecipeInstalled(node22Recipe, installations: nodeInstallations))
        XCTAssertFalse(RuntimeManager.isRecipeInstalled(node20Recipe, installations: nodeInstallations))

        let pythonRecipes = RuntimeManager.installRecipes(for: .python)
        let py313Recipe = pythonRecipes.first(where: { $0.matchVersion == "3.13" })!
        let py312Recipe = pythonRecipes.first(where: { $0.matchVersion == "3.12" })!
        let pythonInstallations = [
            RuntimeInstallation(
                kind: .python,
                version: "3.13",
                fullVersion: "3.13.2",
                binaryPath: "/opt/homebrew/opt/python@3.13/bin/python3",
                binDir: "/opt/homebrew/opt/python@3.13/bin",
                source: "Homebrew (python@3.13)"
            )
        ]
        XCTAssertTrue(RuntimeManager.isRecipeInstalled(py313Recipe, installations: pythonInstallations))
        XCTAssertFalse(RuntimeManager.isRecipeInstalled(py312Recipe, installations: pythonInstallations))

        // 7. Default resolution (fullVersion, short version, fallback to first)
        var config = HerdyConfig()
        XCTAssertEqual(
            RuntimeManager.resolvePreferredInstallation(for: .node, config: config, installations: nodeInstallations)?.fullVersion,
            "22.14.0"
        )
        config.setGlobalRuntimeVersion("18", for: .node)
        XCTAssertEqual(
            RuntimeManager.resolvePreferredInstallation(for: .node, config: config, installations: nodeInstallations)?.fullVersion,
            "18.20.4"
        )
        config.setGlobalRuntimeVersion("22.14.0", for: .node)
        XCTAssertEqual(
            RuntimeManager.resolvePreferredInstallation(for: .node, config: config, installations: nodeInstallations)?.fullVersion,
            "22.14.0"
        )

        // 8. HerdyConfig backwards-compatible decoding & round-trip encoding
        let legacyJSON = """
        {
          "tld": "test",
          "parkedPaths": [],
          "linkedSites": {},
          "siteOverrides": {}
        }
        """
        let legacyDecoded = try JSONDecoder().decode(HerdyConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacyDecoded.globalNodeVersion)
        XCTAssertNil(legacyDecoded.globalBunVersion)
        XCTAssertNil(legacyDecoded.globalPythonVersion)

        config.globalBunVersion = "1.2.4"
        config.globalPythonVersion = "3.13.2"
        let encoded = try JSONEncoder().encode(config)
        let roundTripped = try JSONDecoder().decode(HerdyConfig.self, from: encoded)
        XCTAssertEqual(roundTripped.globalNodeVersion, "22.14.0")
        XCTAssertEqual(roundTripped.globalBunVersion, "1.2.4")
        XCTAssertEqual(roundTripped.globalPythonVersion, "3.13.2")

        // 9. Discovery smoke check
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy-runtimes", isDirectory: true))
        let manager = RuntimeManager(paths: paths)
        let discovered = manager.discoverAll()
        for kind in ManagedRuntimeKind.allCases {
            for item in discovered[kind] ?? [] {
                XCTAssertFalse(item.version.isEmpty)
                XCTAssertFalse(item.fullVersion.isEmpty)
                XCTAssertTrue(FileManager.default.isExecutableFile(atPath: item.binaryPath))
            }
        }
    }

    func testReleaseRepositoryParsing() {
        XCTAssertEqual(ReleaseRepository.parse("alHasandev/herdy"), "alHasandev/herdy")
        XCTAssertEqual(ReleaseRepository.parse("https://github.com/alHasandev/herdy.git"), "alHasandev/herdy")
        XCTAssertEqual(ReleaseRepository.parse("https://github.com/alHasandev/herdy/"), "alHasandev/herdy")
        XCTAssertEqual(ReleaseRepository.parse("git@github.com:alHasandev/herdy.git"), "alHasandev/herdy")
        XCTAssertEqual(ReleaseRepository.parse("ssh://git@github.com/alHasandev/herdy.git"), "alHasandev/herdy")

        XCTAssertNil(ReleaseRepository.parse(""))
        XCTAssertNil(ReleaseRepository.parse("alHasandev"))
        XCTAssertNil(ReleaseRepository.parse("alHasandev/herdy/extra"))
        XCTAssertNil(ReleaseRepository.parse("https://example.com/alHasandev/herdy"))
        XCTAssertNil(ReleaseRepository.parse("../herdy"))
    }

    func testReleaseUpdateComparatorAndArchitecture() {
        let installed = InstalledBuild(
            version: "0.1.0",
            buildNumber: 9,
            commit: "9f68ff01147daf8186e13ccfb44903905d9ccee6",
            arch: "arm64"
        )
        let url = URL(string: "https://github.com/alHasandev/herdy/releases/download/v0.1.0-build.10/Herdy-0.1.0.dmg")!

        let sameCommit = ReleaseBuild(
            version: "0.1.0",
            buildNumber: 9,
            commit: "9f68ff01147daf8186e13ccfb44903905d9ccee6",
            tagName: "v0.1.0-build.9",
            arch: "arm64",
            assetName: "Herdy-0.1.0.dmg",
            downloadURL: url,
            checksumURL: nil,
            sha256: nil,
            releasePageURL: nil
        )
        XCTAssertFalse(ReleaseUpdateComparator.isUpdateAvailable(installed: installed, available: sameCommit))

        let newerBuild = ReleaseBuild(
            version: "0.1.0",
            buildNumber: 10,
            commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            tagName: "v0.1.0-build.10",
            arch: "arm64",
            assetName: "Herdy-0.1.0.dmg",
            downloadURL: url,
            checksumURL: nil,
            sha256: nil,
            releasePageURL: nil
        )
        XCTAssertTrue(ReleaseUpdateComparator.isUpdateAvailable(installed: installed, available: newerBuild))

        let olderBuild = ReleaseBuild(
            version: "0.1.0",
            buildNumber: 8,
            commit: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            tagName: "v0.1.0-build.8",
            arch: "arm64",
            assetName: "Herdy-0.1.0.dmg",
            downloadURL: url,
            checksumURL: nil,
            sha256: nil,
            releasePageURL: nil
        )
        XCTAssertFalse(ReleaseUpdateComparator.isUpdateAvailable(installed: installed, available: olderBuild))

        let newerVersion = ReleaseBuild(
            version: "0.2.0",
            buildNumber: 1,
            commit: "cccccccccccccccccccccccccccccccccccccccc",
            tagName: "v0.2.0-build.1",
            arch: "arm64",
            assetName: "Herdy-0.2.0.dmg",
            downloadURL: url,
            checksumURL: nil,
            sha256: nil,
            releasePageURL: nil
        )
        XCTAssertTrue(ReleaseUpdateComparator.isUpdateAvailable(installed: installed, available: newerVersion))

        let olderVersion = ReleaseBuild(
            version: "0.0.9",
            buildNumber: 99,
            commit: "dddddddddddddddddddddddddddddddddddddddd",
            tagName: "v0.0.9-build.99",
            arch: "arm64",
            assetName: "Herdy-0.0.9.dmg",
            downloadURL: url,
            checksumURL: nil,
            sha256: nil,
            releasePageURL: nil
        )
        XCTAssertFalse(ReleaseUpdateComparator.isUpdateAvailable(installed: installed, available: olderVersion))

        XCTAssertTrue(ReleaseUpdateComparator.isArchitectureCompatible(installedArch: "arm64", releaseArch: nil))
        XCTAssertTrue(ReleaseUpdateComparator.isArchitectureCompatible(installedArch: "arm64", releaseArch: "universal"))
        XCTAssertTrue(ReleaseUpdateComparator.isArchitectureCompatible(installedArch: "arm64", releaseArch: "arm64"))
        XCTAssertFalse(ReleaseUpdateComparator.isArchitectureCompatible(installedArch: "arm64", releaseArch: "x86_64"))
    }

    func testReleaseFeedParserWithManifestAndFallback() throws {
        let shaHex = String(repeating: "a", count: 64)
        let releaseJSON = """
        {
          "tag_name": "v0.1.0-build.10",
          "draft": false,
          "html_url": "https://github.com/alHasandev/herdy/releases/tag/v0.1.0-build.10",
          "assets": [
            {
              "name": "Herdy-0.1.0.dmg",
              "url": "https://api.github.com/repos/alHasandev/herdy/releases/assets/101",
              "browser_download_url": "https://github.com/alHasandev/herdy/releases/download/v0.1.0-build.10/Herdy-0.1.0.dmg",
              "digest": "sha256:\(shaHex)"
            },
            {
              "name": "Herdy-0.1.0.dmg.sha256",
              "url": "https://api.github.com/repos/alHasandev/herdy/releases/assets/102",
              "browser_download_url": "https://github.com/alHasandev/herdy/releases/download/v0.1.0-build.10/Herdy-0.1.0.dmg.sha256"
            },
            {
              "name": "herdy-release.json",
              "url": "https://api.github.com/repos/alHasandev/herdy/releases/assets/103",
              "browser_download_url": "https://github.com/alHasandev/herdy/releases/download/v0.1.0-build.10/herdy-release.json"
            }
          ]
        }
        """

        let parsed = try ReleaseFeedParser.parseGitHubReleaseJSON(Data(releaseJSON.utf8))
        XCTAssertEqual(parsed.tagName, "v0.1.0-build.10")
        XCTAssertNotNil(parsed.manifestAssetURL)
        XCTAssertEqual(parsed.manifestAssetAPIURL?.absoluteString, "https://api.github.com/repos/alHasandev/herdy/releases/assets/103")

        let manifestIntBuild = """
        {
          "version": "0.1.0",
          "build": 10,
          "commit": "1234567890abcdef1234567890abcdef12345678",
          "arch": "arm64",
          "asset": "Herdy-0.1.0.dmg",
          "sha256": "\(shaHex.uppercased())"
        }
        """
        let resolvedFromInt = try ReleaseFeedParser.resolveRelease(from: parsed, manifestData: Data(manifestIntBuild.utf8))
        XCTAssertEqual(resolvedFromInt.version, "0.1.0")
        XCTAssertEqual(resolvedFromInt.buildNumber, 10)
        XCTAssertEqual(resolvedFromInt.commit, "1234567890abcdef1234567890abcdef12345678")
        XCTAssertEqual(resolvedFromInt.arch, "arm64")
        XCTAssertEqual(resolvedFromInt.sha256, shaHex)
        XCTAssertEqual(resolvedFromInt.downloadAPIURL?.absoluteString, "https://api.github.com/repos/alHasandev/herdy/releases/assets/101")
        XCTAssertEqual(resolvedFromInt.checksumAPIURL?.absoluteString, "https://api.github.com/repos/alHasandev/herdy/releases/assets/102")
        XCTAssertEqual(resolvedFromInt.label, "0.1.0 (build 10)")

        let manifestStringBuild = """
        {
          "version": "0.1.0",
          "build": "10",
          "asset": "Herdy-0.1.0.dmg"
        }
        """
        let resolvedFromString = try ReleaseFeedParser.resolveRelease(from: parsed, manifestData: Data(manifestStringBuild.utf8))
        XCTAssertEqual(resolvedFromString.buildNumber, 10)
        XCTAssertEqual(resolvedFromString.sha256, shaHex)

        let fallback = try ReleaseFeedParser.resolveRelease(from: parsed, manifestData: nil)
        XCTAssertEqual(fallback.version, "0.1.0")
        XCTAssertEqual(fallback.buildNumber, 10)
        XCTAssertEqual(fallback.sha256, shaHex)
        XCTAssertEqual(fallback.downloadAPIURL?.absoluteString, "https://api.github.com/repos/alHasandev/herdy/releases/assets/101")
        XCTAssertEqual(fallback.checksumAPIURL?.absoluteString, "https://api.github.com/repos/alHasandev/herdy/releases/assets/102")
        XCTAssertNotNil(fallback.checksumURL)
    }

    func testReleaseFeedParserRejectsDraftsAndDisallowedURLs() {
        let draftJSON = """
        {
          "tag_name": "v0.1.0-build.10",
          "draft": true,
          "assets": []
        }
        """
        XCTAssertThrowsError(try ReleaseFeedParser.parseGitHubReleaseJSON(Data(draftJSON.utf8)))

        let httpAssetJSON = """
        {
          "tag_name": "v0.1.0-build.10",
          "draft": false,
          "assets": [
            {
              "name": "Herdy-0.1.0.dmg",
              "browser_download_url": "http://github.com/alHasandev/herdy/releases/download/v0.1.0-build.10/Herdy-0.1.0.dmg"
            }
          ]
        }
        """
        XCTAssertThrowsError(try ReleaseFeedParser.parseGitHubReleaseJSON(Data(httpAssetJSON.utf8)))

        let evilHostJSON = """
        {
          "tag_name": "v0.1.0-build.10",
          "draft": false,
          "assets": [
            {
              "name": "Herdy-0.1.0.dmg",
              "browser_download_url": "https://evil.example.com/Herdy-0.1.0.dmg"
            }
          ]
        }
        """
        XCTAssertThrowsError(try ReleaseFeedParser.parseGitHubReleaseJSON(Data(evilHostJSON.utf8)))
    }

    func testReleaseChecksumParsingAndFileHashing() throws {
        let expected = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertEqual(
            try ReleaseFeedParser.parseSHA256Checksum("\(expected.uppercased())  Herdy-0.1.0.dmg\n", expectedFilename: "Herdy-0.1.0.dmg"),
            expected
        )
        XCTAssertEqual(
            try ReleaseFeedParser.parseSHA256Checksum(expected),
            expected
        )
        XCTAssertThrowsError(
            try ReleaseFeedParser.parseSHA256Checksum("\(expected)  Other.dmg", expectedFilename: "Herdy-0.1.0.dmg")
        )
        XCTAssertThrowsError(
            try ReleaseFeedParser.parseSHA256Checksum("abcd1234  Herdy-0.1.0.dmg", expectedFilename: "Herdy-0.1.0.dmg")
        )

        let sampleURL = tempRoot.appendingPathComponent("sample.bin")
        let sampleData = Data("herdy-release".utf8)
        try sampleData.write(to: sampleURL)
        let computed = try ReleaseChecksum.sha256Hex(ofFileAt: sampleURL)
        XCTAssertEqual(computed, "57da64f8db359ad1033df7c0d679665055ea9e819a7b6c10fc3c88d474da3f91")

        let emptyURL = tempRoot.appendingPathComponent("empty.bin")
        try Data().write(to: emptyURL)
        XCTAssertEqual(try ReleaseChecksum.sha256Hex(ofFileAt: emptyURL), expected)

        let multiChunkURL = tempRoot.appendingPathComponent("large.bin")
        let largeData = Data(repeating: 0xAB, count: 150_000)
        try largeData.write(to: multiChunkURL)
        XCTAssertEqual(try ReleaseChecksum.sha256Hex(ofFileAt: multiChunkURL).count, 64)
        XCTAssertEqual(
            try ReleaseChecksum.sha256Hex(ofFileAt: multiChunkURL),
            try ReleaseChecksum.sha256Hex(ofFileAt: multiChunkURL)
        )
    }

    func testGitHubReleaseClientAuthTokenAndAssetRequests() throws {
        XCTAssertEqual(
            GitHubReleaseClient.resolveAuthToken(environment: [
                "HERDY_GITHUB_TOKEN": " herdy-tok ",
                "GH_TOKEN": "gh-tok",
                "GITHUB_TOKEN": "github-tok"
            ]),
            "herdy-tok"
        )
        XCTAssertEqual(
            GitHubReleaseClient.resolveAuthToken(environment: [
                "HERDY_GITHUB_TOKEN": "   ",
                "GH_TOKEN": "gh-tok",
                "GITHUB_TOKEN": "github-tok"
            ]),
            "gh-tok"
        )
        XCTAssertEqual(
            GitHubReleaseClient.resolveAuthToken(environment: [
                "GITHUB_TOKEN": "github-tok"
            ]),
            "github-tok"
        )

        let downloadURL = URL(string: "https://github.com/alHasandev/herdy/releases/download/v0.1.0-build.10/Herdy-0.1.0.dmg")!
        let apiURL = URL(string: "https://api.github.com/repos/alHasandev/herdy/releases/assets/101")!

        let authed = try GitHubReleaseClient.makeAssetRequest(downloadURL: downloadURL, apiURL: apiURL, token: "secret-token")
        XCTAssertEqual(authed.url, apiURL)
        XCTAssertEqual(authed.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
        XCTAssertEqual(authed.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")

        let unauthed = try GitHubReleaseClient.makeAssetRequest(downloadURL: downloadURL, apiURL: apiURL, token: nil)
        XCTAssertEqual(unauthed.url, downloadURL)
        XCTAssertNil(unauthed.value(forHTTPHeaderField: "Authorization"))
    }

    func testReleaseFeedParserResolvesStandaloneManifestAndRejectsUnsafeAsset() throws {
        let shaHex = String(repeating: "b", count: 64)
        let manifest = """
        {
          "version": "0.3.5",
          "build": 96,
          "commit": "7720a33d36e5490bd2b5834ea5827d61bd7fb8bc",
          "arch": "arm64",
          "asset": "Herdy-0.3.5.dmg",
          "sha256": "\(shaHex.uppercased())"
        }
        """

        let pinned = try ReleaseFeedParser.resolveRelease(
            fromManifestData: Data(manifest.utf8),
            repository: "alHasandev/herdy",
            tagName: "v0.3.5-build.96"
        )
        XCTAssertEqual(pinned.tagName, "v0.3.5-build.96")
        XCTAssertEqual(pinned.sha256, shaHex)
        XCTAssertEqual(
            pinned.downloadURL.absoluteString,
            "https://github.com/alHasandev/herdy/releases/download/v0.3.5-build.96/Herdy-0.3.5.dmg"
        )
        XCTAssertEqual(
            pinned.checksumURL?.absoluteString,
            "https://github.com/alHasandev/herdy/releases/download/v0.3.5-build.96/Herdy-0.3.5.dmg.sha256"
        )
        XCTAssertEqual(
            pinned.releasePageURL?.absoluteString,
            "https://github.com/alHasandev/herdy/releases/tag/v0.3.5-build.96"
        )
        XCTAssertNil(pinned.downloadAPIURL)
        XCTAssertNil(pinned.checksumAPIURL)

        let unpinned = try ReleaseFeedParser.resolveRelease(
            fromManifestData: Data(manifest.utf8),
            repository: "alHasandev/herdy",
            tagName: nil
        )
        XCTAssertEqual(unpinned.tagName, "v0.3.5-build.96")
        XCTAssertEqual(
            unpinned.downloadURL.absoluteString,
            "https://github.com/alHasandev/herdy/releases/latest/download/Herdy-0.3.5.dmg"
        )
        XCTAssertEqual(
            unpinned.releasePageURL?.absoluteString,
            "https://github.com/alHasandev/herdy/releases/latest"
        )

        for unsafeAsset in ["../evil.dmg", "dir/Herdy.dmg"] {
            let badManifest = """
            {
              "version": "0.3.5",
              "build": 96,
              "asset": "\(unsafeAsset)"
            }
            """
            XCTAssertThrowsError(
                try ReleaseFeedParser.resolveRelease(
                    fromManifestData: Data(badManifest.utf8),
                    repository: "alHasandev/herdy"
                )
            ) { error in
                guard case ReleaseUpdateError.invalidReleaseData = error else {
                    return XCTFail("Expected invalidReleaseData, got \(error)")
                }
            }
        }
    }

    func testRuntimeManagerUninstallPlansMatchingAndSafeExecution() throws {
        let tempHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy-home", isDirectory: true))
        try paths.ensureDirectories()
        let manager = RuntimeManager(paths: paths)

        // 1. Homebrew uninstall plans (versioned, unversioned, symlink-independent fallback)
        let brewPhp84 = RuntimeInstallation(
            kind: .php,
            version: "8.4",
            fullVersion: "8.4.5",
            binaryPath: "/opt/homebrew/opt/php/bin/php",
            binDir: "/opt/homebrew/opt/php/bin",
            source: "Homebrew"
        )
        let brewPhp83 = RuntimeInstallation(
            kind: .php,
            version: "8.3",
            fullVersion: "8.3.18",
            binaryPath: "/opt/homebrew/opt/php@8.3/bin/php",
            binDir: "/opt/homebrew/opt/php@8.3/bin",
            source: "Homebrew (php@8.3)"
        )
        let brewNode22 = RuntimeInstallation(
            kind: .node,
            version: "22",
            fullVersion: "22.14.0",
            binaryPath: "/opt/homebrew/opt/node@22/bin/node",
            binDir: "/opt/homebrew/opt/node@22/bin",
            source: "Homebrew (node@22)"
        )
        let brewBun = RuntimeInstallation(
            kind: .bun,
            version: "1.2",
            fullVersion: "1.2.4",
            binaryPath: "/opt/homebrew/opt/bun/bin/bun",
            binDir: "/opt/homebrew/opt/bun/bin",
            source: "Homebrew"
        )
        let brewPython313Fallback = RuntimeInstallation(
            kind: .python,
            version: "3.13",
            fullVersion: "3.13.2",
            binaryPath: "/nonexistent/homebrew/bin/python3",
            binDir: "/nonexistent/homebrew/bin",
            source: "Homebrew"
        )
        let brewPython313Opt = RuntimeInstallation(
            kind: .python,
            version: "3.13",
            fullVersion: "3.13.2",
            binaryPath: "/opt/homebrew/opt/python@3.13/bin/python3",
            binDir: "/opt/homebrew/opt/python@3.13/bin",
            source: "Homebrew (python@3.13)"
        )

        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewPhp84)?.method, .homebrew(formula: "php"))
        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewPhp84)?.commandPreview, "brew uninstall php")
        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewPhp83)?.method, .homebrew(formula: "php@8.3"))
        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewNode22)?.method, .homebrew(formula: "node@22"))
        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewBun)?.method, .homebrew(formula: "bun"))
        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewPython313Fallback)?.method, .homebrew(formula: "python@3.13"))
        XCTAssertEqual(RuntimeManager.uninstallPlan(for: brewPython313Opt)?.method, .homebrew(formula: "python@3.13"))

        // 2. Official Bun (~/.bun) and Herdy Bin
        let bunDir = tempHome.appendingPathComponent(".bun", isDirectory: true)
        let officialBunBin = bunDir.appendingPathComponent("bin/bun")
        try createFiles(in: bunDir, files: ["bin/bun": "#!/bin/sh\nexit 0\n"])
        let officialBun = RuntimeInstallation(
            kind: .bun,
            version: "1.2",
            fullVersion: "1.2.4",
            binaryPath: officialBunBin.path,
            binDir: bunDir.appendingPathComponent("bin").path,
            source: "Bun (~/.bun)"
        )
        let officialBunPlan = RuntimeManager.uninstallPlan(for: officialBun, homeDirectory: tempHome.path)
        XCTAssertEqual(officialBunPlan?.method, .removeDirectory(path: bunDir.path))
        XCTAssertEqual(officialBunPlan?.commandPreview, "rm -rf ~/.bun")

        let herdyBun = paths.binDir.appendingPathComponent("bun")
        let herdyBunx = paths.binDir.appendingPathComponent("bunx")
        try createFiles(in: paths.binDir, files: [
            "bun": "#!/bin/sh\nexit 0\n",
            "bunx": "#!/bin/sh\nexit 0\n"
        ])
        let herdyBunInstall = RuntimeInstallation(
            kind: .bun,
            version: "1.2",
            fullVersion: "1.2.4",
            binaryPath: herdyBun.path,
            binDir: paths.binDir.path,
            source: "Herdy Bin"
        )
        let herdyBunPlan = RuntimeManager.uninstallPlan(
            for: herdyBunInstall,
            homeDirectory: tempHome.path,
            herdyBinDir: paths.binDir.path
        )
        XCTAssertEqual(herdyBunPlan?.method, .removeFiles(paths: [herdyBun.path, herdyBunx.path]))

        // 3. Version managers
        let nvmNode = RuntimeInstallation(
            kind: .node,
            version: "20",
            fullVersion: "20.18.0",
            binaryPath: "\(tempHome.path)/.nvm/versions/node/v20.18.0/bin/node",
            binDir: "\(tempHome.path)/.nvm/versions/node/v20.18.0/bin",
            source: "nvm"
        )
        let nvmPlan = RuntimeManager.uninstallPlan(for: nvmNode, homeDirectory: tempHome.path)
        XCTAssertEqual(nvmPlan?.commandPreview, "nvm uninstall v20.18.0")
        if case .shellScript(let script)? = nvmPlan?.method {
            XCTAssertTrue(script.contains("nvm uninstall v20.18.0"))
        } else {
            XCTFail("Expected shellScript uninstall method for nvm")
        }

        let fnmNode = RuntimeInstallation(
            kind: .node,
            version: "22",
            fullVersion: "22.14.0",
            binaryPath: "\(tempHome.path)/.local/share/fnm/node-versions/v22.14.0/installation/bin/node",
            binDir: "\(tempHome.path)/.local/share/fnm/node-versions/v22.14.0/installation/bin",
            source: "fnm"
        )
        XCTAssertEqual(
            RuntimeManager.uninstallPlan(for: fnmNode, homeDirectory: tempHome.path)?.method,
            .command(executable: "fnm", arguments: ["uninstall", "v22.14.0"])
        )

        let miseNode = RuntimeInstallation(
            kind: .node,
            version: "22",
            fullVersion: "22.14.0",
            binaryPath: "\(tempHome.path)/.local/share/mise/installs/node/22.14.0/bin/node",
            binDir: "\(tempHome.path)/.local/share/mise/installs/node/22.14.0/bin",
            source: "mise"
        )
        XCTAssertEqual(
            RuntimeManager.uninstallPlan(for: miseNode, homeDirectory: tempHome.path)?.method,
            .command(executable: "mise", arguments: ["uninstall", "node@22.14.0"])
        )

        let asdfNode = RuntimeInstallation(
            kind: .node,
            version: "20",
            fullVersion: "20.18.0",
            binaryPath: "\(tempHome.path)/.asdf/installs/nodejs/20.18.0/bin/node",
            binDir: "\(tempHome.path)/.asdf/installs/nodejs/20.18.0/bin",
            source: "asdf"
        )
        XCTAssertEqual(
            RuntimeManager.uninstallPlan(for: asdfNode, homeDirectory: tempHome.path)?.method,
            .command(executable: "asdf", arguments: ["uninstall", "nodejs", "20.18.0"])
        )

        let pyenvPython = RuntimeInstallation(
            kind: .python,
            version: "3.12",
            fullVersion: "3.12.7",
            binaryPath: "\(tempHome.path)/.pyenv/versions/3.12.7/bin/python3",
            binDir: "\(tempHome.path)/.pyenv/versions/3.12.7/bin",
            source: "pyenv"
        )
        XCTAssertEqual(
            RuntimeManager.uninstallPlan(for: pyenvPython, homeDirectory: tempHome.path)?.method,
            .command(executable: "pyenv", arguments: ["uninstall", "-f", "3.12.7"])
        )

        let uvPython = RuntimeInstallation(
            kind: .python,
            version: "3.13",
            fullVersion: "3.13.2",
            binaryPath: "\(tempHome.path)/.local/share/uv/python/cpython-3.13.2-macos-aarch64-none/bin/python3",
            binDir: "\(tempHome.path)/.local/share/uv/python/cpython-3.13.2-macos-aarch64-none/bin",
            source: "uv"
        )
        XCTAssertEqual(
            RuntimeManager.uninstallPlan(for: uvPython, homeDirectory: tempHome.path)?.method,
            .command(executable: "uv", arguments: ["python", "uninstall", "3.13.2"])
        )

        // 4. Unsupported sources return nil
        for source in ["Xcode Command Line Tools", "Python.org Framework", "Herd Binaries", "Herd (nvm)", "Volta", "PATH"] {
            let unsupported = RuntimeInstallation(
                kind: .python,
                version: "3.12",
                fullVersion: "3.12.0",
                binaryPath: "/usr/local/bin/python3",
                binDir: "/usr/local/bin",
                source: source
            )
            XCTAssertNil(RuntimeManager.uninstallPlan(for: unsupported, homeDirectory: tempHome.path), "Expected nil for \(source)")
        }

        // 5. Recipe-to-installation matching
        let node22Recipe = RuntimeManager.installRecipes(for: .node).first(where: { $0.id == "node@22" })!
        let nvm22 = RuntimeInstallation(
            kind: .node,
            version: "22",
            fullVersion: "22.14.0",
            binaryPath: "\(tempHome.path)/.nvm/versions/node/v22.14.0/bin/node",
            binDir: "\(tempHome.path)/.nvm/versions/node/v22.14.0/bin",
            source: "nvm"
        )
        XCTAssertNil(RuntimeManager.matchingInstallation(for: node22Recipe, installations: [nvm22]))
        XCTAssertEqual(RuntimeManager.matchingInstallation(for: node22Recipe, installations: [nvm22, brewNode22]), brewNode22)

        let bunOfficialRecipe = RuntimeManager.installRecipes(for: .bun).first(where: { $0.id == "bun-official" })!
        XCTAssertNil(RuntimeManager.matchingInstallation(for: bunOfficialRecipe, installations: [brewBun]))
        XCTAssertEqual(RuntimeManager.matchingInstallation(for: bunOfficialRecipe, installations: [brewBun, officialBun]), officialBun)

        let php84Recipe = RuntimeManager.installRecipes(for: .php).first(where: { $0.id == "php@8.4" })!
        XCTAssertEqual(RuntimeManager.matchingInstallation(for: php84Recipe, installations: [brewPhp84]), brewPhp84)
        let brewPhp84Formula = RuntimeInstallation(
            kind: .php,
            version: "8.4",
            fullVersion: "8.4.5",
            binaryPath: "/opt/homebrew/opt/php@8.4/bin/php",
            binDir: "/opt/homebrew/opt/php@8.4/bin",
            source: "Homebrew (php@8.4)"
        )
        XCTAssertEqual(
            RuntimeManager.matchingInstallation(for: php84Recipe, installations: [brewPhp84, brewPhp84Formula]),
            brewPhp84Formula
        )

        // 6. Global default cleanup predicate
        XCTAssertTrue(RuntimeManager.shouldClearGlobalVersion(configured: "22.14.0", removed: brewNode22, remaining: [nvmNode]))
        XCTAssertFalse(RuntimeManager.shouldClearGlobalVersion(configured: "22.14.0", removed: brewNode22, remaining: [fnmNode]))
        XCTAssertFalse(RuntimeManager.shouldClearGlobalVersion(configured: "20.18.0", removed: brewNode22, remaining: [nvmNode]))
        XCTAssertFalse(RuntimeManager.shouldClearGlobalVersion(configured: nil, removed: brewNode22, remaining: []))

        // 7. Safe execution & safety path checks
        try manager.uninstall(plan: XCTUnwrap(officialBunPlan))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bunDir.path))

        try manager.uninstall(plan: XCTUnwrap(herdyBunPlan))
        XCTAssertFalse(FileManager.default.fileExists(atPath: herdyBun.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: herdyBunx.path))

        for unsafeDir in ["/", tempRoot.path, NSHomeDirectory()] {
            let badDirPlan = RuntimeUninstallPlan(
                installation: officialBun,
                label: "Unsafe Dir",
                method: .removeDirectory(path: unsafeDir),
                commandPreview: "rm -rf \(unsafeDir)"
            )
            XCTAssertThrowsError(try manager.uninstall(plan: badDirPlan)) { error in
                XCTAssertEqual(error as? RuntimeManagerError, .unsafeRemovalPath(unsafeDir))
            }
        }

        let outsideFile = tempRoot.appendingPathComponent("outside-bun").path
        try "keep".write(toFile: outsideFile, atomically: true, encoding: .utf8)
        let badFilePlan = RuntimeUninstallPlan(
            installation: herdyBunInstall,
            label: "Unsafe File",
            method: .removeFiles(paths: [outsideFile]),
            commandPreview: "rm -f \(outsideFile)"
        )
        XCTAssertThrowsError(try manager.uninstall(plan: badFilePlan)) { error in
            XCTAssertEqual(error as? RuntimeManagerError, .unsafeRemovalPath(outsideFile))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile))
    }

    func testRemoteStorageCatalogInstanceEnvAndBackwardsCompat() throws {
        XCTAssertTrue(ManagedServiceType.remoteS3.isRemote)
        XCTAssertEqual(ManagedServiceType.remoteS3.category, .storage)
        XCTAssertEqual(ServiceCatalog.installStrategy(for: .remoteS3), .remote)

        let availability = ServiceCatalog.discoverAllAvailability(paths: HerdyPaths(rootDir: tempRoot))
        XCTAssertEqual(availability[.remoteS3]?.installed, true)
        XCTAssertEqual(availability[.remoteS3]?.versions, [])
        XCTAssertEqual(availability[.remoteS3]?.installStrategy, .remote)

        let r2 = ServiceCatalog.makeInstance(
            type: .remoteS3,
            name: "Media R2",
            settingsOverrides: [
                "provider": RemoteStorageProvider.cloudflareR2.rawValue,
                "endpoint": "acct123.r2.cloudflarestorage.com/",
                "region": "auto",
                "bucket": "assets",
                "accessKey": "r2-key",
                "secretKey": "r2-secret",
                "publicURL": "https://cdn.example.com",
                "usePathStyle": "false"
            ]
        )
        XCTAssertEqual(r2.port, 0)
        XCTAssertNil(r2.consolePort)
        XCTAssertFalse(r2.autoStart)
        XCTAssertEqual(r2.remoteEndpoint, "https://acct123.r2.cloudflarestorage.com")
        XCTAssertEqual(r2.endpointDisplaySummary, "acct123.r2.cloudflarestorage.com/assets")
        XCTAssertEqual(ServiceCatalog.webUIURL(for: r2), RemoteStorageProvider.cloudflareR2.defaultConsoleURL)

        let r2Env = ServiceCatalog.envSnippet(for: r2)
        XCTAssertTrue(r2Env.contains("FILESYSTEM_DISK=s3"))
        XCTAssertTrue(r2Env.contains("AWS_ACCESS_KEY_ID=r2-key"))
        XCTAssertTrue(r2Env.contains("AWS_SECRET_ACCESS_KEY=r2-secret"))
        XCTAssertTrue(r2Env.contains("AWS_DEFAULT_REGION=auto"))
        XCTAssertTrue(r2Env.contains("AWS_BUCKET=assets"))
        XCTAssertTrue(r2Env.contains("AWS_URL=https://cdn.example.com"))
        XCTAssertTrue(r2Env.contains("AWS_ENDPOINT=https://acct123.r2.cloudflarestorage.com"))
        XCTAssertTrue(r2Env.contains("AWS_USE_PATH_STYLE_ENDPOINT=false"))

        let r2Second = ServiceCatalog.makeInstance(
            type: .remoteS3,
            name: "Media R2",
            existingInstances: [r2]
        )
        XCTAssertEqual(r2Second.id, "media-r2-2")

        let aws = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.awsS3.rawValue,
                "region": "ap-southeast-1",
                "bucket": "prod-uploads",
                "accessKey": "AKIA_TEST",
                "secretKey": "SECRET_TEST",
                "consoleURL": "https://console.aws.amazon.com/s3/buckets/prod-uploads"
            ],
            existingInstances: [r2, r2Second]
        )
        XCTAssertEqual(aws.name, "Amazon S3 (prod-uploads)")
        XCTAssertEqual(ServiceCatalog.webUIURL(for: aws), "https://console.aws.amazon.com/s3/buckets/prod-uploads")
        let awsEnv = ServiceCatalog.envSnippet(for: aws)
        XCTAssertFalse(awsEnv.contains("AWS_ENDPOINT="))
        XCTAssertTrue(awsEnv.contains("AWS_DEFAULT_REGION=ap-southeast-1"))
        XCTAssertTrue(awsEnv.contains("AWS_BUCKET=prod-uploads"))

        let manager = ManagedServiceManager(paths: HerdyPaths(rootDir: tempRoot))
        XCTAssertThrowsError(try manager.buildLaunchSpec(for: r2, sites: [], phpInstallations: [])) { error in
            guard case ManagedServiceError.remoteServiceNotStartable = error else {
                XCTFail("Expected remoteServiceNotStartable error, got \(error)")
                return
            }
        }

        let cfg = HerdyConfig(managedServices: [r2, aws])
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(HerdyConfig.self, from: encoded)
        XCTAssertEqual(decoded.managedServices, [r2, aws])
    }

    func testRemoteStorageURLBuilderSigV4SigningAndResponseInterpretation() throws {
        XCTAssertEqual(RemoteStorageClient.normalizeEndpoint("  s3.example.com/// "), "https://s3.example.com")
        XCTAssertEqual(RemoteStorageClient.normalizeEndpoint("http://192.168.1.50:9000/"), "http://192.168.1.50:9000")

        // AWS virtual-hosted style
        let awsVHost = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.awsS3.rawValue,
                "region": "us-east-1",
                "bucket": "my-bucket",
                "accessKey": "AKIATESTKEY",
                "secretKey": "test-secret-key",
                "usePathStyle": "false"
            ]
        )
        let awsVHostProbe = try RemoteStorageClient.buildProbeURL(for: awsVHost)
        XCTAssertEqual(awsVHostProbe.url.absoluteString, "https://my-bucket.s3.us-east-1.amazonaws.com/")
        XCTAssertEqual(awsVHostProbe.method, "HEAD")

        // AWS path style
        let awsPath = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.awsS3.rawValue,
                "region": "us-east-1",
                "bucket": "my-bucket",
                "usePathStyle": "true"
            ]
        )
        let awsPathProbe = try RemoteStorageClient.buildProbeURL(for: awsPath)
        XCTAssertEqual(awsPathProbe.url.absoluteString, "https://s3.us-east-1.amazonaws.com/my-bucket")
        XCTAssertEqual(awsPathProbe.method, "HEAD")

        // Cloudflare R2 custom endpoint
        let r2 = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.cloudflareR2.rawValue,
                "endpoint": "https://acct.r2.cloudflarestorage.com",
                "region": "auto",
                "bucket": "my-bucket",
                "usePathStyle": "false"
            ]
        )
        let r2Probe = try RemoteStorageClient.buildProbeURL(for: r2)
        XCTAssertEqual(r2Probe.url.absoluteString, "https://my-bucket.acct.r2.cloudflarestorage.com/")
        XCTAssertEqual(r2Probe.method, "HEAD")

        // Supabase subpath endpoint
        let supabase = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.supabaseStorage.rawValue,
                "endpoint": "https://abc.supabase.co/storage/v1/s3",
                "region": "ap-southeast-1",
                "bucket": "avatars"
            ]
        )
        let supaProbe = try RemoteStorageClient.buildProbeURL(for: supabase)
        XCTAssertEqual(supaProbe.url.absoluteString, "https://abc.supabase.co/storage/v1/s3/avatars")
        XCTAssertEqual(supaProbe.method, "HEAD")

        // Missing required endpoint
        let missingEndpoint = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.cloudflareR2.rawValue,
                "endpoint": "",
                "region": "auto"
            ]
        )
        XCTAssertThrowsError(try RemoteStorageClient.buildProbeURL(for: missingEndpoint)) { error in
            XCTAssertEqual(error as? RemoteStorageError, .missingEndpoint(.cloudflareR2))
        }

        // Empty bucket uses GET on root
        let noBucket = ServiceCatalog.makeInstance(
            type: .remoteS3,
            settingsOverrides: [
                "provider": RemoteStorageProvider.customS3.rawValue,
                "endpoint": "https://s3.example.com",
                "bucket": ""
            ]
        )
        let noBucketProbe = try RemoteStorageClient.buildProbeURL(for: noBucket)
        XCTAssertEqual(noBucketProbe.url.absoluteString, "https://s3.example.com/")
        XCTAssertEqual(noBucketProbe.method, "GET")

        // SigV4 signing with fixed UTC date
        let fixedDate = Date(timeIntervalSince1970: 1795824000) // 2026-11-28T00:00:00Z
        let signedReq = try RemoteStorageClient.buildSignedRequest(for: awsVHost, now: fixedDate)
        XCTAssertEqual(signedReq.value(forHTTPHeaderField: "x-amz-date"), "20261128T000000Z")
        XCTAssertEqual(
            signedReq.value(forHTTPHeaderField: "x-amz-content-sha256"),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        let authHeader = signedReq.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(
            authHeader.hasPrefix("AWS4-HMAC-SHA256 Credential=AKIATESTKEY/20261128/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=")
        )

        // Without credentials -> unsigned
        let unsignedReq = try RemoteStorageClient.buildSignedRequest(for: noBucket, now: fixedDate)
        XCTAssertNil(unsignedReq.value(forHTTPHeaderField: "Authorization"))

        // HTTP response interpretation
        let okRes = RemoteStorageClient.interpretHTTPResponse(statusCode: 200, headers: [:], bucket: "my-bucket", authenticatedRequest: true, targetURL: "https://example.com")
        XCTAssertTrue(okRes.reachable)
        XCTAssertTrue(okRes.authenticated)

        let redirectRes = RemoteStorageClient.interpretHTTPResponse(statusCode: 301, headers: ["x-amz-bucket-region": "ap-southeast-1"], bucket: "my-bucket", authenticatedRequest: true, targetURL: "https://example.com")
        XCTAssertTrue(redirectRes.reachable)
        XCTAssertFalse(redirectRes.authenticated)
        XCTAssertTrue(redirectRes.summary.contains("ap-southeast-1"))

        let deniedAuth = RemoteStorageClient.interpretHTTPResponse(statusCode: 403, headers: [:], bucket: "my-bucket", authenticatedRequest: true, targetURL: "https://example.com")
        XCTAssertTrue(deniedAuth.reachable)
        XCTAssertFalse(deniedAuth.authenticated)
        XCTAssertTrue(deniedAuth.summary.contains("Access denied"))

        let deniedAnon = RemoteStorageClient.interpretHTTPResponse(statusCode: 403, headers: [:], bucket: "my-bucket", authenticatedRequest: false, targetURL: "https://example.com")
        XCTAssertTrue(deniedAnon.reachable)
        XCTAssertFalse(deniedAnon.authenticated)
        XCTAssertTrue(deniedAnon.summary.contains("add Access Key"))

        let notFound = RemoteStorageClient.interpretHTTPResponse(statusCode: 404, headers: [:], bucket: "my-bucket", authenticatedRequest: true, targetURL: "https://example.com")
        XCTAssertTrue(notFound.reachable)
        XCTAssertFalse(notFound.authenticated)
        XCTAssertTrue(notFound.summary.contains("not found"))

        let serverErr = RemoteStorageClient.interpretHTTPResponse(statusCode: 500, headers: [:], bucket: "my-bucket", authenticatedRequest: true, targetURL: "https://example.com")
        XCTAssertFalse(serverErr.reachable)
        XCTAssertFalse(serverErr.authenticated)
    }

    private func createFiles(in dir: URL, files: [String: String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (relPath, content) in files {
            let fileURL = dir.appendingPathComponent(relPath)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    private func buildDNSQueryPacket(txID: UInt16, qname: String, qtype: UInt16) -> Data {
        var data = Data()
        data.append(UInt8((txID >> 8) & 0xFF))
        data.append(UInt8(txID & 0xFF))
        data.append(contentsOf: [0x01, 0x00]) // Standard query, RD=1
        data.append(contentsOf: [0x00, 0x01]) // QDCOUNT=1
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        for label in qname.split(separator: ".") {
            let utf8 = Array(label.utf8)
            data.append(UInt8(utf8.count))
            data.append(contentsOf: utf8)
        }
        data.append(0x00)
        data.append(UInt8((qtype >> 8) & 0xFF))
        data.append(UInt8(qtype & 0xFF))
        data.append(contentsOf: [0x00, 0x01]) // QCLASS=IN
        return data
    }
}
