import Darwin
import Foundation

public struct ServiceLaunchSpec: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let workingDirectory: String
    public let environment: [String: String]
    public let dataDirectory: String
    public let initExecutable: String?
    public let initArguments: [String]?
    public let initMarkerPath: String?
    public let configFilePath: String?
    public let configFileContents: String?
}

public enum ManagedServiceError: LocalizedError {
    case binaryNotFound(ManagedServiceType)
    case missingLinkedSite(String)
    case standaloneReverbNotProvisioned
    case installFailed(String)
    case uninstallFailed(String)
    case invalidDataDirectory(String)
    case portInUse(port: Int, processName: String, pid: Int32?)
    case remoteServiceNotStartable(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let type):
            return "\(type.displayName) is not installed yet. Click Install first."
        case .missingLinkedSite(let siteID):
            return "Linked site '\(siteID)' was not found."
        case .standaloneReverbNotProvisioned:
            return "Standalone Reverb runtime is not installed yet. Click Install to provision it."
        case .installFailed(let msg):
            return "Failed to install service: \(msg)"
        case .uninstallFailed(let msg):
            return "Failed to uninstall service: \(msg)"
        case .invalidDataDirectory(let msg):
            return msg
        case .portInUse(let port, let processName, let pid):
            let pidPart = pid.map { " (PID \($0))" } ?? ""
            return "Port \(port) is already in use by \(processName)\(pidPart). Stop that service (e.g. `brew services stop ...`) or change this service's port."
        case .remoteServiceNotStartable(let name):
            return "\(name) is a remote/online service and does not run as a local process."
        }
    }
}

public final class ManagedServiceManager {
    public let paths: HerdyPaths

    private struct RunningService {
        let type: ManagedServiceType
        let standaloneReverb: Bool
        let process: Process
        let outPipe: Pipe
        let errPipe: Pipe
    }

    private var running: [String: RunningService] = [:]
    private var states: [String: ProcessState] = [:]
    private let lock = NSLock()

    public var onLog: ((LogEntry) -> Void)?
    public var onStateChange: ((String, ProcessState) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths()) {
        self.paths = paths
    }

    public func state(for id: String) -> ProcessState {
        lock.lock()
        defer { lock.unlock() }
        return states[id] ?? .stopped
    }

    public func allStates() -> [String: ProcessState] {
        lock.lock()
        defer { lock.unlock() }
        return states
    }

