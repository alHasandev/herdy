import Foundation
import HerdyCore

struct CLI {
    static func run() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let cmd = args.first else {
            printHelp()
            return
        }

        do {
            let paths = HerdyPaths()
            let store = ConfigStore(paths: paths)
            let phpManager = PHPManager(paths: paths)
            let caddyManager = CaddyManager(paths: paths)

            switch cmd {
            case "help", "-h", "--help":
                printHelp()

            case "mcp":
                try await SiteMCPServer.run(paths: paths)

            case "sites", "ls":
                let config = try store.load()
                let phps = phpManager.discoverInstallations()
                let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phps)
                printSites(sites, config: config)

            case "park":
                let target = args.dropFirst().first ?? FileManager.default.currentDirectoryPath
                let updated = try store.park(path: target)
                print("Parked: \(target)")
                print("Total parked paths: \(updated.parkedPaths.count)")

            case "unpark":
                let target = args.dropFirst().first ?? FileManager.default.currentDirectoryPath
                _ = try store.unpark(path: target)
                print("Unparked: \(target)")

            case "link":
                let cwd = FileManager.default.currentDirectoryPath
                let rest = Array(args.dropFirst())
                let name = rest.first ?? URL(fileURLWithPath: cwd).lastPathComponent
                let path = rest.dropFirst().first ?? cwd
                _ = try store.link(name: name, path: path)
                let slug = ProjectDetector.sanitizeSlug(name)
                let config = try store.load()
                let site = ProjectDetector.detectProject(name: slug, path: config.linkedSites[slug] ?? path,
                                                         config: config, installedPHPs: [], assignedPort: config.baseProxyPort)
                print("Linked \(site.urlString(httpPort: config.httpPort, httpsPort: config.httpsPort)) -> \(path)")

            case "unlink":
                let cwd = FileManager.default.currentDirectoryPath
                let name = args.dropFirst().first ?? URL(fileURLWithPath: cwd).lastPathComponent
                _ = try store.unlink(name: name)
                print("Unlinked: \(name)")

            case "php":
                try handlePHP(args: Array(args.dropFirst()), store: store, phpManager: phpManager)

            case "runtime", "runtimes":
                try handleRuntime(args: Array(args.dropFirst()), paths: paths, store: store, phpManager: phpManager)

            case "secure", "unsecure":
                let secure = (cmd == "secure")
                let cwd = FileManager.default.currentDirectoryPath
                let siteName = ProjectDetector.sanitizeSlug(args.dropFirst().first ?? URL(fileURLWithPath: cwd).lastPathComponent)
                _ = try store.setSiteOverride(siteName: siteName) { override in
                    override.https = secure
                }
                print("\(secure ? "Enabled" : "Disabled") HTTPS for \(siteName)")

            case "ports":
                try handlePorts(args: Array(args.dropFirst()), store: store)

            case "caddyfile":
                let config = try store.load()
                let phps = phpManager.discoverInstallations()
                let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phps)
                print(CaddyManager.generateCaddyfile(config: config, sites: sites, phpManager: phpManager))

            case "status" where args.count > 1:
                let engine = try HerdyEngine(paths: paths)
                let site = try resolveSite(args[1], in: engine)
                print("\(site.name): \(engine.supervisor.state(for: site.id).label)")

            case "doctor", "status":
                let config = try store.load()
                let phps = phpManager.discoverInstallations()
                let runtimeManager = RuntimeManager(paths: paths, phpManager: phpManager)
                let runtimes = runtimeManager.discoverAll(phpInstallations: phps)
                let diag = Diagnostics.diagnose(config: config, caddyManager: caddyManager, phpManager: phpManager)
                printDiagnostics(diag, config: config, phps: phps, runtimes: runtimes, paths: paths)

            case "setup":
                let flags = Set(args.dropFirst())
                let config = try store.load()
                if flags.contains("--apply") {
                    try handleInstallDeps(dryRun: flags.contains("--dry-run"), config: config, caddyManager: caddyManager, phpManager: phpManager)
                } else {
                    let caddyPath = caddyManager.findCaddyBinary(overridePath: config.caddyBinaryPath)
                    print(Diagnostics.setupInstructions(config: config, caddyPath: caddyPath))
                }

            case "install-deps":
                let flags = Set(args.dropFirst())
                let config = try store.load()
                try handleInstallDeps(dryRun: flags.contains("--dry-run"), config: config, caddyManager: caddyManager, phpManager: phpManager)

            case "service", "services":
                try handleServiceCommand(args: Array(args.dropFirst()), paths: paths, store: store, phpManager: phpManager)

            case "docker", "colima":
                try handleDockerCommand(args: Array(args.dropFirst()), paths: paths, store: store, phpManager: phpManager)

            case "logs":
                try handleLogsCommand(args: Array(args.dropFirst()), paths: paths, store: store, phpManager: phpManager)

            case "expose", "share":
                try handleExposeCommand(args: Array(args.dropFirst()), paths: paths)

            case "serve":
                try await runForegroundServer(paths: paths, targetSite: args.dropFirst().first)

            case "start":
                try await runSingleSiteForeground(paths: paths, siteArg: args.dropFirst().first)

            case "stop":
                let engine = try HerdyEngine(paths: paths)
                let site = try resolveSite(args.dropFirst().first, in: engine)
                try engine.stopSite(site.id)
                print("\(site.name): \(engine.supervisor.state(for: site.id).label)")

