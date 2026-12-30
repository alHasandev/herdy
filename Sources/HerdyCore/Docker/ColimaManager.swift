import Foundation

public final class ColimaManager: @unchecked Sendable {
    public var onLog: ((LogEntry) -> Void)?

    public init() {}

    // MARK: - Paths & Environment

    public static func augmentedPathEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let existing = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let prefixDirs = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin"
        ]
        var parts = existing.split(separator: ":").map(String.init)
        for dir in prefixDirs.reversed() where !parts.contains(dir) {
            parts.insert(dir, at: 0)
        }
        env["PATH"] = parts.joined(separator: ":")
        return env
    }

    public func colimaHomeDir() -> URL {
        if let custom = ProcessInfo.processInfo.environment["COLIMA_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = NSString(string: custom).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".colima", isDirectory: true)
    }

    public func socketPath(for profile: String) -> String {
        colimaHomeDir()
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("docker.sock", isDirectory: false)
            .path
    }

    public func configYAMLPath(for profile: String) -> URL {
        colimaHomeDir()
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("colima.yaml", isDirectory: false)
    }

    public func contextName(for profile: String) -> String {
        profile == "default" ? "colima" : "colima-\(profile)"
    }

    public func dockerConfigFileURL() -> URL {
        if let custom = ProcessInfo.processInfo.environment["DOCKER_CONFIG"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = NSString(string: custom).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).appendingPathComponent("config.json", isDirectory: false)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".docker", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    // MARK: - Binary Discovery

    public func findColimaBinary() -> String? {
        findExecutable(named: "colima", extraCandidates: [])
    }

    public func findDockerBinary() -> String? {
        findExecutable(named: "docker", extraCandidates: [
            "/Applications/Docker.app/Contents/Resources/bin/docker"
        ])
    }

    public func findDockerComposePluginPath() -> String? {
        let fm = FileManager.default
        let pluginCandidates = [
            "/opt/homebrew/lib/docker/cli-plugins/docker-compose",
            "/usr/local/lib/docker/cli-plugins/docker-compose",
            "\(NSHomeDirectory())/.docker/cli-plugins/docker-compose"
        ]
        return pluginCandidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public func findDockerComposeStandaloneBinary() -> String? {
        findExecutable(named: "docker-compose", extraCandidates: [])
    }

    public func findDockerBuildxPath() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/opt/homebrew/lib/docker/cli-plugins/docker-buildx",
            "/usr/local/lib/docker/cli-plugins/docker-buildx",
            "\(NSHomeDirectory())/.docker/cli-plugins/docker-buildx",
            "/opt/homebrew/bin/docker-buildx",
            "/usr/local/bin/docker-buildx"
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private func findExecutable(named name: String, extraCandidates: [String]) -> String? {
        let fm = FileManager.default
        var candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)"
        ]
        candidates.append(contentsOf: extraCandidates)
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = (String(dir) as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: - Tool Diagnostics & Setup

    public func checkToolStatus(activeProfile: String) -> DockerToolStatus {
        let colimaPath = findColimaBinary()
        let dockerPath = findDockerBinary()
        let composePluginPath = findDockerComposePluginPath()
        let composeStandalone = findDockerComposeStandaloneBinary()
        let buildxPath = findDockerBuildxPath()
        let brewPath = DependencyInstaller.findHomebrewBinary()

        let colimaVersion = colimaPath.flatMap { readFirstLineVersion(executable: $0, args: ["version"]) }
        let dockerVersion = dockerPath.flatMap { readFirstLineVersion(executable: $0, args: ["--version"]) }

        let pluginDir = composePluginPath.map { ($0 as NSString).deletingLastPathComponent }
            ?? buildxPath.flatMap { p -> String? in
                p.contains("/cli-plugins/") ? (p as NSString).deletingLastPathComponent : nil
            }
            ?? homebrewCLIPluginsDirIfExists()

        let dockerConfigData = try? Data(contentsOf: dockerConfigFileURL())
        let cliPluginsConfigured: Bool
        if let pluginDir {
            if pluginDir.hasPrefix("\(NSHomeDirectory())/.docker/cli-plugins") {
                cliPluginsConfigured = true
            } else {
                cliPluginsConfigured = ColimaConfigParser.hasCLIPluginDir(in: dockerConfigData, pluginDir: pluginDir)
            }
        } else {
            cliPluginsConfigured = true
        }

        let composeIsPlugin = composePluginPath != nil && cliPluginsConfigured
        let resolvedComposePath = composePluginPath ?? composeStandalone

        var missingFormulas: [String] = []
        if colimaPath == nil { missingFormulas.append("colima") }
        if dockerPath == nil { missingFormulas.append("docker") }
        if composePluginPath == nil && composeStandalone == nil { missingFormulas.append("docker-compose") }
        if buildxPath == nil { missingFormulas.append("docker-buildx") }

        let activeContext = dockerPath.flatMap { readActiveDockerContext(dockerPath: $0) }
        let expectedContext = contextName(for: activeProfile)
        var conflictingHint: String?
        if let activeContext {
            let lower = activeContext.lowercased()
            if lower.contains("desktop") {
                conflictingHint = "Docker CLI context is currently set to Docker Desktop ('\(activeContext)'). Herdy isolates its actions to Colima's socket directly."
            } else if lower.contains("orbstack") {
                conflictingHint = "Docker CLI context is currently set to OrbStack ('\(activeContext)'). Herdy isolates its actions to Colima's socket directly."
            }
        }

        return DockerToolStatus(
            colimaPath: colimaPath,
            colimaVersion: colimaVersion,
            dockerPath: dockerPath,
            dockerVersion: dockerVersion,
            dockerComposePath: resolvedComposePath,
            dockerComposeIsPlugin: composeIsPlugin,
            dockerBuildxPath: buildxPath,
            homebrewPath: brewPath,
            cliPluginsConfigured: cliPluginsConfigured,
            cliPluginsDir: pluginDir,
            activeDockerContext: activeContext,
            expectedColimaContext: expectedContext,
            missingBrewFormulas: missingFormulas,
            conflictingRuntimeHint: conflictingHint
        )
    }

    private func homebrewCLIPluginsDirIfExists() -> String? {
        let fm = FileManager.default
        for candidate in ["/opt/homebrew/lib/docker/cli-plugins", "/usr/local/lib/docker/cli-plugins"] {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue {
                return candidate
            }
        }
        return nil
    }

    @discardableResult
    public func configureDockerCLIPlugins() throws -> Bool {
        guard let pluginDir = homebrewCLIPluginsDirIfExists()
                ?? findDockerComposePluginPath().map({ ($0 as NSString).deletingLastPathComponent }) else {
            return false
        }

        let configURL = dockerConfigFileURL()
        let parentDir = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let existingData = try? Data(contentsOf: configURL)
        let (updatedData, changed) = try ColimaConfigParser.mergeCLIPluginsExtraDir(
            in: existingData,
            pluginDir: pluginDir
        )
        if changed {
            try updatedData.write(to: configURL, options: .atomic)
            emitLog("Configured Docker CLI plugins directory (\(pluginDir)) in ~/.docker/config.json")
        }
        return changed
    }

    public func installMissingTools(onOutput: ((String) -> Void)? = nil) throws {
        let status = checkToolStatus(activeProfile: "default")
        if !status.missingBrewFormulas.isEmpty {
            guard let brewPath = status.homebrewPath ?? DependencyInstaller.findHomebrewBinary() else {
                throw DependencyInstallerError.homebrewMissing
            }
            let plan = InstallPlan(
                missingFormulas: status.missingBrewFormulas,
                skippedNames: [],
                homebrewPath: brewPath
            )
            try DependencyInstaller.installMissing(plan: plan) { [weak self] line in
                self?.emitLog(line)
                onOutput?(line)
            }
        } else {
            let msg = "[SKIP] colima, docker, docker-compose, and docker-buildx are already installed."
            emitLog(msg)
            onOutput?(msg)
        }

        if try configureDockerCLIPlugins() {
            let msg = "Updated ~/.docker/config.json cliPluginsExtraDirs for `docker compose`."
            emitLog(msg)
            onOutput?(msg)
        }
    }

    // MARK: - Profile Discovery & Config

    public func listProfiles() -> [ColimaProfileStatus] {
        guard let colimaPath = findColimaBinary() else { return [] }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: colimaPath)
        proc.arguments = ["list", "--json"]
        proc.environment = Self.augmentedPathEnvironment()

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return [] }
            return ColimaConfigParser.parseColimaListJSON(data)
        } catch {
            return []
        }
    }

    public func loadProfileConfig(profile: String) -> ColimaProfileConfig {
        let yamlURL = configYAMLPath(for: profile)
        if let content = try? String(contentsOf: yamlURL, encoding: .utf8) {
            return ColimaConfigParser.parseColimaYAML(content, profileName: profile)
        }
        if let existing = listProfiles().first(where: { $0.name == profile }) {
            let arch = ColimaArch(rawValue: existing.arch) ?? .hostDefault
            let mem = existing.memoryGiB >= 1 ? existing.memoryGiB : 4
            let disk = existing.diskGiB >= 10 ? existing.diskGiB : 60
            return ColimaProfileConfig(
                profileName: profile,
                cpu: max(1, existing.cpus),
                memoryGiB: mem,
                diskGiB: disk,
                arch: arch
            )
        }
        return ColimaProfileConfig(profileName: profile)
    }

    // MARK: - VM Lifecycle

    public func start(config: ColimaProfileConfig, onOutput: ((String) -> Void)? = nil) throws {
        guard let cleanName = ColimaConfigParser.validateProfileName(config.profileName) else {
            throw DockerError.invalidProfileName(config.profileName)
        }
        guard let colimaPath = findColimaBinary() else {
            throw DockerError.binaryMissing("colima")
        }

        var normalized = config
        normalized.profileName = cleanName
        let args = ColimaConfigParser.buildStartArguments(for: normalized)

        emitLog("Starting Colima profile '\(cleanName)'...")
        try runStreaming(executable: colimaPath, arguments: args, onOutput: onOutput)
        emitLog("Colima profile '\(cleanName)' started.")
    }

    public func stop(profile: String, onOutput: ((String) -> Void)? = nil) throws {
        guard let colimaPath = findColimaBinary() else {
            throw DockerError.binaryMissing("colima")
        }
        emitLog("Stopping Colima profile '\(profile)'...")
        try runStreaming(executable: colimaPath, arguments: ["stop", "--profile", profile], onOutput: onOutput)
        emitLog("Colima profile '\(profile)' stopped.")
    }

    public func restart(config: ColimaProfileConfig, onOutput: ((String) -> Void)? = nil) throws {
        let isRunning = listProfiles().first(where: { $0.name == config.profileName })?.status.isRunning == true
        if isRunning {
            try stop(profile: config.profileName, onOutput: onOutput)
        }
        try start(config: config, onOutput: onOutput)
    }

    public func delete(profile: String, force: Bool = true, onOutput: ((String) -> Void)? = nil) throws {
        guard let colimaPath = findColimaBinary() else {
            throw DockerError.binaryMissing("colima")
        }
        var args = ["delete", "--profile", profile]
        if force {
            args.append("--force")
        }
        emitLog("Deleting Colima profile '\(profile)'...")
        try runStreaming(executable: colimaPath, arguments: args, onOutput: onOutput)
        emitLog("Deleted Colima profile '\(profile)'.")
    }

    public func activateDockerContext(profile: String) throws {
        guard let dockerPath = findDockerBinary() else {
            throw DockerError.binaryMissing("docker")
        }
        try activateDockerContext(profile: profile) { arguments in
            let (code, _, detail) = try runCapture(executable: dockerPath, arguments: arguments)
            return (code, detail)
        }
    }

    func activateDockerContext(profile: String, run: ([String]) throws -> (Int32, String)) throws {
        guard let name = ColimaConfigParser.validateProfileName(profile) else {
            throw DockerError.invalidProfileName(profile)
        }
        let targetContext = contextName(for: name)
        let use = ["context", "use", targetContext]
        var (code, detail) = try run(use)
        if code != 0 && detail.lowercased().contains("context not found") {
            // Docker can register the endpoint even while the VM is stopped.
            let endpoint = "host=unix://\(socketPath(for: name))"
            let (createCode, createDetail) = try run(["context", "create", targetContext, "--docker", endpoint])
            guard createCode == 0 else {
                throw DockerError.commandFailed(command: "docker context create \(targetContext)", exitCode: createCode, detail: createDetail)
            }
            emitLog("Created missing Docker CLI context '\(targetContext)'.")
            (code, detail) = try run(use)
        }
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker context use \(targetContext)", exitCode: code, detail: detail)
        }
        emitLog("Activated Docker CLI context '\(targetContext)'.")
    }

    // MARK: - Process Helpers

    private func readActiveDockerContext(dockerPath: String) -> String? {
        guard let (code, out, _) = try? runCapture(executable: dockerPath, arguments: ["context", "show"]),
              code == 0 else {
            return nil
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func readFirstLineVersion(executable: String, args: [String]) -> String? {
        guard let (code, out, _) = try? runCapture(executable: executable, arguments: args),
              code == 0 else {
            return nil
        }
        return out.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private func runCapture(executable: String, arguments: [String]) throws -> (Int32, String, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = Self.augmentedPathEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private func runStreaming(
        executable: String,
        arguments: [String],
        onOutput: ((String) -> Void)?
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = Self.augmentedPathEnvironment()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        let tailLock = NSLock()
        var recentLines: [String] = []

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            for line in text.components(separatedBy: .newlines) {
                let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                tailLock.lock()
                recentLines.append(cleaned)
                if recentLines.count > 20 { recentLines.removeFirst(recentLines.count - 20) }
                tailLock.unlock()
                self?.emitLog(cleaned)
                onOutput?(cleaned)
            }
        }

        try proc.run()
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil

        let trailingData = pipe.fileHandleForReading.readDataToEndOfFile()
        if let text = String(data: trailingData, encoding: .utf8), !text.isEmpty {
            for line in text.components(separatedBy: .newlines) {
                let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                tailLock.lock()
                recentLines.append(cleaned)
                if recentLines.count > 20 { recentLines.removeFirst(recentLines.count - 20) }
                tailLock.unlock()
                emitLog(cleaned)
                onOutput?(cleaned)
            }
        }

        if proc.terminationStatus != 0 {
            tailLock.lock()
            let detail = recentLines.suffix(4).joined(separator: " | ")
            tailLock.unlock()
            throw DockerError.commandFailed(
                command: "colima \(arguments.joined(separator: " "))",
                exitCode: proc.terminationStatus,
                detail: detail
            )
        }
    }

    private func emitLog(_ message: String, stream: LogStream = .system) {
        onLog?(LogEntry(source: "colima", stream: stream, message: message))
    }
}