    public func buildLaunchSpec(
        for instance: ManagedServiceInstance,
        sites: [DetectedSite],
        phpInstallations: [PHPInstallation]
    ) throws -> ServiceLaunchSpec {
        let versions = ServiceCatalog.discoverVersions(for: instance.type, paths: paths, phpInstallations: phpInstallations)
        let chosenVersion: ServiceBinaryVersion?
        if let requested = instance.version, !requested.isEmpty {
            chosenVersion = versions.first(where: { $0.version == requested }) ?? versions.first
        } else {
            chosenVersion = versions.first
        }

        let dataDir = ServiceCatalog.resolveDataDirectory(for: instance, paths: paths)
        let configDir = paths.serviceConfigDir(for: instance.id).path
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:\(home)/.composer/vendor/bin:/usr/local/bin:\(basePath)"

        switch instance.type {
        case .mysql:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.mysql) }
            let sock = paths.runDir.appendingPathComponent("mysql-\(instance.id).sock").path
            let marker = (dataDir as NSString).appendingPathComponent("mysql")
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "--datadir=\(dataDir)",
                    "--port=\(instance.port)",
                    "--bind-address=127.0.0.1",
                    "--socket=\(sock)",
                    "--mysqlx=0"
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: ver.executablePath,
                initArguments: ["--initialize-insecure", "--datadir=\(dataDir)"],
                initMarkerPath: marker,
                configFilePath: nil,
                configFileContents: nil
            )

        case .postgresql:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.postgresql) }
            let initdbPath = (ver.binDir as NSString).appendingPathComponent("initdb")
            let marker = (dataDir as NSString).appendingPathComponent("PG_VERSION")
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "-D", dataDir,
                    "-p", String(instance.port),
                    "-h", "127.0.0.1",
                    "-k", paths.runDir.path
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: initdbPath,
                initArguments: ["-D", dataDir, "-U", instance.settings["dbUser"] ?? "postgres", "--auth=trust", "--encoding=UTF8"],
                initMarkerPath: marker,
                configFilePath: nil,
                configFileContents: nil
            )

        case .redis:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.redis) }
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "--port", String(instance.port),
                    "--bind", "127.0.0.1",
                    "--dir", dataDir,
                    "--appendonly", "yes",
                    "--daemonize", "no"
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: nil,
                configFileContents: nil
            )

        case .reverb:
            guard let phpVer = chosenVersion else { throw ManagedServiceError.binaryNotFound(.reverb) }
            let mode = instance.reverbMode ?? (instance.linkedSiteID != nil ? "project" : "standalone")
            let workDir: String
            if mode == "project" {
                guard let siteID = instance.linkedSiteID,
                      let site = sites.first(where: { $0.id == siteID }) else {
                    throw ManagedServiceError.missingLinkedSite(instance.linkedSiteID ?? "")
                }
                workDir = site.path
            } else {
                workDir = paths.reverbRuntimeDir.path
                let artisanPath = (workDir as NSString).appendingPathComponent("artisan")
                if !FileManager.default.fileExists(atPath: artisanPath) {
                    throw ManagedServiceError.standaloneReverbNotProvisioned
                }
            }

            env["REVERB_APP_ID"] = instance.settings["appId"] ?? "herdy-app"
            env["REVERB_APP_KEY"] = instance.settings["appKey"] ?? "herdy-key"
            env["REVERB_APP_SECRET"] = instance.settings["appSecret"] ?? "herdy-secret"
            env["REVERB_HOST"] = "127.0.0.1"
            env["REVERB_PORT"] = String(instance.port)
            env["REVERB_SCHEME"] = "http"

            return ServiceLaunchSpec(
                executable: phpVer.executablePath,
                arguments: ["artisan", "reverb:start", "--host=127.0.0.1", "--port=\(instance.port)"],
                workingDirectory: workDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: nil,
                configFileContents: nil
            )

        case .centrifugo:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.centrifugo) }
            let confPath = (configDir as NSString).appendingPathComponent("config.json")
            let apiKey = instance.settings["apiKey"] ?? "herdy-centrifugo-api"
            let secret = instance.settings["tokenSecret"] ?? "herdy-centrifugo-secret"
            let adminPass = instance.settings["adminPassword"] ?? "herdy"
            let confJSON = """
            {
              "client": {
                "token": {
                  "hmac_secret_key": "\(secret)"
                },
                "allowed_origins": ["*"]
              },
              "http_api": {
                "key": "\(apiKey)"
              },
              "admin": {
                "enabled": true,
                "password": "\(adminPass)",
                "secret": "\(secret)-admin"
              }
            }
            """
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: ["--config=\(confPath)", "--address=127.0.0.1", "--port=\(instance.port)"],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: confPath,
                configFileContents: confJSON
            )

        case .meilisearch:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.meilisearch) }
            let masterKey = instance.settings["masterKey"] ?? "herdy-meili-key"
            let dbPath = (dataDir as NSString).appendingPathComponent("data.ms")
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "--http-addr", "127.0.0.1:\(instance.port)",
                    "--db-path", dbPath,
                    "--master-key", masterKey,
                    "--env", "development"
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: nil,
                configFileContents: nil
            )

        case .typesense:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.typesense) }
            let apiKey = instance.settings["apiKey"] ?? "herdy-typesense-key"
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "--data-dir=\(dataDir)",
                    "--api-key=\(apiKey)",
                    "--listen-address=127.0.0.1",
                    "--listen-port=\(instance.port)",
                    "--enable-cors=true"
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: nil,
                configFileContents: nil
            )

        case .minio:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.minio) }
            let consolePort = instance.consolePort ?? ManagedServiceType.minio.defaultConsolePort ?? (instance.port + 1)
            env["MINIO_ROOT_USER"] = instance.settings["accessKey"] ?? "minioadmin"
            env["MINIO_ROOT_PASSWORD"] = instance.settings["secretKey"] ?? "minioadmin"
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "server",
                    dataDir,
                    "--address", "127.0.0.1:\(instance.port)",
                    "--console-address", "127.0.0.1:\(consolePort)"
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: nil,
                configFileContents: nil
            )

        case .rustfs:
            guard let ver = chosenVersion else { throw ManagedServiceError.binaryNotFound(.rustfs) }
            let consolePort = instance.consolePort ?? ManagedServiceType.rustfs.defaultConsolePort ?? (instance.port + 1)
            env["RUSTFS_ACCESS_KEY"] = instance.settings["accessKey"] ?? "rustfsadmin"
            env["RUSTFS_SECRET_KEY"] = instance.settings["secretKey"] ?? "rustfsadmin"
            return ServiceLaunchSpec(
                executable: ver.executablePath,
                arguments: [
                    "server",
                    "--address", "127.0.0.1:\(instance.port)",
                    "--console-enable", "true",
                    "--console-address", "127.0.0.1:\(consolePort)",
                    dataDir
                ],
                workingDirectory: dataDir,
                environment: env,
                dataDirectory: dataDir,
                initExecutable: nil,
                initArguments: nil,
                initMarkerPath: nil,
                configFilePath: nil,
                configFileContents: nil
            )

        case .remoteS3:
            throw ManagedServiceError.remoteServiceNotStartable(instance.name)
        }
    }

    public func start(
        instance: ManagedServiceInstance,
        sites: [DetectedSite],
        phpInstallations: [PHPInstallation]
    ) throws {
        if instance.isRemote {
            throw ManagedServiceError.remoteServiceNotStartable(instance.name)
        }
        if state(for: instance.id).isRunning {
            return
        }

        try paths.ensureDirectories()
        let configDir = paths.serviceConfigDir(for: instance.id)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        updateState(instance.id, .starting)

        if let conflict = Diagnostics.checkPortConflict(port: instance.port) {
            let err = ManagedServiceError.portInUse(port: conflict.port, processName: conflict.processName, pid: conflict.pid)
            updateState(instance.id, .failed(err.localizedDescription))
            throw err
        }

        let spec: ServiceLaunchSpec
        do {
            spec = try buildLaunchSpec(for: instance, sites: sites, phpInstallations: phpInstallations)
        } catch {
            updateState(instance.id, .failed(error.localizedDescription))
            throw error
        }

        let fm = FileManager.default
        if instance.usesCustomDataDirectory {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: spec.dataDirectory, isDirectory: &isDir), isDir.boolValue else {
                let err = ManagedServiceError.invalidDataDirectory("Custom data directory does not exist: \(spec.dataDirectory)")
                updateState(instance.id, .failed(err.localizedDescription))
                throw err
            }
        } else {
            try fm.createDirectory(atPath: spec.dataDirectory, withIntermediateDirectories: true)
        }

        if let confPath = spec.configFilePath,
           let confBody = spec.configFileContents,
           !fm.fileExists(atPath: confPath) {
            try confBody.write(toFile: confPath, atomically: true, encoding: .utf8)
        }

        let isInitialized = ServiceCatalog.isDataDirectoryInitialized(type: instance.type, path: spec.dataDirectory)
            || (spec.initMarkerPath.map { fm.fileExists(atPath: $0) } ?? false)

        if isInitialized {
            if instance.usesCustomDataDirectory {
                onLog?(LogEntry(source: instance.id, stream: .system, message: "Using existing \(instance.type.displayName) data directory at \(spec.dataDirectory)"))
            }
        } else if let initExec = spec.initExecutable, let initArgs = spec.initArguments {
            let contents = (try? fm.contentsOfDirectory(atPath: spec.dataDirectory))?.filter { $0 != ".DS_Store" } ?? []
            if !contents.isEmpty {
                let err = ManagedServiceError.invalidDataDirectory(
                    "Directory '\(spec.dataDirectory)' is not empty and does not appear to be an initialized \(instance.type.displayName) data directory."
                )
                updateState(instance.id, .failed(err.localizedDescription))
                throw err
            }
            onLog?(LogEntry(source: instance.id, stream: .system, message: "Initializing \(instance.type.displayName) data directory..."))
            do {
                try runOneShot(executable: initExec, arguments: initArgs, environment: spec.environment, source: instance.id)
            } catch {
                updateState(instance.id, .failed(error.localizedDescription))
                throw error
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.executable)
        proc.arguments = spec.arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: spec.workingDirectory, isDirectory: true)
        proc.environment = spec.environment

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        attachPipe(outPipe, source: instance.id, stream: .stdout)
        attachPipe(errPipe, source: instance.id, stream: .stderr)

        proc.terminationHandler = { [weak self] process in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }

            self.lock.lock()
            try? FileManager.default.removeItem(at: ManagedServiceRecord.url(self.paths, process.processIdentifier))
            if self.running[instance.id]?.process === process {
                self.running.removeValue(forKey: instance.id)
            }
            self.lock.unlock()

            let code = process.terminationStatus
            if code == 0 || process.terminationReason == .uncaughtSignal {
                self.updateState(instance.id, .stopped)
            } else {
                self.updateState(instance.id, .failed("Exited with status \(code)"))
            }
            self.onLog?(LogEntry(source: instance.id, stream: .system, message: "\(instance.name) exited (status \(code))"))
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            updateState(instance.id, .failed(error.localizedDescription))
            throw error
        }

        do {
            try ManagedServiceRecord.save(paths, pid: proc.processIdentifier, instance: instance, directory: spec.dataDirectory)
        } catch {
            onLog?(LogEntry(source: instance.id, stream: .system, message: "Could not save service ownership: \(error.localizedDescription)"))
        }
        lock.lock()
        running[instance.id] = RunningService(
            type: instance.type,
            standaloneReverb: instance.type == .reverb
                && (instance.reverbMode ?? (instance.linkedSiteID == nil ? "standalone" : "project")) == "standalone",
            process: proc, outPipe: outPipe, errPipe: errPipe
        )
        lock.unlock()

        updateState(instance.id, .running(pid: proc.processIdentifier))
        onLog?(LogEntry(source: instance.id, stream: .system, message: "Started \(instance.name) on 127.0.0.1:\(instance.port) (PID \(proc.processIdentifier))"))
    }

    public func stop(instanceID: String) {
        lock.lock()
        let entry = running.removeValue(forKey: instanceID)
        lock.unlock()

        guard let entry else {
            updateState(instanceID, .stopped)
            return
        }

        let proc = entry.process
        if proc.isRunning {
            let pid = proc.processIdentifier
            if entry.type == .postgresql || entry.type == .mysql || entry.type == .redis {
                Darwin.kill(pid, SIGINT)
            } else {
                proc.terminate()
            }

            let deadline = Date().addingTimeInterval(4.0)
            while proc.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if proc.isRunning {
                proc.terminate()
                let termDeadline = Date().addingTimeInterval(1.5)
                while proc.isRunning && Date() < termDeadline {
                    usleep(50_000)
                }
            }
            if proc.isRunning {
                Darwin.kill(pid, SIGKILL)
                proc.waitUntilExit()
            }
        }

        entry.outPipe.fileHandleForReading.readabilityHandler = nil
        entry.errPipe.fileHandleForReading.readabilityHandler = nil
        updateState(instanceID, .stopped)
        onLog?(LogEntry(source: instanceID, stream: .system, message: "Stopped \(instanceID)"))
    }

    public func restart(
        instance: ManagedServiceInstance,
        sites: [DetectedSite],
        phpInstallations: [PHPInstallation]
    ) throws {
        stop(instanceID: instance.id)
        try start(instance: instance, sites: sites, phpInstallations: phpInstallations)
    }

    public func stopAll() {
        lock.lock()
        let ids = Array(running.keys)
        lock.unlock()
        for id in ids {
            stop(instanceID: id)
        }
    }

    public func deleteData(for instanceID: String) throws {
        stop(instanceID: instanceID)
        let dir = paths.servicesDir.appendingPathComponent(instanceID, isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    public func installBinary(
        for type: ManagedServiceType,
        phpInstallations: [PHPInstallation] = [],
        onOutput: ((String) -> Void)? = nil
    ) throws {
        try paths.ensureDirectories()
        let existing = ServiceCatalog.discoverVersions(for: type, paths: paths, phpInstallations: phpInstallations)
        if type != .reverb, !existing.isEmpty {
            onOutput?("[SKIP] \(type.displayName) is already installed at \(existing[0].executablePath)")
            return
        }

        switch ServiceCatalog.installStrategy(for: type) {
        case .homebrew(let formula, let tap):
            guard let brew = DependencyInstaller.findHomebrewBinary() else {
                throw DependencyInstallerError.homebrewMissing
            }
            if let tap {
                onOutput?("Ensuring Homebrew tap \(tap)...")
                _ = try? runStreaming(executable: brew, arguments: ["tap", tap], onOutput: onOutput)
            }
            onOutput?("Installing \(type.displayName) via Homebrew (`brew install \(formula)`)...")
            let code = try runStreaming(
                executable: brew,
                arguments: ["install", formula],
                extraEnv: ["HOMEBREW_NO_AUTO_UPDATE": "1"],
                onOutput: onOutput
            )
            if code != 0 {
                throw ManagedServiceError.installFailed("brew install \(formula) exited with status \(code)")
            }
            onOutput?("\(type.displayName) installed successfully.")

        case .githubRelease(let repo, let binaryName):
            try installGitHubReleaseBinary(repo: repo, binaryName: binaryName, onOutput: onOutput)

        case .composerReverb:
            try provisionStandaloneReverb(phpInstallations: phpInstallations, onOutput: onOutput)

        case .remote:
            onOutput?("[SKIP] \(type.displayName) is an online/remote service and does not require local binary installation.")
            return
        }
    }

    public func isStandaloneReverbProvisioned() -> Bool {
        FileManager.default.fileExists(atPath: paths.reverbRuntimeDir.appendingPathComponent("artisan").path)
    }

    public func uninstall(
        plan: ServiceUninstallPlan,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        guard ServiceCatalog.uninstallPlan(for: plan.type, binary: plan.binary, paths: paths) == plan else {
            throw ManagedServiceError.uninstallFailed("The installation changed or its location is not supported. Refresh and try again.")
        }

        lock.lock()
        let ids = running.compactMap { id, entry in
            entry.type == plan.type && (plan.type != .reverb || entry.standaloneReverb) ? id : nil
        }
        lock.unlock()
        for id in ids {
            onOutput?("Stopping \(id)...")
            stop(instanceID: id)
        }

        onOutput?(plan.commandPreview)
        switch plan.method {
        case .homebrew(let formula, let brew):
            guard FileManager.default.isExecutableFile(atPath: brew) else {
                throw DependencyInstallerError.homebrewMissing
            }
            let code = try runStreaming(
                executable: brew,
                arguments: ["uninstall", formula],
                extraEnv: ["HOMEBREW_NO_AUTO_UPDATE": "1"],
                onOutput: onOutput
            )
            guard code == 0 else {
                throw ManagedServiceError.uninstallFailed("brew uninstall \(formula) exited with status \(code)")
            }
        case .removeBinary(let path):
            try FileManager.default.removeItem(atPath: path)
        case .removeStandaloneReverb:
            try FileManager.default.removeItem(at: paths.reverbRuntimeDir)
        }
        onOutput?("\(plan.label) uninstalled. Service data and instance configuration have been kept.")
    }

    private func provisionStandaloneReverb(
        phpInstallations: [PHPInstallation],
        onOutput: ((String) -> Void)?
    ) throws {
        if isStandaloneReverbProvisioned() {
            onOutput?("[SKIP] Standalone Reverb runtime is already provisioned at \(paths.reverbRuntimeDir.path)")
            return
        }
        guard let php = phpInstallations.first else {
            throw ManagedServiceError.installFailed("PHP is required to run Laravel Reverb.")
        }
        let composerCandidates = [
            "/opt/homebrew/bin/composer",
            "/usr/local/bin/composer",
            "/Applications/Herd.app/Contents/Resources/composer"
        ]
        guard let composer = composerCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw ManagedServiceError.installFailed("Composer not found. Install it via `brew install composer`.")
        }

        let dir = paths.reverbRuntimeDir
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        onOutput?("Provisioning standalone Laravel Reverb runtime at \(dir.path)...")
        let createCode = try runStreaming(
            executable: php.phpBinary,
            arguments: [composer, "create-project", "laravel/laravel", dir.path, "--no-interaction", "--prefer-dist"],
            onOutput: onOutput
        )
        if createCode != 0 {
            throw ManagedServiceError.installFailed("composer create-project failed with status \(createCode)")
        }

        let reqCode = try runStreaming(
            executable: php.phpBinary,
            arguments: [composer, "require", "laravel/reverb", "--working-dir=\(dir.path)", "--no-interaction"],
            onOutput: onOutput
        )
        if reqCode != 0 {
            throw ManagedServiceError.installFailed("composer require laravel/reverb failed with status \(reqCode)")
        }

        _ = try runStreaming(
            executable: php.phpBinary,
            arguments: [(dir.appendingPathComponent("artisan").path), "reverb:install", "--no-interaction"],
            onOutput: onOutput
        )
        onOutput?("Standalone Reverb runtime ready.")
    }

    private func installGitHubReleaseBinary(
        repo: String,
        binaryName: String,
        onOutput: ((String) -> Void)?
    ) throws {
        #if arch(arm64)
        let archToken = "aarch64"
        #else
        let archToken = "x86_64"
        #endif

        onOutput?("Fetching latest \(repo) release metadata for macOS (\(archToken))...")
        let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        let sem = DispatchSemaphore(value: 0)
        var assetURL: URL?
        var fetchErr: Error?

        var req = URLRequest(url: apiURL)
        req.setValue("Herdy/0.1.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, err in
            defer { sem.signal() }
            if let err {
                fetchErr = err
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let assets = json["assets"] as? [[String: Any]] else {
                return
            }
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let dl = asset["browser_download_url"] as? String else { continue }
                let lower = name.lowercased()
                if lower.contains("macos") && (lower.contains(archToken) || lower.contains("arm64")) && lower.hasSuffix(".zip") {
                    assetURL = URL(string: dl)
                    break
                }
            }
        }.resume()
        _ = sem.wait(timeout: .now() + 20)

        if let fetchErr {
            throw ManagedServiceError.installFailed(fetchErr.localizedDescription)
        }
        guard let downloadURL = assetURL else {
            throw ManagedServiceError.installFailed("Could not find macOS \(archToken) .zip asset in \(repo) latest release.")
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("herdy-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let zipPath = tmpDir.appendingPathComponent("\(binaryName).zip")
        onOutput?("Downloading \(downloadURL.lastPathComponent)...")
        let dlCode = try runStreaming(
            executable: "/usr/bin/curl",
            arguments: ["-fsSL", "-o", zipPath.path, downloadURL.absoluteString],
            onOutput: onOutput
        )
        if dlCode != 0 {
            throw ManagedServiceError.installFailed("Download failed (curl exited \(dlCode))")
        }

        let extractDir = tmpDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let unzipCode = try runStreaming(
            executable: "/usr/bin/unzip",
            arguments: ["-oq", zipPath.path, "-d", extractDir.path],
            onOutput: onOutput
        )
        if unzipCode != 0 {
            throw ManagedServiceError.installFailed("Failed to extract archive (unzip exited \(unzipCode))")
        }

        guard let foundBinary = findBinary(named: binaryName, in: extractDir) else {
            throw ManagedServiceError.installFailed("Extracted archive did not contain '\(binaryName)' executable.")
        }

        let dest = paths.binDir.appendingPathComponent(binaryName)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: foundBinary, to: dest)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        onOutput?("Installed \(binaryName) at \(dest.path)")
    }

    private func findBinary(named name: String, in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.lastPathComponent == name {
                return url
            }
        }
        return nil
    }

    private func runOneShot(executable: String, arguments: [String], environment: [String: String], source: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                onLog?(LogEntry(source: source, stream: .system, message: String(line)))
            }
        }
        if proc.terminationStatus != 0 {
            throw ManagedServiceError.installFailed("Initialization failed (status \(proc.terminationStatus))")
        }
    }

    private func runStreaming(
        executable: String,
        arguments: [String],
        extraEnv: [String: String] = [:],
        onOutput: ((String) -> Void)?
    ) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(basePath)"
        for (k, v) in extraEnv { env[k] = v }
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                handle.readabilityHandler = nil
                return
            }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                onOutput?(String(line))
            }
        }
        try proc.run()
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        return proc.terminationStatus
    }

    private func updateState(_ id: String, _ newState: ProcessState) {
        lock.lock()
        states[id] = newState
        lock.unlock()
        onStateChange?(id, newState)
    }

    private func attachPipe(_ pipe: Pipe, source: String, stream: LogStream) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                handle.readabilityHandler = nil
                return
            }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                self?.onLog?(LogEntry(source: source, stream: stream, message: String(line)))
            }
        }
    }
}
