import Foundation

public final class DockerProcessStreamHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var pipe: Pipe?
    private var stopped = false

    init(process: Process, pipe: Pipe) {
        self.process = process
        self.pipe = pipe
    }

    public func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let proc = process
        let p = pipe
        process = nil
        pipe = nil
        lock.unlock()

        p?.fileHandleForReading.readabilityHandler = nil
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

public struct DockerExecProcessSpec: Sendable {
    public let executable: String
    public let arguments: [String]
    public let environment: [String]

    public init(executable: String, arguments: [String], environment: [String]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}

public final class DockerManager: @unchecked Sendable {
    public let colimaManager: ColimaManager
    public var onLog: ((LogEntry) -> Void)?

    public init(colimaManager: ColimaManager) {
        self.colimaManager = colimaManager
    }

    // MARK: - Environment & Compose Resolution

    public func dockerEnvironment(for profile: String) -> [String: String] {
        var env = ColimaManager.augmentedPathEnvironment()
        env["DOCKER_HOST"] = "unix://\(colimaManager.socketPath(for: profile))"
        return env
    }

    public func dockerEnvironmentArray(for profile: String, termName: String = "xterm-256color") -> [String] {
        var env = dockerEnvironment(for: profile)
        env["TERM"] = termName
        env["COLORTERM"] = "truecolor"
        return env.map { "\($0.key)=\($0.value)" }.sorted()
    }

    private func requireDockerBinary() throws -> String {
        guard let dockerPath = colimaManager.findDockerBinary() else {
            throw DockerError.binaryMissing("docker")
        }
        return dockerPath
    }

    private func resolveComposeInvocation(profile: String) throws -> (executable: String, baseArgs: [String]) {
        if let dockerPath = colimaManager.findDockerBinary() {
            let status = colimaManager.checkToolStatus(activeProfile: profile)
            if status.dockerComposeIsPlugin {
                return (dockerPath, ["compose"])
            }
            if let standalone = colimaManager.findDockerComposeStandaloneBinary() {
                return (standalone, [])
            }
            // Attempt plugin invocation anyway in case user configured DOCKER_CONFIG differently
            if let (code, _, _) = try? runCapture(
                executable: dockerPath,
                arguments: ["compose", "version"],
                profile: profile
            ), code == 0 {
                return (dockerPath, ["compose"])
            }
        } else if let standalone = colimaManager.findDockerComposeStandaloneBinary() {
            return (standalone, [])
        }
        throw DockerError.composeUnavailable
    }

    // MARK: - Queries

    public func listContainers(profile: String, all: Bool = true) throws -> [DockerContainer] {
        let dockerPath = try requireDockerBinary()
        var args = ["ps", "--format", "{{json .}}"]
        if all {
            args.insert("-a", at: 1)
        }
        let (code, out, err) = try runCapture(executable: dockerPath, arguments: args, profile: profile)
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker ps", exitCode: code, detail: err)
        }
        return DockerOutputParser.parseContainersNDJSON(out)
    }

