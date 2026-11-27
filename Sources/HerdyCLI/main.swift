import Foundation
import HerdyCore

struct CLI {
    static func run() {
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
                print("Linked \(slug).\(config.tld) -> \(path)")

            case "unlink":
                let cwd = FileManager.default.currentDirectoryPath
                let name = args.dropFirst().first ?? URL(fileURLWithPath: cwd).lastPathComponent
                _ = try store.unlink(name: name)
                print("Unlinked: \(name)")

            case "php":
                try handlePHP(args: Array(args.dropFirst()), store: store, phpManager: phpManager)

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

            case "doctor", "status":
                let config = try store.load()
                let phps = phpManager.discoverInstallations()
                let diag = Diagnostics.diagnose(config: config, caddyManager: caddyManager, phpManager: phpManager)
                printDiagnostics(diag, config: config, phps: phps, paths: paths)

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

            case "serve":
                try runForegroundServer(paths: paths, targetSite: args.dropFirst().first)

            case "start":
                try runSingleSiteForeground(paths: paths, siteArg: args.dropFirst().first)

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
            print(pad(site.name, 20) + pad(site.runtime.displayName, 16) + pad(target, 16) + url)
        }
    }

    private static func printDiagnostics(
        _ diag: EnvironmentDiagnostics,
        config: HerdyConfig,
        phps: [PHPInstallation],
        paths: HerdyPaths
    ) {
        print("Herdy Home:   \(paths.rootDir.path)")
        print("TLD:          *.\(config.tld)")
        print("Ports:        HTTP :\(config.httpPort) | HTTPS :\(config.httpsPort) | DNS :\(config.dnsPort)")
        print("Caddy:        \(diag.caddyPath ?? "MISSING (brew install caddy)") \(diag.caddyVersion.map { "(\($0))" } ?? "")")
        print("PHP-FPM:      \(phps.isEmpty ? "None" : phps.map(\.version).joined(separator: ", "))")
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
    }

    private static func runForegroundServer(paths: HerdyPaths, targetSite: String?) throws {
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
        let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigSource.setEventHandler {
            print("\nShutting down Herdy...")
            engine.shutdown()
            Foundation.exit(0)
        }
        sigSource.resume()
        dispatchMain()
    }

    private static func runSingleSiteForeground(paths: HerdyPaths, siteArg: String?) throws {
        let engine = try HerdyEngine(paths: paths)
        engine.onLogAppended = { entry in
            print("[\(entry.source)] \(entry.message)")
        }

        let cwd = FileManager.default.currentDirectoryPath
        let slug = ProjectDetector.sanitizeSlug(siteArg ?? URL(fileURLWithPath: cwd).lastPathComponent)
        guard let site = engine.sites.first(where: { $0.id == slug }) else {
            fputs("Site '\(slug)' not found in parked/linked sites.\n", stderr)
            Foundation.exit(1)
        }

        try engine.startSite(site.id)
        print("Running \(site.name) (\(site.runtime.displayName)) on 127.0.0.1:\(site.port ?? 0). Press Ctrl+C to stop.")
        signal(SIGINT, SIG_IGN)
        let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigSource.setEventHandler {
            engine.stopSite(site.id)
            Foundation.exit(0)
        }
        sigSource.resume()
        dispatchMain()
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
          herdy secure <site>                Enable HTTPS for a site
          herdy unsecure <site>              Disable HTTPS for a site
          herdy ports [standard|coexist]     Switch between 80/443 and 8080/8443
          herdy caddyfile                    Print the generated Caddyfile
          herdy doctor                       Check Caddy, PHP-FPM, DNS resolver, and ports
          herdy install-deps [--dry-run]     Install missing Caddy / PHP via Homebrew (skips installed)
          herdy setup [--apply] [--dry-run]  Print macOS setup commands (or apply dependency install)
          herdy start [site]                 Start a polyglot site's dev server in foreground
          herdy serve [site]                 Run DNS + PHP-FPM + Caddy (+ optional site)
        """)
    }
}

CLI.run()
