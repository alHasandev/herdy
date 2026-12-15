import Darwin
import Foundation

private final class SSHProcessRegistry: @unchecked Sendable {
    struct Entry {
        let process: Process
        let controlSocketPath: String
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    func register(process: Process, controlSocketPath: String) -> UUID {
        let id = UUID()
        lock.lock()
        entries[id] = Entry(process: process, controlSocketPath: controlSocketPath)
        lock.unlock()
        return id
    }

    func unregister(_ id: UUID) {
        lock.lock()
        let removed = entries.removeValue(forKey: id)
        lock.unlock()
        if let removed {
            try? FileManager.default.removeItem(atPath: removed.controlSocketPath)
        }
    }

    func terminateAllSync() {
        lock.lock()
        let snapshot = Array(entries.values)
        entries.removeAll()
        lock.unlock()

        for entry in snapshot {
            if entry.process.isRunning {
                entry.process.terminate()
            }
            try? FileManager.default.removeItem(atPath: entry.controlSocketPath)
        }
    }
}

private final class StderrBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func text() -> String {
        lock.lock()
        let copy = data
        lock.unlock()
        return String(data: copy, encoding: .utf8) ?? String(decoding: copy, as: UTF8.self)
    }
}

public actor SSHTunnelManager {
    private struct ActiveTunnel {
        let connectionID: String
        let localPort: Int
        let fingerprint: String
        let process: Process
        let controlSocketPath: String
        let registryID: UUID
    }

    private let paths: HerdyPaths
    private let credentials: SSHCredentialStore
    private let sshBinaryPath: String
    private let processRegistry = SSHProcessRegistry()

    private var activeTunnels: [String: ActiveTunnel] = [:]
    private var inFlightStarts: [String: Task<Int, Error>] = [:]
    private var stateListeners: [UUID: @Sendable ([String: Int]) -> Void] = [:]

    public init(
        paths: HerdyPaths = HerdyPaths(),
        credentials: SSHCredentialStore = SSHCredentialStore(),
        sshBinaryPath: String = "/usr/bin/ssh"
    ) {
        self.paths = paths
        self.credentials = credentials
        self.sshBinaryPath = sshBinaryPath
    }

    // MARK: - Connection Resolution & Lifecycle

    public func resolveConnection(_ config: DatabaseConnectionConfig) async throws -> DatabaseConnectionConfig {
        guard config.usesSSHTunnel else { return config }
        let localPort = try await ensureTunnel(for: config)
        return config.resolvedForTunnel(localPort: localPort)
    }

    @discardableResult
    public func ensureTunnel(for config: DatabaseConnectionConfig) async throws -> Int {
        guard let ssh = config.sshTunnel, ssh.isActive else {
            throw DatabaseClientError.sshTunnelFailed("SSH tunnel is not enabled for \(config.name).")
        }

        let fingerprint = Self.tunnelFingerprint(for: config)
        if let existing = activeTunnels[config.id] {
            if existing.fingerprint == fingerprint && existing.process.isRunning {
                return existing.localPort
            }
            await tearDownTunnel(existing)
            activeTunnels.removeValue(forKey: config.id)
            notifyStateListeners()
        }

        if let pending = inFlightStarts[config.id] {
            return try await pending.value
        }

        let task = Task<Int, Error> {
            try await startPersistentTunnel(for: config, fingerprint: fingerprint)
        }
        inFlightStarts[config.id] = task

        do {
            let port = try await task.value
            inFlightStarts.removeValue(forKey: config.id)
            return port
        } catch {
            inFlightStarts.removeValue(forKey: config.id)
            throw error
        }
    }

    public func withEphemeralTunnel<T: Sendable>(
        for config: DatabaseConnectionConfig,
        sshSecrets: SSHRuntimeSecrets? = nil,
        operation: (DatabaseConnectionConfig) async throws -> T
    ) async throws -> T {
        guard config.usesSSHTunnel else {
            return try await operation(config)
        }

        let tunnel = try await spawnTunnelWithRetries(
            config: config,
            connectionID: config.id,
            fingerprint: Self.tunnelFingerprint(for: config),
            ephemeralSecrets: sshSecrets,
            attachTerminationCleanup: false
        )

        do {
            let resolved = config.resolvedForTunnel(localPort: tunnel.localPort)
            let result = try await operation(resolved)
            await tearDownTunnel(tunnel)
            return result
        } catch {
            await tearDownTunnel(tunnel)
            throw error
        }
    }

    public func closeTunnel(for connectionID: String) async {
        inFlightStarts[connectionID]?.cancel()
        inFlightStarts.removeValue(forKey: connectionID)

        if let existing = activeTunnels.removeValue(forKey: connectionID) {
            await tearDownTunnel(existing)
            notifyStateListeners()
        }
    }

    public func closeAll() async {
        for task in inFlightStarts.values {
            task.cancel()
        }
        inFlightStarts.removeAll()

        let tunnels = Array(activeTunnels.values)
        activeTunnels.removeAll()
        for tunnel in tunnels {
            await tearDownTunnel(tunnel)
        }
        notifyStateListeners()
    }

    public nonisolated func closeAllSync() {
        processRegistry.terminateAllSync()
    }

    public func activeLocalPort(for connectionID: String) -> Int? {
        guard let tunnel = activeTunnels[connectionID], tunnel.process.isRunning else {
            return nil
        }
        return tunnel.localPort
    }

    public func activePortsSnapshot() -> [String: Int] {
        var result: [String: Int] = [:]
        for (id, tunnel) in activeTunnels where tunnel.process.isRunning {
            result[id] = tunnel.localPort
        }
        return result
    }

    @discardableResult
    public func addStateListener(_ listener: @escaping @Sendable ([String: Int]) -> Void) -> UUID {
        let id = UUID()
        stateListeners[id] = listener
        listener(activePortsSnapshot())
        return id
    }

    public func removeStateListener(_ id: UUID) {
        stateListeners.removeValue(forKey: id)
    }

    // MARK: - Internal Tunnel Startup & Teardown

    private func startPersistentTunnel(for config: DatabaseConnectionConfig, fingerprint: String) async throws -> Int {
        let tunnel = try await spawnTunnelWithRetries(
            config: config,
            connectionID: config.id,
            fingerprint: fingerprint,
            ephemeralSecrets: nil,
            attachTerminationCleanup: true
        )
        activeTunnels[config.id] = tunnel
        notifyStateListeners()
        return tunnel.localPort
    }

    private func handleUnexpectedTermination(connectionID: String, registryID: UUID) {
        guard let existing = activeTunnels[connectionID], existing.registryID == registryID else {
            processRegistry.unregister(registryID)
            return
        }
        activeTunnels.removeValue(forKey: connectionID)
        processRegistry.unregister(registryID)
        notifyStateListeners()
    }

    private func tearDownTunnel(_ tunnel: ActiveTunnel) async {
        tunnel.process.terminationHandler = nil
        if tunnel.process.isRunning {
            tunnel.process.terminate()
            // Give ssh a brief moment to exit cleanly before continuing.
            for _ in 0..<10 where tunnel.process.isRunning {
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            if tunnel.process.isRunning {
                kill(tunnel.process.processIdentifier, SIGKILL)
            }
        }
        processRegistry.unregister(tunnel.registryID)
    }

    private func notifyStateListeners() {
        let snapshot = activePortsSnapshot()
        for listener in stateListeners.values {
            listener(snapshot)
        }
    }

    private func spawnTunnelWithRetries(
        config: DatabaseConnectionConfig,
        connectionID: String,
        fingerprint: String,
        ephemeralSecrets: SSHRuntimeSecrets?,
        attachTerminationCleanup: Bool
    ) async throws -> ActiveTunnel {
        guard FileManager.default.isExecutableFile(atPath: sshBinaryPath) else {
            throw DatabaseClientError.sshTunnelFailed("System OpenSSH client not found at \(sshBinaryPath).")
        }

        let secretForAskPass = try resolveAskPassSecret(
            for: config,
            ephemeralSecrets: ephemeralSecrets
        )

        var lastError: Error?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                return try await spawnSingleTunnelAttempt(
                    config: config,
                    connectionID: connectionID,
                    fingerprint: fingerprint,
                    secretForAskPass: secretForAskPass,
                    attachTerminationCleanup: attachTerminationCleanup
                )
            } catch let error as BindRaceError {
                lastError = DatabaseClientError.sshTunnelFailed(error.message)
                if attempt == 2 {
                    break
                }
            }
        }
        throw lastError ?? DatabaseClientError.sshTunnelFailed("Unable to bind local port for SSH tunnel.")
    }

    private struct BindRaceError: Error {
        let message: String
    }

    private func spawnSingleTunnelAttempt(
        config: DatabaseConnectionConfig,
        connectionID: String,
        fingerprint: String,
        secretForAskPass: String?,
        attachTerminationCleanup: Bool
    ) async throws -> ActiveTunnel {
        let localPort = try Self.allocateLocalPort()
        let controlSocketPath = try Self.makeControlSocketPath()

        let args = try Self.buildSSHArguments(
            config: config,
            localPort: localPort,
            controlSocketPath: controlSocketPath,
            hasSecretForAskPass: secretForAskPass != nil
        )

        var askPassDir: URL?
        defer {
            if let askPassDir {
                try? FileManager.default.removeItem(at: askPassDir)
            }
        }

        var env = ProcessInfo.processInfo.environment
        if let secretForAskPass {
            let askPass = try createAskPassHelper(secret: secretForAskPass)
            askPassDir = askPass.directory
            env["SSH_ASKPASS"] = askPass.scriptPath
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = "herdy:0"
            env["HERDY_SSH_SECRET_FILE"] = askPass.secretFilePath
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: sshBinaryPath)
        process.arguments = args
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let stderrBuffer = StderrBuffer()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrBuffer.append(chunk)
            }
        }

        try process.run()
        let registryID = processRegistry.register(process: process, controlSocketPath: controlSocketPath)

        let sshHost = config.sshTunnel?.host.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let deadline = Date().addingTimeInterval(16.0)

        while Date() < deadline {
            if Task.isCancelled {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                process.terminate()
                processRegistry.unregister(registryID)
                throw CancellationError()
            }

            if FileManager.default.fileExists(atPath: controlSocketPath) && process.isRunning {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                if attachTerminationCleanup {
                    process.terminationHandler = { [weak self] _ in
                        Task {
                            await self?.handleUnexpectedTermination(connectionID: connectionID, registryID: registryID)
                        }
                    }
                }
                return ActiveTunnel(
                    connectionID: connectionID,
                    localPort: localPort,
                    fingerprint: fingerprint,
                    process: process,
                    controlSocketPath: controlSocketPath,
                    registryID: registryID
                )
            }

            if !process.isRunning {
                // Allow readabilityHandler a moment to flush trailing stderr bytes.
                try? await Task.sleep(nanoseconds: 40_000_000)
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                let remaining = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                stderrBuffer.append(remaining)
                processRegistry.unregister(registryID)

                let rawErr = stderrBuffer.text()
                if Self.isLocalPortBindRace(rawErr) {
                    throw BindRaceError(message: Self.formatSSHError(rawErr, sshHost: sshHost))
                }
                throw DatabaseClientError.sshTunnelFailed(Self.formatSSHError(rawErr, sshHost: sshHost))
            }

            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        stderrPipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
        }
        processRegistry.unregister(registryID)
        let rawErr = stderrBuffer.text()
        if !rawErr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DatabaseClientError.sshTunnelFailed(Self.formatSSHError(rawErr, sshHost: sshHost))
        }
        throw DatabaseClientError.sshTunnelFailed("Timed out connecting to SSH server \(sshHost).")
    }

    private func resolveAskPassSecret(
        for config: DatabaseConnectionConfig,
        ephemeralSecrets: SSHRuntimeSecrets?
    ) throws -> String? {
        guard let ssh = config.sshTunnel else { return nil }
        switch ssh.authMethod {
        case .agent:
            return nil

        case .privateKey:
            if let explicit = ephemeralSecrets?.passphrase {
                return explicit.isEmpty ? nil : explicit
            }
            return try credentials.secret(for: config.id, kind: .passphrase)

        case .password:
            if let explicit = ephemeralSecrets?.password {
                return explicit.isEmpty ? nil : explicit
            }
            return try credentials.secret(for: config.id, kind: .password)
        }
    }

    private func createAskPassHelper(secret: String) throws -> (directory: URL, scriptPath: String, secretFilePath: String) {
        let dir = paths.runDir
            .appendingPathComponent("ssh-askpass", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let secretFile = dir.appendingPathComponent("secret")
        try Data((secret + "\n").utf8).write(to: secretFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretFile.path)

        let scriptFile = dir.appendingPathComponent("askpass.sh")
        let script = "#!/bin/sh\ncat \"$HERDY_SSH_SECRET_FILE\"\n"
        try Data(script.utf8).write(to: scriptFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptFile.path)

        return (dir, scriptFile.path, secretFile.path)
    }

    // MARK: - Pure Testable Helpers

    public static func tunnelFingerprint(for config: DatabaseConnectionConfig) -> String {
        let ssh = config.sshTunnel
        return [
            ssh?.enabled == true ? "1" : "0",
            ssh?.host.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            ssh?.port.map(String.init) ?? "",
            ssh?.username.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            ssh?.authMethod.rawValue ?? "",
            ssh?.expandedPrivateKeyPath ?? "",
            ssh?.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            config.host.trimmingCharacters(in: .whitespacesAndNewlines),
            String(config.port)
        ].joined(separator: "|")
    }

    public static func buildSSHArguments(
        config: DatabaseConnectionConfig,
        localPort: Int,
        controlSocketPath: String,
        hasSecretForAskPass: Bool,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> [String] {
        guard let ssh = config.sshTunnel, ssh.isActive else {
            throw DatabaseClientError.sshTunnelFailed("SSH tunnel is not configured.")
        }

        let sshHost = ssh.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let sshUser = ssh.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let jumpHost = ssh.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDBHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let dbHost = rawDBHost.isEmpty ? "127.0.0.1" : rawDBHost

        guard !sshHost.isEmpty, !sshHost.hasPrefix("-") else {
            throw DatabaseClientError.sshTunnelFailed("Invalid SSH host.")
        }
        if !sshUser.isEmpty && sshUser.hasPrefix("-") {
            throw DatabaseClientError.sshTunnelFailed("Invalid SSH username.")
        }
        if !jumpHost.isEmpty && jumpHost.hasPrefix("-") {
            throw DatabaseClientError.sshTunnelFailed("Invalid Jump Host.")
        }
        if dbHost.hasPrefix("-") {
            throw DatabaseClientError.sshTunnelFailed("Invalid target database host.")
        }
        if let sshPort = ssh.port, !(1...65535).contains(sshPort) {
            throw DatabaseClientError.sshTunnelFailed("SSH port must be between 1 and 65535.")
        }
        guard (1...65535).contains(config.port) else {
            throw DatabaseClientError.sshTunnelFailed("Database port must be between 1 and 65535.")
        }
        guard (1...65535).contains(localPort) else {
            throw DatabaseClientError.sshTunnelFailed("Local tunnel port must be between 1 and 65535.")
        }

        let formattedDBHost: String
        if dbHost.contains(":") && !(dbHost.hasPrefix("[") && dbHost.hasSuffix("]")) {
            formattedDBHost = "[\(dbHost)]"
        } else {
            formattedDBHost = dbHost
        }

        var args: [String] = [
            "-N",
            "-T",
            "-L", "127.0.0.1:\(localPort):\(formattedDBHost):\(config.port)",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-o", "ControlMaster=yes",
            "-o", "ControlPath=\(controlSocketPath)",
            "-o", "ControlPersist=no"
        ]

        switch ssh.authMethod {
        case .agent:
            args.append(contentsOf: ["-o", "BatchMode=yes"])

        case .privateKey:
            let keyPath = ssh.expandedPrivateKeyPath
            guard !keyPath.isEmpty else {
                throw DatabaseClientError.sshTunnelFailed("Private key path is required.")
            }
            guard fileExists(keyPath) else {
                throw DatabaseClientError.sshTunnelFailed("Private key file not found at \(keyPath).")
            }
            args.append(contentsOf: ["-i", keyPath, "-o", "IdentitiesOnly=yes"])
            if hasSecretForAskPass {
                args.append(contentsOf: ["-o", "NumberOfPasswordPrompts=1"])
            } else {
                args.append(contentsOf: ["-o", "BatchMode=yes"])
            }

        case .password:
            guard hasSecretForAskPass else {
                throw DatabaseClientError.sshTunnelFailed("SSH password is required for password authentication.")
            }
            args.append(contentsOf: [
                "-o", "PubkeyAuthentication=no",
                "-o", "PreferredAuthentications=keyboard-interactive,password",
                "-o", "NumberOfPasswordPrompts=1"
            ])
        }

        if let sshPort = ssh.port {
            args.append(contentsOf: ["-p", String(sshPort)])
        }
        if !sshUser.isEmpty {
            args.append(contentsOf: ["-l", sshUser])
        }
        if !jumpHost.isEmpty {
            args.append(contentsOf: ["-J", jumpHost])
        }

        args.append(sshHost)
        return args
    }

    public static func formatSSHError(_ rawStderr: String, sshHost: String) -> String {
        let lower = rawStderr.lowercased()
        let hostLabel = sshHost.isEmpty ? "the SSH server" : sshHost

        if lower.contains("remote host identification has changed") {
            return "Host key for \(hostLabel) has changed in ~/.ssh/known_hosts. Verify the server fingerprint and run `ssh-keygen -R \(hostLabel)` if the change is expected."
        }
        if lower.contains("unprotected private key file") || lower.contains("bad permissions") {
            return "Private key file permissions are too open. Run `chmod 600` on your private key file and try again."
        }
        if lower.contains("permission denied") {
            return "SSH authentication failed for \(hostLabel). Check your SSH username, key/passphrase, SSH agent, or password."
        }
        if lower.contains("could not resolve hostname") {
            return "Could not resolve SSH hostname \"\(hostLabel)\". Check the hostname or ~/.ssh/config entry."
        }
        if lower.contains("connection refused") {
            return "Connection refused by SSH server \(hostLabel). Verify the SSH host and port."
        }
        if lower.contains("operation timed out") || lower.contains("connection timed out") {
            return "Connection to SSH server \(hostLabel) timed out. Check network connectivity and firewall rules."
        }
        if lower.contains("could not request local forwarding") || lower.contains("cannot listen to port") {
            return "SSH server \(hostLabel) refused local port forwarding (AllowTcpForwarding may be disabled)."
        }

        let meaningfulLines = rawStderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty && !line.hasPrefix("Warning: Permanently added ")
            }

        if meaningfulLines.isEmpty {
            return "Failed to open SSH tunnel to \(hostLabel)."
        }
        return meaningfulLines.joined(separator: " ")
    }

    public static func allocateLocalPort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DatabaseClientError.sshTunnelFailed("Failed to allocate local socket (errno \(errno)).")
        }
        defer { Darwin.close(fd) }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw DatabaseClientError.sshTunnelFailed("Failed to bind local tunnel port (errno \(errno)).")
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else {
            throw DatabaseClientError.sshTunnelFailed("Failed to read assigned local tunnel port (errno \(errno)).")
        }

        let port = Int(UInt16(bigEndian: boundAddr.sin_port))
        guard (1...65535).contains(port) else {
            throw DatabaseClientError.sshTunnelFailed("Invalid ephemeral port \(port) assigned by OS.")
        }
        return port
    }

    private static func makeControlSocketPath() throws -> String {
        let dir = "/tmp/herdy-ssh-\(getuid())"
        try FileManager.default.createDirectory(
            atPath: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased())
        return "\(dir)/\(suffix).sock"
    }

    private static func isLocalPortBindRace(_ rawStderr: String) -> Bool {
        let lower = rawStderr.lowercased()
        return lower.contains("address already in use") || lower.contains("cannot listen to port")
    }
}