            default:
                fputs("Unknown command: \(cmd)\n\n", stderr)
                printHelp()
                Foundation.exit(1)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func handlePHP(args: [String], store: ConfigStore, phpManager: PHPManager) throws {
        let sub = args.first ?? "list"
        let phps = phpManager.discoverInstallations()

        switch sub {
        case "list", "ls":
            let config = try store.load()
            if phps.isEmpty {
                print("No PHP-FPM installations found. Install via `brew install php`.")
                return
            }
            print("Installed PHP versions:")
            for php in phps {
                let isGlobal = (config.globalPHPVersion ?? phps.first?.version) == php.version
                let marker = isGlobal ? "* " : "  "
                print("\(marker)PHP \(php.version) (\(php.fullVersion)) — \(php.source) [\(php.phpBinary)]")
            }

        case "use":
            guard let version = args.dropFirst().first else {
                fputs("Usage: herdy php use <version>\n", stderr)
                Foundation.exit(1)
            }
            guard phps.contains(where: { $0.version == version }) else {
                fputs("PHP \(version) is not installed.\n", stderr)
                Foundation.exit(1)
            }
            _ = try store.update { $0.globalPHPVersion = version }
            print("Global PHP version set to \(version)")

        case "isolate":
            guard let version = args.dropFirst().first else {
                fputs("Usage: herdy php isolate <version> [site]\n", stderr)
                Foundation.exit(1)
            }
            let cwd = FileManager.default.currentDirectoryPath
            let siteName = ProjectDetector.sanitizeSlug(args.dropFirst(2).first ?? URL(fileURLWithPath: cwd).lastPathComponent)
            _ = try store.setSiteOverride(siteName: siteName) { $0.phpVersion = version }
            print("Isolated \(siteName) to PHP \(version)")

        default:
            fputs("Unknown php subcommand: \(sub)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func parseRuntimeKind(_ raw: String) -> ManagedRuntimeKind? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "php": return .php
        case "node", "nodejs", "node.js": return .node
        case "bun": return .bun
        case "python", "py": return .python
        default: return nil
        }
    }

    private static func handleRuntime(
        args: [String],
        paths: HerdyPaths,
        store: ConfigStore,
        phpManager: PHPManager
    ) throws {
        let sub = args.first ?? "list"
        let runtimeManager = RuntimeManager(paths: paths, phpManager: phpManager)

        switch sub {
        case "list", "ls":
            let config = try store.load()
            let kinds: [ManagedRuntimeKind]
            if let rawKind = args.dropFirst().first {
                guard let parsed = parseRuntimeKind(rawKind) else {
                    fputs("Unknown runtime '\(rawKind)'. Expected: php, node, bun, or python.\n", stderr)
                    Foundation.exit(1)
                }
                kinds = [parsed]
            } else {
                kinds = ManagedRuntimeKind.allCases
            }

            for kind in kinds {
                let installs = runtimeManager.discoverInstallations(for: kind)
                let preferred = RuntimeManager.resolvePreferredInstallation(for: kind, config: config, installations: installs)
                print("\(kind.displayName):")
                if installs.isEmpty {
                    print("  (none detected — install via `herdy runtime install \(kind.rawValue)`)")
                } else {
                    for item in installs {
                        let marker = preferred?.id == item.id ? "* " : "  "
                        let extra = item.extraInfo.map { " (\($0))" } ?? ""
                        print("\(marker)\(kind.displayName) \(item.version) (\(item.fullVersion)) — \(item.source) [\(item.binaryPath)]\(extra)")
                    }
                }
            }

        case "use":
            let rest = Array(args.dropFirst())
            guard rest.count >= 2, let kind = parseRuntimeKind(rest[0]) else {
                fputs("Usage: herdy runtime use <php|node|bun|python> <version>\n", stderr)
                Foundation.exit(1)
            }
            let targetVersion = rest[1]
            let installs = runtimeManager.discoverInstallations(for: kind)
            guard let matched = installs.first(where: { $0.version == targetVersion || $0.fullVersion == targetVersion }) else {
                fputs("\(kind.displayName) \(targetVersion) is not installed.\n", stderr)
                Foundation.exit(1)
            }
            let storedValue = kind == .php ? matched.version : matched.fullVersion
            _ = try store.update { $0.setGlobalRuntimeVersion(storedValue, for: kind) }
            print("Global \(kind.displayName) version set to \(matched.fullVersion) (\(matched.source))")

        case "install":
            let rest = Array(args.dropFirst())
            let positional = rest.filter { !$0.hasPrefix("-") }
            let dryRun = rest.contains("--dry-run")
            guard let rawKind = positional.first, let kind = parseRuntimeKind(rawKind) else {
                fputs("Usage: herdy runtime install <php|node|bun|python> [recipe-id-or-version] [--dry-run]\n", stderr)
                Foundation.exit(1)
            }
            let recipes = RuntimeManager.installRecipes(for: kind)
            let recipe: RuntimeInstallRecipe
            if positional.count >= 2 {
                let target = positional[1].lowercased()
                guard let found = recipes.first(where: {
                    $0.id.lowercased() == target || $0.matchVersion?.lowercased() == target
                }) else {
                    let available = recipes.map(\.id).joined(separator: ", ")
                    fputs("Unknown recipe '\(positional[1])' for \(kind.displayName). Available: \(available)\n", stderr)
                    Foundation.exit(1)
                }
                recipe = found
            } else {
                guard let firstRecipe = recipes.first else {
                    fputs("No install recipes available for \(kind.displayName).\n", stderr)
                    Foundation.exit(1)
                }
                recipe = firstRecipe
            }

            let installs = runtimeManager.discoverInstallations(for: kind)
            if RuntimeManager.isRecipeInstalled(recipe, installations: installs) {
                print("[OK] \(recipe.label) is already installed — skipping")
                return
            }

            if dryRun {
                print("[DRY-RUN] Would run: \(recipe.commandPreview)")
                return
            }

            try runtimeManager.install(recipe: recipe) { line in
                print(line)
            }

        case "uninstall", "remove", "rm":
            let rest = Array(args.dropFirst())
            let positional = rest.filter { !$0.hasPrefix("-") }
            let dryRun = rest.contains("--dry-run")
            guard let rawKind = positional.first, let kind = parseRuntimeKind(rawKind) else {
                fputs("Usage: herdy runtime uninstall <php|node|bun|python> [version-or-formula] [--dry-run]\n", stderr)
                Foundation.exit(1)
            }

            let installs = runtimeManager.discoverInstallations(for: kind)
            guard !installs.isEmpty else {
                fputs("No \(kind.displayName) installations found.\n", stderr)
                Foundation.exit(1)
            }

            let matched: RuntimeInstallation
            if positional.count >= 2 {
                let target = positional[1].lowercased()
                let recipes = RuntimeManager.installRecipes(for: kind)
                if let recipe = recipes.first(where: { $0.id.lowercased() == target || $0.matchVersion?.lowercased() == target }),
                   let recipeMatch = RuntimeManager.matchingInstallation(for: recipe, installations: installs) {
                    matched = recipeMatch
                } else if let directMatch = installs.first(where: {
                    $0.version.lowercased() == target ||
                        $0.fullVersion.lowercased() == target ||
                        RuntimeManager.extractHomebrewFormula(for: $0)?.lowercased() == target
                }) {
                    matched = directMatch
                } else {
                    let available = installs.map(\.fullVersion).joined(separator: ", ")
                    fputs("\(kind.displayName) '\(positional[1])' is not installed. Installed: \(available)\n", stderr)
                    Foundation.exit(1)
                }
            } else if installs.count == 1 {
                matched = installs[0]
            } else {
                fputs("Multiple \(kind.displayName) installations detected. Specify a version or formula:\n", stderr)
                for item in installs {
                    fputs("  - \(item.version) (\(item.fullVersion)) — \(item.source)\n", stderr)
                }
                fputs("Usage: herdy runtime uninstall \(kind.rawValue) <version-or-formula> [--dry-run]\n", stderr)
                Foundation.exit(1)
            }

            guard let plan = RuntimeManager.uninstallPlan(for: matched, herdyBinDir: paths.binDir.path) else {
                fputs("Uninstalling \(kind.displayName) \(matched.fullVersion) from '\(matched.source)' is not supported.\n", stderr)
                Foundation.exit(1)
            }

            if dryRun {
                print("[DRY-RUN] Would run: \(plan.commandPreview)")
                return
            }

            try runtimeManager.uninstall(plan: plan) { line in
                print(line)
            }

            let config = try store.load()
            let remaining = runtimeManager.discoverInstallations(for: kind)
            if RuntimeManager.shouldClearGlobalVersion(
                configured: config.globalRuntimeVersion(for: kind),
                removed: matched,
                remaining: remaining
            ) {
                _ = try store.update { $0.setGlobalRuntimeVersion(nil, for: kind) }
                print("Cleared global \(kind.displayName) default version.")
            }

        default:
            fputs("Unknown runtime subcommand: \(sub)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func handlePorts(args: [String], store: ConfigStore) throws {
        let mode = args.first ?? "status"
        switch mode {
        case "standard":
            _ = try store.update {
                $0.httpPort = 80
                $0.httpsPort = 443
            }
            print("Ports set to standard 80 / 443.")
        case "coexist":
            _ = try store.update {
                $0.httpPort = 8080
                $0.httpsPort = 8443
            }
            print("Ports set to coexist mode 8080 / 8443.")
        default:
            let cfg = try store.load()
            print("HTTP: \(cfg.httpPort), HTTPS: \(cfg.httpsPort), DNS: \(cfg.dnsPort), Caddy Admin: \(cfg.caddyAdminPort)")
        }
    }

    private static func printSites(_ sites: [DetectedSite], config: HerdyConfig) {
        if sites.isEmpty {
            print("No sites found. Run `herdy park <dir>` or `herdy link <name>` first.")
            return
        }
        let header = pad("SITE", 20) + pad("RUNTIME", 16) + pad("TARGET", 16) + "URL"
        print(header)
        print(String(repeating: "-", count: 78))
        for site in sites {
            let target: String
            if site.runtime.usesPHPFPM {
                target = "PHP \(site.phpVersion ?? "?")"
            } else if let port = site.port {
                target = "127.0.0.1:\(port)"
            } else {
                target = "static"
            }
            let url = site.urlString(httpPort: config.httpPort, httpsPort: config.httpsPort)
            let api = site.apiPort.map { "  API 127.0.0.1:\($0)" } ?? ""
            print(pad(site.name, 20) + pad(site.runtime.displayName, 16) + pad(target, 16) + url + api)
        }
    }

    private static func printDiagnostics(
        _ diag: EnvironmentDiagnostics,
        config: HerdyConfig,
        phps: [PHPInstallation],
        runtimes: [ManagedRuntimeKind: [RuntimeInstallation]],
        paths: HerdyPaths
    ) {
        let nodeList = (runtimes[.node] ?? []).map(\.fullVersion)
        let bunList = (runtimes[.bun] ?? []).map(\.fullVersion)
        let pythonList = (runtimes[.python] ?? []).map(\.fullVersion)

        print("Herdy Home:   \(paths.rootDir.path)")
        print("TLD:          *.\(config.tld)")
        print("Ports:        HTTP :\(config.httpPort) | HTTPS :\(config.httpsPort) | DNS :\(config.dnsPort)")
        print("Caddy:        \(diag.caddyPath ?? "MISSING (brew install caddy)") \(diag.caddyVersion.map { "(\($0))" } ?? "")")
        print("PHP-FPM:      \(phps.isEmpty ? "None" : phps.map(\.version).joined(separator: ", "))")
        print("Node.js:      \(nodeList.isEmpty ? "None" : nodeList.joined(separator: ", "))")
        print("Bun:          \(bunList.isEmpty ? "None" : bunList.joined(separator: ", "))")
        print("Python:       \(pythonList.isEmpty ? "None" : pythonList.joined(separator: ", "))")
        print("DNS Resolver: \(diag.resolverStatus.descriptionText)")
        if let c = diag.httpPortConflict {
            print("HTTP Conflict:  Port \(c.port) in use by \(c.processName) (PID \(c.pid ?? 0))")
        }
        if let c = diag.httpsPortConflict {
            print("HTTPS Conflict: Port \(c.port) in use by \(c.processName) (PID \(c.pid ?? 0))")
        }
        if let c = diag.dnsPortConflict {
            print("DNS Conflict:   Port \(c.port) in use by \(c.processName) (PID \(c.pid ?? 0))")
        }
        if diag.hasBlockingPortConflict {
            print("\nTip: Run `herdy ports coexist` to use ports 8080/8443 without stopping Herd/Nginx.")
        }

        let colima = ColimaManager()
        let dockerStatus = colima.checkToolStatus(activeProfile: config.docker.activeProfile)
        let colimaProfiles = colima.listProfiles()
        print("\nDocker (Colima):")
        print("  Active Profile: \(config.docker.activeProfile)")
        print("  Colima:         \(dockerStatus.colimaPath ?? "MISSING (brew install colima)") \(dockerStatus.colimaVersion.map { "(\($0))" } ?? "")")
        print("  Docker CLI:     \(dockerStatus.dockerPath ?? "MISSING (brew install docker)") \(dockerStatus.dockerVersion.map { "(\($0))" } ?? "")")
        let composeState: String
        if let cPath = dockerStatus.dockerComposePath {
            composeState = dockerStatus.dockerComposeIsPlugin ? "\(cPath) (plugin ready)" : "\(cPath) (plugin config needed)"
        } else {
            composeState = "MISSING (brew install docker-compose)"
        }
        print("  Compose:        \(composeState)")
        print("  CLI Context:    \(dockerStatus.activeDockerContext ?? "none") (expected: \(dockerStatus.expectedColimaContext))")
        if colimaProfiles.isEmpty {
            print("  VM Profiles:    (none)")
        } else {
            for p in colimaProfiles {
                print("  VM Profile:     \(p.name) — \(p.status.label) (\(p.specsSummary), runtime: \(p.runtime))")
            }
        }
    }

    private static func runForegroundServer(paths: HerdyPaths, targetSite: String?) async throws {
        let engine = try HerdyEngine(paths: paths)
        engine.onLogAppended = { entry in
            print("[\(entry.source)] \(entry.message)")
        }

        try engine.startCoreServices()

        if let targetSite {
            let slug = ProjectDetector.sanitizeSlug(targetSite)
            try engine.startSite(slug)
        }

        print("Herdy is running. Press Ctrl+C to stop.")
        signal(SIGINT, SIG_IGN)
        let (shutdown, completion) = AsyncStream<Void>.makeStream()
        let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigSource.setEventHandler { completion.finish() }
        sigSource.resume()
        defer { sigSource.cancel() }
        var iterator = shutdown.makeAsyncIterator()
        _ = await iterator.next()
        print("\nShutting down Herdy...")
        engine.shutdown()
    }

    private static func runSingleSiteForeground(paths: HerdyPaths, siteArg: String?) async throws {
        let engine = try HerdyEngine(paths: paths)
        engine.onLogAppended = { entry in
            print("[\(entry.source)] \(entry.message)")
        }

        let site = try resolveSite(siteArg, in: engine)
        let (results, completion) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let signals: [Int32] = [SIGINT, SIGTERM]
        let handlers = signals.map { number in
            signal(number, SIG_IGN)
            let handler = DispatchSource.makeSignalSource(signal: number, queue: .main)
            handler.setEventHandler {
                do {
                    try engine.supervisor.stopIfOwned(site.id)
                    completion.yield(0)
                } catch {
                    fputs("Error: \(error.localizedDescription)\n", stderr)
                    completion.yield(1)
                }
                completion.finish()
            }
            handler.resume()
            return handler
        }
        defer { handlers.forEach { $0.cancel() } }
        guard try engine.startSite(site.id) else {
            print("\(site.name): \(engine.supervisor.state(for: site.id).label)")
            return
        }
        print("Started \(site.name). Press Ctrl+C to stop.")
        let monitor = DispatchSource.makeTimerSource(queue: .main)
        monitor.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        monitor.setEventHandler {
            guard !engine.supervisor.ownsProcess(for: site.id) else { return }
            let state = engine.supervisor.state(for: site.id)
            if case .failed = state {
                fputs("\(site.name): \(state.label)\n", stderr)
                completion.yield(1)
            } else {
                completion.yield(0)
            }
            completion.finish()
        }
        monitor.resume()
        defer { monitor.cancel() }
        var iterator = results.makeAsyncIterator()
        if let status = await iterator.next(), status != 0 {
            Foundation.exit(status)
        }
    }

    private static func resolveSite(_ argument: String?, in engine: HerdyEngine) throws -> DetectedSite {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let target = argument ?? cwd.lastPathComponent
        let slug = ProjectDetector.sanitizeSlug(target)
        if let site = engine.sites.first(where: { $0.domain.caseInsensitiveCompare(target) == .orderedSame })
            ?? engine.sites.first(where: { $0.id == slug }) {
            return site
        }
        throw NSError(domain: "HerdyCLI", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Site '\(target)' not found in parked/linked sites."
        ])
    }

    private static func handleInstallDeps(
        dryRun: Bool,
        config: HerdyConfig,
        caddyManager: CaddyManager,
        phpManager: PHPManager
    ) throws {
        let statuses = DependencyInstaller.checkRequirements(
            config: config,
            caddyManager: caddyManager,
            phpManager: phpManager
        )
        let plan = DependencyInstaller.buildInstallPlan(from: statuses)

        for item in statuses {
            if item.installed {
                print("[OK] \(item.name) already installed (\(item.installedPath ?? "detected")) — skipping")
            } else if let formula = item.brewFormula {
                print("[MISSING] \(item.name) — will install `brew install \(formula)`")
            } else {
                print("[MISSING] \(item.name)")
            }
        }

        if plan.isComplete {
            print("\nAll requirements are already installed — nothing to install.")
            return
        }

        if dryRun {
            if let brew = plan.homebrewPath {
                print("\n[DRY-RUN] Would run: \(brew) install \(plan.missingFormulas.joined(separator: " "))")
            } else {
                print("\n[DRY-RUN] Homebrew missing; install Homebrew first from https://brew.sh")
            }
            return
        }

        print("")
        try DependencyInstaller.installMissing(plan: plan) { line in
            print(line)
        }
    }

    private static func handleServiceCommand(
        args: [String],
        paths: HerdyPaths,
        store: ConfigStore,
        phpManager: PHPManager
    ) throws {
        let sub = args.first ?? "list"
        let phps = phpManager.discoverInstallations()
        let availability = ServiceCatalog.discoverAllAvailability(paths: paths, phpInstallations: phps)
        let manager = ManagedServiceManager(paths: paths)

        switch sub {
        case "list", "ls":
            let config = try store.load()
            print("Available Service Types:")
            for type in ManagedServiceType.allCases {
                let avail = availability[type]
                let status: String
                if type.isRemote {
                    status = "CLOUD / REMOTE (no local install)"
                } else {
                    status = (avail?.installed == true) ? "INSTALLED (\(avail?.versions.map(\.version).joined(separator: ", ") ?? ""))" : "not installed"
                }
                print("  \(pad(type.rawValue, 14)) \(pad(type.category.displayName, 16)) \(status)")
            }
            print("\nConfigured Instances:")
            if config.managedServices.isEmpty {
                print("  (none — add one with `herdy service add <type>`)")
            } else {
                for svc in config.managedServices {
                    if svc.isRemote {
                        let summary = "\(svc.endpointDisplaySummary) [\(svc.remoteStorageProvider.displayName)]"
                        print("  \(pad(svc.id, 22)) \(pad(svc.type.displayName, 16)) \(pad(summary, 36)) \(svc.name)")
                    } else {
                        let portDesc = svc.consolePort.map { ":\(svc.port) (console :\($0))" } ?? ":\(svc.port)"
                        let dirNote = svc.usesCustomDataDirectory ? " [custom: \(svc.customDataDirectory ?? "")]" : ""
                        print("  \(pad(svc.id, 22)) \(pad(svc.type.displayName, 16)) \(pad(portDesc, 22)) \(svc.name)\(dirNote)")
                    }
                }
            }

            let externalDBs = LocalDatabaseDetector.detectRunningServices(
                managedServices: config.managedServices,
                paths: paths
            ).filter { !$0.isManagedByHerdy }
            print("\nDetected External Local Databases:")
            if externalDBs.isEmpty {
                print("  (none detected)")
            } else {
                for db in externalDBs {
                    let dirDesc = db.dataDirectory.map { " — data: \($0)" } ?? ""
                    print("  \(pad(db.engine.displayName, 14)) \(pad("\(db.host):\(db.port)", 22)) \(pad(db.source, 16)) PID \(db.pid)\(dirDesc)")
                }
            }

        case "add":
            guard let rawType = args.dropFirst().first,
                  let type = ManagedServiceType(rawValue: rawType.lowercased()) else {
                fputs("Usage: herdy service add <\(ManagedServiceType.allCases.map(\.rawValue).joined(separator: "|"))> [--port <p>] [--name <n>] [--version <v>] [--data-dir <path>] [--db-user <u>] [--db-password <p>] [--site <site>] [--standalone] [--provider <p>] [--endpoint <url>] [--region <r>] [--bucket <b>] [--access-key <k>] [--secret-key <s>] [--public-url <url>] [--console-url <url>] [--path-style|--no-path-style]\n", stderr)
                Foundation.exit(1)
            }
            let opts = parseFlagMap(Array(args.dropFirst(2)))
            let port = opts["--port"].flatMap(Int.init)
            let consolePort = opts["--console-port"].flatMap(Int.init)
            let name = opts["--name"]
            let version = opts["--version"]
            let dataDir = opts["--data-dir"]
            let siteID = opts["--site"]
            let standalone = args.contains("--standalone")
            let reverbMode = type == .reverb ? (standalone ? "standalone" : (siteID != nil ? "project" : "standalone")) : nil

            var settingsOverrides: [String: String] = [:]
            if let dbUser = opts["--db-user"], !dbUser.isEmpty {
                settingsOverrides["dbUser"] = dbUser
            }
            if let dbPass = opts["--db-password"] {
                settingsOverrides["dbPassword"] = dbPass
            }

            if type.isRemote {
                let provider: RemoteStorageProvider
                if let rawProvider = opts["--provider"] {
                    guard let parsed = RemoteStorageProvider(rawValue: rawProvider.lowercased()) else {
                        let valid = RemoteStorageProvider.allCases.map(\.rawValue).joined(separator: "|")
                        fputs("Unknown remote storage provider '\(rawProvider)'. Valid providers: \(valid)\n", stderr)
                        Foundation.exit(1)
                    }
                    provider = parsed
                } else if opts["--endpoint"] != nil {
                    provider = .customS3
                } else {
                    provider = .cloudflareR2
                }
                settingsOverrides["provider"] = provider.rawValue
                settingsOverrides["region"] = opts["--region"] ?? provider.defaultRegion
                let endpoint = (opts["--endpoint"] ?? provider.defaultEndpoint)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if provider.requiresCustomEndpoint && endpoint.isEmpty {
                    fputs("Remote storage provider \(provider.displayName) requires --endpoint <url>.\n", stderr)
                    Foundation.exit(1)
                }
                settingsOverrides["endpoint"] = endpoint
                if let bucket = opts["--bucket"] { settingsOverrides["bucket"] = bucket }
                if let accessKey = opts["--access-key"] { settingsOverrides["accessKey"] = accessKey }
                if let secretKey = opts["--secret-key"] { settingsOverrides["secretKey"] = secretKey }
                if let publicURL = opts["--public-url"] { settingsOverrides["publicURL"] = publicURL }
                if let consoleURL = opts["--console-url"] { settingsOverrides["consoleURL"] = consoleURL }
                if args.contains("--path-style") {
                    settingsOverrides["usePathStyle"] = "true"
                } else if args.contains("--no-path-style") {
                    settingsOverrides["usePathStyle"] = "false"
                } else {
                    settingsOverrides["usePathStyle"] = provider.defaultUsePathStyle ? "true" : "false"
                }
            }

            let config = try store.load()
            let instance = ServiceCatalog.makeInstance(
                type: type,
                name: name,
                version: version,
                port: port,
                consolePort: consolePort,
                linkedSiteID: siteID,
                reverbMode: reverbMode,
                customDataDirectory: dataDir,
                settingsOverrides: settingsOverrides,
                existingInstances: config.managedServices
            )
            _ = try store.update { $0.managedServices.append(instance) }
            if instance.isRemote {
                print("Added remote storage \(instance.id) (\(instance.remoteStorageProvider.displayName)) -> \(instance.endpointDisplaySummary)")
            } else {
                let dirSummary = instance.usesCustomDataDirectory ? " (data dir: \(instance.customDataDirectory ?? ""))" : ""
                print("Added service \(instance.id) (\(instance.type.displayName)) on port \(instance.port)\(dirSummary)")
                if availability[type]?.installed != true {
                    print("Note: \(type.displayName) binary not detected yet. Run `herdy service install \(type.rawValue)` to install it.")
                }
            }

        case "install":
            guard let rawType = args.dropFirst().first,
                  let type = ManagedServiceType(rawValue: rawType.lowercased()) else {
                fputs("Usage: herdy service install <type> [--dry-run]\n", stderr)
                Foundation.exit(1)
            }
            if args.contains("--dry-run") {
                if let existing = availability[type]?.primaryPath {
                    print("[OK] \(type.displayName) already installed at \(existing) — skipping")
                } else {
                    print("[DRY-RUN] Would install \(type.displayName) using \(ServiceCatalog.installStrategy(for: type))")
                }
                return
            }
            try manager.installBinary(for: type, phpInstallations: phps) { line in
                print(line)
            }

        case "remove", "rm", "delete":
            guard let id = args.dropFirst().first else {
                fputs("Usage: herdy service remove <id> [--purge]\n", stderr)
                Foundation.exit(1)
            }
            if args.contains("--purge") {
                try manager.deleteData(for: id)
            }
            _ = try store.update { $0.managedServices.removeAll { $0.id == id } }
            print("Removed service \(id)")

        case "env":
            guard let id = args.dropFirst().first else {
                fputs("Usage: herdy service env <id>\n", stderr)
                Foundation.exit(1)
            }
            let config = try store.load()
            guard let svc = config.managedServices.first(where: { $0.id == id }) else {
                fputs("Service '\(id)' not found.\n", stderr)
                Foundation.exit(1)
            }
            print(ServiceCatalog.envSnippet(for: svc))

        case "start":
            guard let id = args.dropFirst().first else {
                fputs("Usage: herdy service start <id>\n", stderr)
                Foundation.exit(1)
            }
            let engine = try HerdyEngine(paths: paths)
            engine.onLogAppended = { entry in
                print("[\(entry.source)] \(entry.message)")
            }
            guard let svc = engine.config.managedServices.first(where: { $0.id == id }) else {
                fputs("Service '\(id)' not found.\n", stderr)
                Foundation.exit(1)
            }
            if svc.isRemote {
                fputs("\(svc.name) is an online/remote storage profile and does not run locally. Use `herdy service env \(svc.id)` to print its .env snippet.\n", stderr)
                Foundation.exit(1)
            }
            try engine.startManagedService(svc.id)
            print("Running \(svc.name) on 127.0.0.1:\(svc.port). Press Ctrl+C to stop.")
            signal(SIGINT, SIG_IGN)
            let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            sigSource.setEventHandler {
                engine.stopManagedService(svc.id)
                Foundation.exit(0)
            }
            sigSource.resume()
            dispatchMain()

        default:
            fputs("Unknown service subcommand: \(sub)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func handleDockerCommand(
        args: [String],
        paths: HerdyPaths,
        store: ConfigStore,
        phpManager: PHPManager
    ) throws {
        let sub = args.first ?? "status"
        let rest = Array(args.dropFirst())
        let opts = parseFlagMap(rest)
        let config = try store.load()
        let colima = ColimaManager()
        let docker = DockerManager(colimaManager: colima)

        let positionalArgs = positionalArguments(in: rest)
        let profile = opts["--profile"] ?? config.docker.activeProfile

        switch sub {
        case "status":
            let status = colima.checkToolStatus(activeProfile: profile)
            let profiles = colima.listProfiles()
            let active = profiles.first { $0.name == profile }
            print("Colima Profile: \(profile)")
            print("VM State:       \(active?.status.label ?? "Not created")")
            if let active {
                print("VM Specs:       \(active.specsSummary) (runtime: \(active.runtime))")
                if let ip = active.address {
                    print("VM Address:     \(ip)")
                }
            }
            print("Socket:         \(colima.socketPath(for: profile))")
            print("Colima Binary:  \(status.colimaPath ?? "missing")")
            print("Docker Binary:  \(status.dockerPath ?? "missing")")
            print("Compose:        \(status.dockerComposePath ?? "missing")\(status.dockerComposeIsPlugin ? " (plugin ready)" : "")")
            print("CLI Context:    \(status.activeDockerContext ?? "unknown")")

        case "profiles", "ls":
            let profiles = colima.listProfiles()
            if profiles.isEmpty {
                print("No Colima profiles found. Start one with `herdy docker start`.")
                return
            }
            print(pad("PROFILE", 16) + pad("STATUS", 12) + pad("RUNTIME", 12) + "SPECS")
            print(String(repeating: "-", count: 72))
            for p in profiles {
                let marker = p.name == config.docker.activeProfile ? "* " : "  "
                print(pad("\(marker)\(p.name)", 16) + pad(p.status.label, 12) + pad(p.runtime, 12) + p.specsSummary)
            }

        case "start":
            let targetProfile = positionalArgs.first ?? profile
            var vmConfig = colima.loadProfileConfig(profile: targetProfile)
            if let cpu = opts["--cpu"].flatMap(Int.init) { vmConfig.cpu = max(1, cpu) }
            if let mem = opts["--memory"].flatMap(Double.init) { vmConfig.memoryGiB = max(1, mem) }
            if let disk = opts["--disk"].flatMap(Int.init) { vmConfig.diskGiB = max(10, disk) }
            try colima.start(config: vmConfig) { print($0) }

        case "stop":
            let targetProfile = positionalArgs.first ?? profile
            try colima.stop(profile: targetProfile) { print($0) }

        case "restart":
            let targetProfile = positionalArgs.first ?? profile
            let vmConfig = colima.loadProfileConfig(profile: targetProfile)
            try colima.restart(config: vmConfig) { print($0) }

        case "ps":
            let showAll = rest.contains("--all") || rest.contains("-a")
            let containers = try docker.listContainers(profile: profile, all: showAll)
            if containers.isEmpty {
                print("No containers found on Colima profile '\(profile)'.")
                return
            }
            print(pad("ID", 14) + pad("NAME", 24) + pad("STATE", 12) + pad("IMAGE", 28) + "PORTS")
            print(String(repeating: "-", count: 96))
            for c in containers {
                let ports = c.ports.map(\.displayLabel).joined(separator: ", ")
                print(pad(c.shortID, 14) + pad(c.name, 24) + pad(c.state.label, 12) + pad(c.image, 28) + ports)
            }

        case "compose":
            let action = positionalArgs.first ?? "ls"
            let phps = phpManager.discoverInstallations()
            let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phps)
            let profiles = colima.listProfiles()
            let vmRunning = profiles.first { $0.name == profile }?.status.isRunning == true
            let stacks = docker.listComposeStacks(
                profile: profile,
                sites: sites,
                customDirs: config.docker.customComposeDirs,
                isVMRunning: vmRunning
            )

            switch action {
            case "ls", "list":
                if stacks.isEmpty {
                    print("No Compose stacks or Herdy site compose files found.")
                    return
                }
                print(pad("NAME", 20) + pad("SOURCE", 20) + pad("STATUS", 18) + "DIRECTORY")
                print(String(repeating: "-", count: 86))
                for s in stacks {
                    print(pad(s.name, 20) + pad(s.source.badgeLabel, 20) + pad(s.status, 18) + s.workingDir)
                }

            case "up", "down":
                let targetArg = positionalArgs.dropFirst().first
                let stack = try resolveComposeStack(
                    target: targetArg,
                    stacks: stacks,
                    sites: sites
                )
                if action == "up" {
                    try docker.composeUp(stack: stack, build: rest.contains("--build"), profile: profile) { print($0) }
                } else {
                    try docker.composeDown(stack: stack, removeVolumes: rest.contains("--volumes") || rest.contains("-v"), profile: profile) { print($0) }
                }

            default:
                fputs("Usage: herdy docker compose <ls|up|down> [site-or-path] [--profile <name>]\n", stderr)
                Foundation.exit(1)
            }

        case "install":
            try colima.installMissingTools { print($0) }

        default:
            fputs("Unknown docker subcommand: \(sub)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func positionalArguments(in args: [String]) -> [String] {
        var result: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                if i + 1 < args.count && !args[i + 1].hasPrefix("-") {
                    i += 2
                } else {
                    i += 1
                }
            } else if arg.hasPrefix("-") {
                i += 1
            } else {
                result.append(arg)
                i += 1
            }
        }
        return result
    }

    private static func resolveComposeStack(
        target: String?,
        stacks: [DockerComposeStack],
        sites: [DetectedSite]
    ) throws -> DockerComposeStack {
        let cwd = FileManager.default.currentDirectoryPath
        let rawTarget = target ?? cwd
        let expanded = NSString(string: rawTarget).expandingTildeInPath
        let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path

        if let byDir = stacks.first(where: { !$0.workingDir.isEmpty && URL(fileURLWithPath: $0.workingDir).standardizedFileURL.path == stdPath }) {
            return byDir
        }
        let slug = ProjectDetector.sanitizeSlug(rawTarget)
        if let byName = stacks.first(where: { $0.name.caseInsensitiveCompare(rawTarget) == .orderedSame || $0.name == slug }) {
            return byName
        }
        if let site = sites.first(where: { $0.id == slug || $0.name.caseInsensitiveCompare(rawTarget) == .orderedSame }),
           let siteStack = stacks.first(where: {
               if case .herdySite(let id, _) = $0.source { return id == site.id }
               return false
           }) {
            return siteStack
        }
        let files = DockerOutputParser.discoverComposeFiles(in: stdPath)
        if !files.isEmpty {
            let folderName = URL(fileURLWithPath: stdPath).lastPathComponent
            return DockerComposeStack(
                id: stdPath,
                name: folderName.isEmpty ? "compose" : folderName,
                status: "Not started",
                configFiles: files,
                workingDir: stdPath,
                source: .customFolder
            )
        }
        throw DockerError.invalidInput("No Compose stack or compose.yaml found for '\(rawTarget)'.")
    }

    private static func handleLogsCommand(
        args: [String],
        paths: HerdyPaths,
        store: ConfigStore,
        phpManager: PHPManager
    ) throws {
        let opts = parseFlagMap(args)
        let target = args.first(where: { !$0.hasPrefix("-") })
        let limit = opts["--lines"].flatMap(Int.init) ?? 50

        let config = try store.load()
        let phps = phpManager.discoverInstallations()
        let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phps)
        let files = LogFileWatcher.discoverLogFiles(sites: sites, paths: paths)

        if files.isEmpty {
            print("No application or PHP-FPM log files found yet.")
            return
        }

        let matching: [DiscoveredLogFile]
        if let target {
            matching = files.filter {
                $0.sourceLabel.lowercased() == target.lowercased() ||
                    $0.name.lowercased().contains(target.lowercased())
            }
        } else {
            matching = files
        }

        if matching.isEmpty {
            print("No log files matching '\(target ?? "")'. Available files:")
            for f in files {
                print("  [\(f.sourceLabel)] \(f.path)")
            }
            return
        }

        for file in matching {
            print("=== [\(file.sourceLabel)] \(file.name) (\(file.path)) ===")
            let (text, _) = LogFileWatcher.readTailText(path: file.path)
            let entries = LogFileWatcher.parseLogText(text, source: file.sourceLabel, filePath: file.path)
            for entry in entries.suffix(limit) {
                let ts = entry.timestamp.map { "[\($0)] " } ?? ""
                print("\(ts)\(entry.level.displayName): \(entry.summary)")
                if let details = entry.details {
                    print(details)
                }
            }
        }
    }

    private static func handleExposeCommand(args: [String], paths: HerdyPaths) throws {
        let opts = parseFlagMap(args)
        let cwd = FileManager.default.currentDirectoryPath
        let rawSite = args.first(where: { !$0.hasPrefix("-") }) ?? URL(fileURLWithPath: cwd).lastPathComponent
        let siteID = ProjectDetector.sanitizeSlug(rawSite)

        let provider: ExposeProvider
        switch opts["--provider"]?.lowercased() {
        case "tailscale-serve", "tailscale":
            provider = .tailscaleServe
        case "tailscale-funnel", "funnel":
            provider = .tailscaleFunnel
        case "cloudflare-named":
            provider = .cloudflareNamed
        default:
            provider = .cloudflareQuick
        }

        let engine = try HerdyEngine(paths: paths)
        engine.onLogAppended = { entry in
            print("[\(entry.source)] \(entry.message)")
        }
        engine.onExposeSessionsChanged = { sessions in
            for s in sessions {
                if let url = s.publicURL {
                    print(">>> Public URL (\(s.provider.shortName)): \(url)")
                }
            }
        }

        let session = try engine.startExpose(siteID: siteID, provider: provider)
        if let url = session.publicURL {
            print("Sharing \(session.siteDomain) at: \(url)")
        } else {
            print("Starting \(provider.displayName) for \(session.siteDomain)...")
        }
        print("Press Ctrl+C to stop sharing.")

        signal(SIGINT, SIG_IGN)
        let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigSource.setEventHandler {
            engine.shutdown()
            Foundation.exit(0)
        }
        sigSource.resume()
        dispatchMain()
    }

    private static func parseFlagMap(_ args: [String]) -> [String: String] {
        var map: [String: String] = [:]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") && i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                map[arg] = args[i + 1]
                i += 2
            } else {
                i += 1
            }
        }
        return map
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        if s.count >= width { return s + " " }
        return s + String(repeating: " ", count: width - s.count)
    }

