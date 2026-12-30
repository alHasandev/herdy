import Foundation

public enum ProjectDetector {
    public static func sanitizeSlug(_ raw: String) -> String {
        let lower = raw.lowercased()
        var slug = ""
        var previousHyphen = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                previousHyphen = false
            } else if !previousHyphen && !slug.isEmpty {
                slug.append("-")
                previousHyphen = true
            }
        }
        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        return slug.isEmpty ? "site" : slug
    }

    public static func scanAllSites(
        config: HerdyConfig,
        installedPHPs: [PHPInstallation]
    ) -> [DetectedSite] {
        let fm = FileManager.default
        var candidates: [(name: String, path: String, isLinked: Bool)] = []
        var seenNames = Set<String>()

        for (name, path) in config.linkedSites.sorted(by: { $0.key < $1.key }) {
            let cleanPath = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: cleanPath, isDirectory: &isDir), isDir.boolValue {
                let slug = sanitizeSlug(name)
                if seenNames.insert(slug).inserted {
                    candidates.append((slug, cleanPath, true))
                }
            }
        }

        for parkedRaw in config.parkedPaths {
            let parked = URL(fileURLWithPath: NSString(string: parkedRaw).expandingTildeInPath).standardizedFileURL.path
            guard let children = try? fm.contentsOfDirectory(atPath: parked) else {
                continue
            }
            for child in children.sorted() {
                if child.hasPrefix(".") {
                    continue
                }
                let childPath = (parked as NSString).appendingPathComponent(child)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: childPath, isDirectory: &isDir), isDir.boolValue {
                    let slug = sanitizeSlug(child)
                    if seenNames.insert(slug).inserted {
                        candidates.append((slug, childPath, false))
                    }
                }
            }
        }

        var usedPorts = Set<Int>()
        for (_, override) in config.siteOverrides {
            if let p = override.port {
                usedPorts.insert(p)
            }
        }

        return candidates.map { item in
            let override = config.siteOverrides[item.name]
            let port = ConfigStore.allocatePort(
                for: item.name,
                basePort: config.baseProxyPort,
                existingPorts: &usedPorts,
                preferredPort: override?.port
            )
            return detectProject(
                name: item.name,
                path: item.path,
                config: config,
                installedPHPs: installedPHPs,
                assignedPort: port,
                isLinked: item.isLinked
            )
        }
    }

    public static func detectProject(
        name: String,
        path: String,
        config: HerdyConfig,
        installedPHPs: [PHPInstallation],
        assignedPort: Int,
        isLinked: Bool = false
    ) -> DetectedSite {
        let fm = FileManager.default
        let tomlPath = (path as NSString).appendingPathComponent("herdy.toml")
        var services: [String] = []
        var projectToml = ""
        var tomlOverride: SiteOverride? = nil
        if let tomlContent = try? String(contentsOfFile: tomlPath, encoding: .utf8) {
            projectToml = tomlContent
            services = HerdyTomlParser.serviceCommands(tomlContent)
            tomlOverride = HerdyTomlParser.parse(tomlContent)
        }

        let uiOverride = config.siteOverrides[name]
        let mergedOverride = mergeOverrides(base: tomlOverride, top: uiOverride)
        // An explicit legacy marker remains readable, but discovery uses project capabilities only.
        let legacy = mergedOverride.command == ProjectServices.pilotCommand
        let wantsNative = legacy || mergedOverride.command == NativeProfile.command || mergedOverride.command == nil
        let native = wantsNative ? NativeProfile.discover(path, settings: mergedOverride) : nil
        let pilot = native == nil && legacy
        let localPort = native?.localOnly == true ? mergedOverride.env?["LOCAL_PILOT_PORT"].flatMap(Int.init) : nil
        let effectivePort = pilot ? ProjectServices.pilotPort : localPort ?? native?.fixedPort ?? mergedOverride.port ?? assignedPort

        let detected: InferredRuntime
        if let native {
            detected = InferredRuntime(runtime: .rust, documentRoot: native.embedded ? "." : native.output, command: NativeProfile.command)
        } else if pilot {
            detected = InferredRuntime(runtime: .rust, documentRoot: ".", command: ProjectServices.pilotCommand)
        } else {
            detected = inferRuntime(path: path, port: effectivePort, fileManager: fm, packageManager: mergedOverride.packageManager)
        }

        let domain = normalizeDomain(
            raw: mergedOverride.domain,
            siteName: name,
            tld: config.tld
        )
        // The server accepts exactly this HTTPS origin or the original loopback URL.
        let pilotHTTPS = domain == ProjectServices.pilotDomain && config.httpsPort == 443
        let https = native?.localOnly == true
            ? (native?.secureOrigin == "https://" + domain && config.httpsPort == 443 && mergedOverride.https != false)
            : pilot ? (pilotHTTPS && mergedOverride.https != false)
            : mergedOverride.https ?? (detected.runtime != .laravelRust)
        let command = native != nil ? NativeProfile.command : mergedOverride.command ?? detected.command
        let docRoot = mergedOverride.documentRoot ?? detected.documentRoot

        let commandManager = JavaScriptPackageManager.fromCommand(mergedOverride.command)
        let runtime: RuntimeKind
        if let cmd = mergedOverride.command, !cmd.isEmpty, detected.runtime == .staticSite {
            runtime = .custom
        } else if let commandManager, detected.runtime == .node || detected.runtime == .bun {
            runtime = commandManager == .bun ? .bun : .node
        } else {
            runtime = detected.runtime
        }

        let defaultPHP = config.globalPHPVersion ?? installedPHPs.first?.version
        let phpVersion: String? = runtime.usesPHPFPM
            ? (mergedOverride.phpVersion ?? defaultPHP)
            : nil

        let autoStart = mergedOverride.autoStart ?? false
        var env = mergedOverride.env ?? [:]
        if let native {
            if native.localOnly {
                env["ORIGIN"] = https ? "https://" + domain : native.localOrigin
                env["LOCAL_PILOT"] = "1"
            }
            if native.laravel {
                let origin = DetectedSite.urlString(domain: domain, https: https, httpPort: config.httpPort, httpsPort: config.httpsPort)
                for key in ["APP_URL", "FRONTEND_ORIGIN", "CORS_ALLOWED_ORIGINS"] { env[key] = env[key] ?? origin }
                env["TRUSTED_HOSTS"] = env["TRUSTED_HOSTS"] ?? domain + ",localhost,127.0.0.1"
            }
        }
        if pilot {
            env["ORIGIN"] = https ? "https://\(domain)" : ProjectServices.pilotURL
        }
        if runtime == .laravelRust {
            env["SERVER_HOST"] = env["SERVER_HOST"] ?? "127.0.0.1"
            env["SERVER_PORT"] = env["SERVER_PORT"] ?? String(effectivePort)
            env["APP_URL"] = env["APP_URL"] ?? DetectedSite.urlString(
                domain: domain, https: https, httpPort: config.httpPort, httpsPort: config.httpsPort
            )
        }
        let api = runtime.usesReverseProxy ? BunWebAPIPort.detect(
            in: URL(fileURLWithPath: path, isDirectory: true), command: command, webPort: effectivePort, environment: env
        ) : nil
        let named = command.flatMap { HerdyTomlParser.script($0, in: projectToml) }
        let apiPort = named?.apiPort ?? api.map { mergedOverride.apiPort ?? $0.port }
        if let api, let apiPort, apiPort != api.port {
            var url = api.url
            url.port = apiPort
            env["APP_PORT"] = String(apiPort)
            env["API_BASE_URL"] = url.string
        }
        let logFiles = mergedOverride.logFiles ?? []

        var result = DetectedSite(
            id: name,
            name: name,
            domain: domain,
            path: path,
            runtime: runtime,
            documentRoot: docRoot,
            command: command,
            port: runtime.usesReverseProxy ? effectivePort : nil,
            phpVersion: phpVersion,
            https: https,
            isLinked: isLinked,
            hasHerdyToml: tomlOverride != nil,
            varlockSecrets: uiOverride?.varlockSecrets == true,
            varlockEnabled: uiOverride?.varlockEnabled == true,
            autoStart: autoStart,
            env: env,
            logFiles: logFiles,
            apiPort: apiPort,
            healthRoute: mergedOverride.healthRoute ?? (pilot || native != nil ? "/" : nil),
            hasCustomCommand: mergedOverride.command != nil,
            managerOverride: mergedOverride.packageManager ?? commandManager,
            serviceCommands: services
        )
        result.nativeProfile = native
        return result
    }

    private static func mergeOverrides(base: SiteOverride?, top: SiteOverride?) -> SiteOverride {
        var env = base?.env ?? [:]
        if let topEnv = top?.env {
            for (k, v) in topEnv {
                env[k] = v
            }
        }
        var settings = SiteOverride(
            domain: top?.domain ?? base?.domain,
            https: top?.https ?? base?.https,
            phpVersion: top?.phpVersion ?? base?.phpVersion,
            packageManager: top?.packageManager ?? base?.packageManager,
            command: top?.command ?? base?.command,
            port: top?.port ?? base?.port,
            documentRoot: top?.documentRoot ?? base?.documentRoot,
            autoStart: top?.autoStart ?? base?.autoStart,
            env: env.isEmpty ? nil : env,
            logFiles: top?.logFiles ?? base?.logFiles,
            apiPort: top?.apiPort ?? base?.apiPort,
            healthRoute: top?.healthRoute ?? base?.healthRoute
        )
        settings.profile = top?.profile ?? base?.profile
        settings.clientDir = top?.clientDir ?? base?.clientDir
        settings.serverDir = top?.serverDir ?? base?.serverDir
        settings.webMode = top?.webMode ?? base?.webMode
        settings.apiPrefix = top?.apiPrefix ?? base?.apiPrefix
        settings.database = top?.database ?? base?.database
        return settings
    }

    private static func normalizeDomain(raw: String?, siteName: String, tld: String) -> String {
        let cleanTld = tld.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "\(siteName).\(cleanTld)"
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.contains(".") {
            return trimmed
        }
        return "\(trimmed).\(cleanTld)"
    }

    private struct InferredRuntime {
        let runtime: RuntimeKind
        let documentRoot: String
        let command: String?
    }

    private static func inferRuntime(
        path: String,
        port: Int,
        fileManager fm: FileManager,
        packageManager: JavaScriptPackageManager?,
        scanApps: Bool = true
    ) -> InferredRuntime {
        func exists(_ rel: String) -> Bool {
            fm.fileExists(atPath: (path as NSString).appendingPathComponent(rel))
        }

        // 1. PHP ecosystems (zero-config PHP-FPM)
        if exists("artisan") && exists("composer.json") {
            return InferredRuntime(runtime: .laravel, documentRoot: exists("public") ? "public" : ".", command: nil)
        }
        if exists("bin/console") && exists("composer.json") {
            return InferredRuntime(runtime: .symfony, documentRoot: exists("public") ? "public" : ".", command: nil)
        }
        if exists("wp-config.php") || exists("wp-includes/version.php") {
            return InferredRuntime(runtime: .wordpress, documentRoot: ".", command: nil)
        }
        if exists("composer.json") || exists("public/index.php") || exists("index.php") {
            let docRoot = exists("public/index.php") ? "public" : "."
            return InferredRuntime(runtime: .php, documentRoot: docRoot, command: nil)
        }

        // Laravel Rust's starter includes Vite, but Caddy must target the Rust server.
        if exists("Cargo.toml"), isLaravelRustProject(path: path) {
            let manifest = readPackageManifest(path: path)
            let scripts = manifest["scripts"] as? [String: String]
            let manager = packageManager ?? JavaScriptPackageManager.infer(manifest: manifest, exists: exists)
            let command = scripts?["dev"]?.isEmpty == false ? "\(manager.rawValue) run dev" : "cargo run"
            return InferredRuntime(runtime: .laravelRust, documentRoot: ".", command: command)
        }

        // 2. JavaScript / Node / Bun
        if exists("package.json") || exists("bunfig.toml") {
            return inferJavaScriptRuntime(path: path, port: port, packageManager: packageManager, exists: exists)
        }

        // 3. Python
        if exists("manage.py") || exists("pyproject.toml") || exists("requirements.txt") || exists("app.py") || exists("main.py") {
            return inferPythonRuntime(path: path, port: port, exists: exists)
        }

        // 4. Rust
        if exists("Cargo.toml") {
            return inferRustRuntime(path: path, port: port, exists: exists)
        }

        // Only infer an entry point when the workspace is unambiguous.
        if scanApps {
            let candidates = ["apps/web", "apps/client", "apps/server", "apps/api"].compactMap { dir -> InferredRuntime? in
                guard exists(dir) else { return nil }
                let child = inferRuntime(path: (path as NSString).appendingPathComponent(dir),
                                         port: port, fileManager: fm, packageManager: packageManager, scanApps: false)
                guard let command = child.command else { return nil }
                return InferredRuntime(runtime: child.runtime, documentRoot: dir, command: "cd \(dir) && \(command)")
            }
            if candidates.count == 1 { return candidates[0] }
        }

        // 5. Static HTML
        if exists("public/index.html") {
            return InferredRuntime(runtime: .staticSite, documentRoot: "public", command: nil)
        }
        if exists("dist/index.html") {
            return InferredRuntime(runtime: .staticSite, documentRoot: "dist", command: nil)
        }
        if exists("index.html") {
            return InferredRuntime(runtime: .staticSite, documentRoot: ".", command: nil)
        }

        return InferredRuntime(runtime: .custom, documentRoot: ".", command: nil)
    }

    private static func isLaravelRustProject(path: String) -> Bool {
        let cargoPath = (path as NSString).appendingPathComponent("Cargo.toml")
        guard let manifest = try? String(contentsOfFile: cargoPath, encoding: .utf8) else { return false }
        return HerdyTomlParser.lines(in: manifest).contains { line in
            line.header == "dependencies.laravel-rust"
                || (line.section == "dependencies" && line.key == "laravel-rust")
        }
    }

    private static func readPackageManifest(path: String) -> [String: Any] {
        let packageURL = URL(fileURLWithPath: path).appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: packageURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return json
    }

    private static func inferJavaScriptRuntime(
        path: String,
        port: Int,
        packageManager: JavaScriptPackageManager?,
        exists: (String) -> Bool
    ) -> InferredRuntime {
        let manifest = readPackageManifest(path: path)
        let scripts = manifest["scripts"] as? [String: String] ?? [:]
        let dependencies = manifest["dependencies"] as? [String: String] ?? [:]
        let devDependencies = manifest["devDependencies"] as? [String: String] ?? [:]
        let allDeps = dependencies.merging(devDependencies) { _, devVersion in devVersion }

        let manager = packageManager ?? JavaScriptPackageManager.infer(manifest: manifest, exists: exists)
        let runner = manager.rawValue
        let executable = runner == "npm" ? "npm exec --" : runner == "bun" ? "bunx" : "\(runner) exec"
        let runPrefix = (manager == .npm || manager == .bun) ? "\(runner) run" : runner

        let devScript = scripts["dev"] ?? ""
        let startScript = scripts["start"] ?? ""
        let hasDev = scripts["dev"] != nil
        let hasStart = scripts["start"] != nil

        if allDeps["next"] != nil || devScript.contains("next") {
            let cmd = hasDev
                ? "\(runPrefix) dev -- --port \(port) --hostname 127.0.0.1"
                : "\(executable) next dev -p \(port) -H 127.0.0.1"
            return InferredRuntime(runtime: .nextjs, documentRoot: ".", command: cmd)
        }

        if allDeps["nuxt"] != nil || devScript.contains("nuxt") {
            let cmd = hasDev
                ? "PORT=\(port) HOST=127.0.0.1 \(runPrefix) dev -- --port \(port) --host 127.0.0.1"
                : "PORT=\(port) HOST=127.0.0.1 \(executable) nuxt dev --port \(port) --host 127.0.0.1"
            return InferredRuntime(runtime: .nuxt, documentRoot: ".", command: cmd)
        }

        if allDeps["astro"] != nil || devScript.contains("astro") {
            let cmd = hasDev
                ? "\(runPrefix) dev -- --port \(port) --host 127.0.0.1"
                : "\(executable) astro dev --port \(port) --host 127.0.0.1"
            return InferredRuntime(runtime: .astro, documentRoot: ".", command: cmd)
        }

        if allDeps["vite"] != nil || devScript.contains("vite") || exists("vite.config.ts") || exists("vite.config.js") {
            let extraSep = (runner == "npm" || runner == "bun") ? " --" : ""
            let arguments = "--port \(port) --host 127.0.0.1 --strictPort"
            let cmd = hasDev
                ? "\(runPrefix) dev\(extraSep) \(arguments)"
                : "\(executable) vite \(arguments)"
            return InferredRuntime(runtime: .vite, documentRoot: ".", command: cmd)
        }

        if manager == .bun {
            let cmd: String
            if hasDev {
                cmd = "PORT=\(port) HOST=127.0.0.1 bun run dev"
            } else if hasStart {
                cmd = "PORT=\(port) HOST=127.0.0.1 bun run start"
            } else if exists("src/index.ts") {
                cmd = "PORT=\(port) HOST=127.0.0.1 bun run --hot src/index.ts"
            } else if exists("index.ts") {
                cmd = "PORT=\(port) HOST=127.0.0.1 bun run --hot index.ts"
            } else {
                cmd = "PORT=\(port) HOST=127.0.0.1 bun run index.js"
            }
            return InferredRuntime(runtime: .bun, documentRoot: ".", command: cmd)
        }

        let nodeCmd: String
        if hasDev {
            nodeCmd = "PORT=\(port) HOST=127.0.0.1 \(runPrefix) dev"
        } else if hasStart {
            nodeCmd = "PORT=\(port) HOST=127.0.0.1 \(runPrefix) start"
        } else if !startScript.isEmpty {
            nodeCmd = "PORT=\(port) HOST=127.0.0.1 \(startScript)"
        } else if exists("server.js") {
            nodeCmd = "PORT=\(port) HOST=127.0.0.1 node server.js"
        } else {
            nodeCmd = "PORT=\(port) HOST=127.0.0.1 node index.js"
        }
        return InferredRuntime(runtime: .node, documentRoot: ".", command: nodeCmd)
    }

    private static func inferPythonRuntime(
        path: String,
        port: Int,
        exists: (String) -> Bool
    ) -> InferredRuntime {
        let pythonExec: String
        if exists(".venv/bin/python") {
            pythonExec = ".venv/bin/python"
        } else if exists("venv/bin/python") {
            pythonExec = "venv/bin/python"
        } else if exists("uv.lock") {
            pythonExec = "uv run python"
        } else {
            pythonExec = "python3"
        }

        if exists("manage.py") {
            return InferredRuntime(
                runtime: .django,
                documentRoot: ".",
                command: "\(pythonExec) manage.py runserver 127.0.0.1:\(port)"
            )
        }

        let pyproject = (try? String(contentsOfFile: (path as NSString).appendingPathComponent("pyproject.toml"), encoding: .utf8)) ?? ""
        let requirements = (try? String(contentsOfFile: (path as NSString).appendingPathComponent("requirements.txt"), encoding: .utf8)) ?? ""
        let combined = (pyproject + "\n" + requirements).lowercased()

        if combined.contains("fastapi") || combined.contains("uvicorn") {
            let entryModule = exists("app/main.py") ? "app.main:app" : "main:app"
            return InferredRuntime(
                runtime: .fastapi,
                documentRoot: ".",
                command: "\(pythonExec) -m uvicorn \(entryModule) --host 127.0.0.1 --port \(port) --reload"
            )
        }

        if combined.contains("flask") {
            return InferredRuntime(
                runtime: .flask,
                documentRoot: ".",
                command: "\(pythonExec) -m flask run --host 127.0.0.1 --port \(port)"
            )
        }

        if exists("main.py") {
            return InferredRuntime(
                runtime: .python,
                documentRoot: ".",
                command: "PORT=\(port) HOST=127.0.0.1 \(pythonExec) main.py"
            )
        }

        return InferredRuntime(
            runtime: .python,
            documentRoot: ".",
            command: "\(pythonExec) -m http.server \(port) --bind 127.0.0.1"
        )
    }

    private static func inferRustRuntime(
        path: String,
        port: Int,
        exists: (String) -> Bool
    ) -> InferredRuntime {
        if exists("Trunk.toml") {
            return InferredRuntime(
                runtime: .rustTrunk,
                documentRoot: ".",
                command: "trunk serve --address 127.0.0.1 --port \(port)"
            )
        }

        let cargo = (try? String(contentsOfFile: (path as NSString).appendingPathComponent("Cargo.toml"), encoding: .utf8))?.lowercased() ?? ""
        if cargo.contains("leptos") {
            return InferredRuntime(
                runtime: .rustLeptos,
                documentRoot: ".",
                command: "LEPTOS_SITE_ADDR=127.0.0.1:\(port) cargo leptos watch"
            )
        }

        return InferredRuntime(
            runtime: .rust,
            documentRoot: ".",
            command: "HOST=127.0.0.1 PORT=\(port) cargo run"
        )
    }
}