    public func containerStats(profile: String) throws -> [String: DockerContainerStats] {
        let dockerPath = try requireDockerBinary()
        let (code, out, err) = try runCapture(
            executable: dockerPath,
            arguments: ["stats", "--no-stream", "--format", "{{json .}}"],
            profile: profile
        )
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker stats", exitCode: code, detail: err)
        }
        let list = DockerOutputParser.parseStatsNDJSON(out)
        var map: [String: DockerContainerStats] = [:]
        for item in list {
            map[item.containerID] = item
        }
        return map
    }

    public func inspectContainer(id: String, profile: String) throws -> DockerContainerInspect {
        let dockerPath = try requireDockerBinary()
        let (code, outData, errText) = try runCaptureData(
            executable: dockerPath,
            arguments: ["inspect", id],
            profile: profile
        )
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker inspect \(id)", exitCode: code, detail: errText)
        }
        return try DockerOutputParser.parseInspectJSON(outData)
    }

    public func listComposeStacks(
        profile: String,
        sites: [DetectedSite],
        customDirs: [String],
        containers: [DockerContainer]? = nil,
        isVMRunning: Bool = true
    ) -> [DockerComposeStack] {
        var daemonStacks: [DockerComposeStack] = []
        if isVMRunning, let (executable, baseArgs) = try? resolveComposeInvocation(profile: profile) {
            let args = baseArgs + ["ls", "--all", "--format", "json"]
            if let (code, outData, _) = try? runCaptureData(executable: executable, arguments: args, profile: profile),
               code == 0 {
                daemonStacks = DockerOutputParser.parseComposeListJSON(outData)
            }
        }

        let resolvedContainers: [DockerContainer]
        if let containers {
            resolvedContainers = containers
        } else if isVMRunning {
            resolvedContainers = (try? listContainers(profile: profile, all: true)) ?? []
        } else {
            resolvedContainers = []
        }

        let stacks = DockerOutputParser.mergeComposeStacks(
            daemonStacks: daemonStacks,
            containers: resolvedContainers,
            sites: sites,
            customDirs: customDirs
        )
        guard isVMRunning else { return stacks }
        return stacks.map { stack in
            var resolved = stack
            let site = sites.first { $0.path == stack.workingDir }
            resolved.activeServices = composeServices(stack: stack, site: site, profile: profile)
            return resolved
        }
    }

    public func composeServices(stack: DockerComposeStack, site: DetectedSite?, profile: String) -> Set<String>? {
        guard !stack.workingDir.isEmpty, !stack.configFiles.isEmpty else { return nil }
        var args = ["--project-directory", stack.workingDir]
        for file in stack.configFiles { args += ["-f", file] }
        args += Self.composeProfileArguments(command: site?.command, environment: site?.env ?? [:])
        args += ["config", "--services"]

        // Compose resolves profiles, .env, includes and overrides. Never run the site's shell command.
        func query(_ path: String, _ prefix: [String]) -> Set<String>? {
            let directory = URL(fileURLWithPath: stack.workingDir, isDirectory: true)
            guard let (code, data, _) = try? runCaptureData(executable: path, arguments: prefix + args,
                                                            profile: profile, workingDir: directory),
                  code == 0, let output = String(data: data, encoding: .utf8) else { return nil }
            return Set(output.split(whereSeparator: \.isNewline).map(String.init))
        }
        if let docker = colimaManager.findDockerBinary(), let result = query(docker, ["compose"]) {
            return result
        }
        return colimaManager.findDockerComposeStandaloneBinary().flatMap { query($0, []) }
    }

    static func composeProfileArguments(command: String?, environment: [String: String]) -> [String] {
        let command = command ?? ""
        let flags = command.matches(of: #/--profile(?:=|\s+)["']?([a-zA-Z0-9_.-]+|\*)["']?(?=\s|$)/#)
        if !flags.isEmpty { return flags.flatMap { ["--profile", String($0.1)] } }
        let inline = command.firstMatch(of: #/COMPOSE_PROFILES=["']?([a-zA-Z0-9_.,*-]+)["']?(?=\s|$)/#)
        let profiles = inline.map { String($0.1) } ?? environment["COMPOSE_PROFILES"] ?? ""
        return profiles.split(separator: ",").flatMap { ["--profile", String($0)] }
    }

    public func listImages(profile: String) throws -> [DockerImage] {
        let dockerPath = try requireDockerBinary()
        let (code, out, err) = try runCapture(
            executable: dockerPath,
            arguments: ["images", "--format", "{{json .}}"],
            profile: profile
        )
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker images", exitCode: code, detail: err)
        }
        return DockerOutputParser.parseImagesNDJSON(out)
    }

    public func listVolumes(profile: String) throws -> [DockerVolume] {
        let dockerPath = try requireDockerBinary()
        let (code, out, err) = try runCapture(
            executable: dockerPath,
            arguments: ["volume", "ls", "--format", "{{json .}}"],
            profile: profile
        )
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker volume ls", exitCode: code, detail: err)
        }
        return DockerOutputParser.parseVolumesNDJSON(out)
    }

    public func listNetworks(profile: String) throws -> [DockerNetwork] {
        let dockerPath = try requireDockerBinary()
        let (code, out, err) = try runCapture(
            executable: dockerPath,
            arguments: ["network", "ls", "--format", "{{json .}}"],
            profile: profile
        )
        guard code == 0 else {
            throw DockerError.commandFailed(command: "docker network ls", exitCode: code, detail: err)
        }
        return DockerOutputParser.parseNetworksNDJSON(out)
    }

    // MARK: - Container Actions

    public func startContainer(id: String, profile: String) throws {
        try runDockerSimple(["start", id], profile: profile)
    }

    public func stopContainer(id: String, profile: String) throws {
        try runDockerSimple(["stop", id], profile: profile)
    }

    public func restartContainer(id: String, profile: String) throws {
        try runDockerSimple(["restart", id], profile: profile)
    }

    public func pauseContainer(id: String, profile: String) throws {
        try runDockerSimple(["pause", id], profile: profile)
    }

    public func unpauseContainer(id: String, profile: String) throws {
        try runDockerSimple(["unpause", id], profile: profile)
    }

    public func removeContainer(id: String, force: Bool = false, profile: String) throws {
        var args = ["rm"]
        if force { args.append("-f") }
        args.append(id)
        try runDockerSimple(args, profile: profile)
    }

    @discardableResult
    public func runContainer(
        request: DockerRunContainerRequest,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws -> String {
        let dockerPath = try requireDockerBinary()
        let args = try DockerOutputParser.buildRunArguments(for: request)
        emitLog("Running container from image '\(request.image)'...")
        var outputLines: [String] = []
        try runStreaming(
            executable: dockerPath,
            arguments: args,
            profile: profile,
            workingDir: nil
        ) { line in
            outputLines.append(line)
            onOutput?(line)
        }
        return outputLines.last ?? ""
    }

    public func shellCommand(containerID: String, profile: String) throws -> String {
        let dockerPath = try requireDockerBinary()
        return DockerOutputParser.buildShellTerminalCommand(
            dockerBinary: dockerPath,
            socketPath: colimaManager.socketPath(for: profile),
            containerID: containerID
        )
    }

    public func execProcessSpec(containerID: String, profile: String) throws -> DockerExecProcessSpec {
        let dockerPath = try requireDockerBinary()
        return DockerExecProcessSpec(
            executable: dockerPath,
            arguments: [
                "exec", "-it", containerID,
                "sh", "-c", "command -v bash >/dev/null 2>&1 && exec bash || exec sh"
            ],
            environment: dockerEnvironmentArray(for: profile)
        )
    }

    // MARK: - Compose Actions

    public func composeUp(
        stack: DockerComposeStack,
        build: Bool = false,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        var args = ["up", "-d"]
        if build { args.append("--build") }
        try runCompose(stack: stack, subcommandArgs: args, profile: profile, onOutput: onOutput)
    }

    public func composeStop(
        stack: DockerComposeStack,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        try runCompose(stack: stack, subcommandArgs: ["stop"], profile: profile, onOutput: onOutput)
    }

    public func composeDown(
        stack: DockerComposeStack,
        removeVolumes: Bool = false,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        var args = ["down"]
        if removeVolumes { args.append("-v") }
        try runCompose(stack: stack, subcommandArgs: args, profile: profile, onOutput: onOutput)
    }

    public func composeRestart(
        stack: DockerComposeStack,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        try runCompose(stack: stack, subcommandArgs: ["restart"], profile: profile, onOutput: onOutput)
    }

    public func composePull(
        stack: DockerComposeStack,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        try runCompose(stack: stack, subcommandArgs: ["pull"], profile: profile, onOutput: onOutput)
    }

    private func runCompose(
        stack: DockerComposeStack,
        subcommandArgs: [String],
        profile: String,
        onOutput: ((String) -> Void)?
    ) throws {
        let (executable, baseArgs) = try resolveComposeInvocation(profile: profile)
        var args = baseArgs
        for file in stack.configFiles where !file.isEmpty {
            args.append(contentsOf: ["-f", file])
        }
        if stack.configFiles.isEmpty && !stack.name.isEmpty {
            args.append(contentsOf: ["-p", stack.name])
        }
        args.append(contentsOf: subcommandArgs)

        let workingDir = stack.workingDir.isEmpty ? nil : URL(fileURLWithPath: stack.workingDir, isDirectory: true)
        emitLog("Compose \(subcommandArgs.joined(separator: " ")) for '\(stack.name)'")
        try runStreaming(
            executable: executable,
            arguments: args,
            profile: profile,
            workingDir: workingDir,
            onOutput: onOutput
        )
    }

    // MARK: - Image / Volume / Network Actions

    public func pullImage(
        reference: String,
        profile: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        let cleanRef = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRef.isEmpty else {
            throw DockerError.invalidInput("Image reference cannot be empty.")
        }
        let dockerPath = try requireDockerBinary()
        emitLog("Pulling image '\(cleanRef)'...")
        try runStreaming(
            executable: dockerPath,
            arguments: ["pull", cleanRef],
            profile: profile,
            workingDir: nil,
            onOutput: onOutput
        )
    }

    public func removeImage(id: String, force: Bool = false, profile: String) throws {
        var args = ["rmi"]
        if force { args.append("-f") }
        args.append(id)
        try runDockerSimple(args, profile: profile)
    }

    public func pruneImages(all: Bool = false, profile: String) throws -> String {
        var args = ["image", "prune", "-f"]
        if all { args.append("-a") }
        return try runDockerSimpleReturningOutput(args, profile: profile)
    }

    public func removeVolume(name: String, profile: String) throws {
        try runDockerSimple(["volume", "rm", name], profile: profile)
    }

    public func pruneVolumes(profile: String) throws -> String {
        try runDockerSimpleReturningOutput(["volume", "prune", "-f"], profile: profile)
    }

    public func removeNetwork(id: String, profile: String) throws {
        try runDockerSimple(["network", "rm", id], profile: profile)
    }

    public func pruneNetworks(profile: String) throws -> String {
        try runDockerSimpleReturningOutput(["network", "prune", "-f"], profile: profile)
    }

    // MARK: - Streaming Logs & Events

    public func streamContainerLogs(
        containerID: String,
        tail: Int = 200,
        profile: String,
        onLine: @escaping @Sendable (String) -> Void,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> DockerProcessStreamHandle {
        let dockerPath = try requireDockerBinary()
        return try spawnStream(
            executable: dockerPath,
            arguments: ["logs", "-f", "--tail", String(tail), "--timestamps", containerID],
            profile: profile,
            workingDir: nil,
            onLine: onLine,
            onExit: onExit
        )
    }

    public func streamComposeLogs(
        stack: DockerComposeStack,
        tail: Int = 200,
        profile: String,
        onLine: @escaping @Sendable (String) -> Void,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> DockerProcessStreamHandle {
        let (executable, baseArgs) = try resolveComposeInvocation(profile: profile)
        var args = baseArgs
        for file in stack.configFiles where !file.isEmpty {
            args.append(contentsOf: ["-f", file])
        }
        if stack.configFiles.isEmpty && !stack.name.isEmpty {
            args.append(contentsOf: ["-p", stack.name])
        }
        args.append(contentsOf: ["logs", "-f", "--tail", String(tail), "--timestamps"])
        let workingDir = stack.workingDir.isEmpty ? nil : URL(fileURLWithPath: stack.workingDir, isDirectory: true)
        return try spawnStream(
            executable: executable,
            arguments: args,
            profile: profile,
            workingDir: workingDir,
            onLine: onLine,
            onExit: onExit
        )
    }

    public func watchEvents(
        profile: String,
        onEvent: @escaping @Sendable (String) -> Void,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> DockerProcessStreamHandle {
        let dockerPath = try requireDockerBinary()
        return try spawnStream(
            executable: dockerPath,
            arguments: ["events", "--format", "{{json .}}"],
            profile: profile,
            workingDir: nil,
            onLine: onEvent,
            onExit: onExit
        )
    }

    // MARK: - Subprocess Helpers

    @discardableResult
    private func runDockerSimple(_ arguments: [String], profile: String) throws -> String {
        try runDockerSimpleReturningOutput(arguments, profile: profile)
    }

    private func runDockerSimpleReturningOutput(_ arguments: [String], profile: String) throws -> String {
        let dockerPath = try requireDockerBinary()
        let (code, out, err) = try runCapture(executable: dockerPath, arguments: arguments, profile: profile)
        guard code == 0 else {
            throw DockerError.commandFailed(
                command: "docker \(arguments.joined(separator: " "))",
                exitCode: code,
                detail: err.isEmpty ? out : err
            )
        }
        return out
    }

    private func runCapture(
        executable: String,
        arguments: [String],
        profile: String
    ) throws -> (Int32, String, String) {
        let (code, data, err) = try runCaptureData(executable: executable, arguments: arguments, profile: profile)
        return (code, String(data: data, encoding: .utf8) ?? "", err)
    }

    private func runCaptureData(
        executable: String,
        arguments: [String],
        profile: String,
        workingDir: URL? = nil
    ) throws -> (Int32, Data, String) {
        let proc = Process()
        if let workingDir { proc.currentDirectoryURL = workingDir }
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = dockerEnvironment(for: profile)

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
            outData,
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private func runStreaming(
        executable: String,
        arguments: [String],
        profile: String,
        workingDir: URL?,
        onOutput: ((String) -> Void)?
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = dockerEnvironment(for: profile)
        if let workingDir {
            proc.currentDirectoryURL = workingDir
        }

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
                command: arguments.joined(separator: " "),
                exitCode: proc.terminationStatus,
                detail: detail
            )
        }
    }

    private func spawnStream(
        executable: String,
        arguments: [String],
        profile: String,
        workingDir: URL?,
        onLine: @escaping @Sendable (String) -> Void,
        onExit: (@Sendable (Int32) -> Void)?
    ) throws -> DockerProcessStreamHandle {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = dockerEnvironment(for: profile)
        if let workingDir {
            proc.currentDirectoryURL = workingDir
        }

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        let bufferLock = NSLock()
        var partialLine = ""

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let chunk = String(data: data, encoding: .utf8) else { return }
            bufferLock.lock()
            let combined = partialLine + chunk
            var lines = combined.components(separatedBy: .newlines)
            partialLine = lines.popLast() ?? ""
            bufferLock.unlock()

            for line in lines where !line.isEmpty {
                onLine(line)
            }
        }

        proc.terminationHandler = { finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            bufferLock.lock()
            let remainder = partialLine
            partialLine = ""
            bufferLock.unlock()
            if !remainder.isEmpty {
                onLine(remainder)
            }
            onExit?(finished.terminationStatus)
        }

        try proc.run()
        return DockerProcessStreamHandle(process: proc, pipe: pipe)
    }

    private func emitLog(_ message: String, stream: LogStream = .system) {
        onLog?(LogEntry(source: "docker", stream: stream, message: message))
    }
}