    private static func printHelp() {
        print("""
        herdy — Zero-config local web development for PHP, JS/Node/Bun, Python, Rust & Static sites

        USAGE:
          herdy sites                        List all detected sites and their URLs/runtimes
          herdy park [path]                  Park a projects directory (default: current dir)
          herdy unpark [path]                Remove a parked directory
          herdy link [name] [path]           Link a specific project folder as <name>.<tld>
          herdy unlink [name]                Unlink a linked site
          herdy php list                     List discovered PHP-FPM installations
          herdy php use <version>            Set global default PHP version (e.g. 8.4)
          herdy php isolate <ver> [site]     Pin a specific site to a PHP version
          herdy runtime list [kind]          List discovered PHP, Node.js, Bun, and Python runtimes
          herdy runtime use <kind> <ver>     Set global default runtime version (php|node|bun|python)
          herdy runtime install <kind> [ver] Install a runtime version (e.g. node 22, bun, python 3.13)
          herdy runtime uninstall <kind> [ver] Uninstall a runtime version (e.g. php 8.3, node 20, bun)
          herdy secure <site>                Enable HTTPS for a site
          herdy unsecure <site>              Disable HTTPS for a site
          herdy ports [standard|coexist]     Switch between 80/443 and 8080/8443
          herdy caddyfile                    Print the generated Caddyfile
          herdy doctor                       Check Caddy, PHP-FPM, DNS resolver, and ports
          herdy install-deps [--dry-run]     Install missing Caddy / PHP via Homebrew (skips installed)
          herdy setup [--apply] [--dry-run]  Print macOS setup commands (or apply dependency install)
          herdy service list                 List available & configured managed services
          herdy service add <type> [opts]    Add MySQL, PostgreSQL, Redis, Reverb, Search, S3 service
          herdy service install <type>       Install a managed service binary (idempotent)
          herdy service start|remove|env <id> Start, remove, or print .env for a service
          herdy docker status|profiles       Inspect Colima VM & Docker CLI status
          herdy docker start|stop|restart [p] Start, stop, or restart a Colima VM profile
          herdy docker ps [--all]            List Docker containers on active Colima VM
          herdy docker compose ls|up|down    List or control Compose stacks & site compose files
          herdy docker install               Install Colima, Docker, Compose & Buildx via Homebrew
          herdy logs [site] [--lines N]      Inspect application & PHP-FPM logs
          herdy expose [site] [--provider p] Share site via cloudflare | tailscale-serve | tailscale-funnel
          herdy start [site]                 Start a polyglot site's dev server in foreground
          herdy stop [site]                  Stop a site started by the app or CLI
          herdy status <site>                Show the site's shared process state
          herdy mcp                          Serve read-only site tools over stdio
          herdy serve [site]                 Run DNS + PHP-FPM + Caddy (+ optional site)
        """)
    }
}

await CLI.run()
