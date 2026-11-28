import Darwin
import Foundation

/// A session-owned proxy that shares neither the main Caddy admin endpoint nor its routes.
final class ExposeBridge {
    let port: Int
    private let directory: URL
    private let phpManager: PHPManager
    private let process = Process()
    private let logPipe = Pipe()

    init(
        site: DetectedSite,
        config: HerdyConfig,
        caddyManager: CaddyManager,
        phpInstallations: [PHPInstallation]
    ) throws {
        guard let binary = caddyManager.findCaddyBinary(overridePath: config.caddyBinaryPath) else {
            throw CaddyError.binaryNotFound
        }

        // Keep the PHP-FPM Unix socket path short, regardless of HERDY_HOME or TMPDIR.
        var template = Array("/tmp/herdy-expose.XXXXXX".utf8CString)
        guard let created = mkdtemp(&template) else {
            throw CaddyError.exposeBridgeFailed("Could not create a temporary directory.")
        }
        directory = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        phpManager = PHPManager(paths: HerdyPaths(rootDir: directory))

        do {
            let (listener, confirmationPort) = try Self.bindLoopback()
            defer { Darwin.close(listener) }
            guard listen(listener, 4) == 0 else {
                throw CaddyError.exposeBridgeFailed("Could not listen for Caddy startup confirmation.")
            }
            phpManager.onLog = caddyManager.onLog
            if site.runtime.usesPHPFPM {
                let version = site.phpVersion ?? config.globalPHPVersion ?? "8.4"
                guard let installation = phpInstallations.first(where: { $0.version == version }) else {
                    throw CaddyError.exposeBridgeFailed("PHP-FPM \(version) is required for \(site.domain).")
                }
                try phpManager.startPool(for: installation)
                let socket = phpManager.socketPath(for: version)
                let deadline = ProcessInfo.processInfo.systemUptime + 3
                while !FileManager.default.fileExists(atPath: socket) {
                    guard phpManager.isPoolRunning(version: version), ProcessInfo.processInfo.systemUptime < deadline else {
                        throw CaddyError.exposeBridgeFailed("PHP-FPM \(version) did not open its socket.")
                    }
                    Thread.sleep(forTimeInterval: 0.025)
                }
            }

            let (reservation, bridgePort) = try Self.bindLoopback()
            Darwin.close(reservation)
            port = bridgePort

            let caddyfile = directory.appendingPathComponent("Caddyfile")
            try CaddyManager.generateExposeCaddyfile(site: site, port: port, config: config, phpManager: phpManager)
                .write(to: caddyfile, atomically: true, encoding: .utf8)

            let challenge = Data(UUID().uuidString.utf8)
            let input = Pipe()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = [
                "run", "--config", caddyfile.path, "--adapter", "caddyfile",
                "--pingback", "127.0.0.1:\(confirmationPort)"
            ]
            process.environment = ProcessInfo.processInfo.environment.merging([
                "XDG_DATA_HOME": directory.path,
                "XDG_CONFIG_HOME": directory.path,
                "XDG_CACHE_HOME": directory.path
            ]) { _, value in value }
            process.standardInput = input
            process.standardOutput = logPipe
            process.standardError = logPipe
            let log = caddyManager.onLog
            logPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                    log?(LogEntry(source: "expose-\(site.id)", stream: .system, message: String(line)))
                }
            }

            // The challenge fits in the pipe buffer, so it can be queued before spawning Caddy.
            try input.fileHandleForWriting.write(contentsOf: challenge)
            try input.fileHandleForWriting.close()
            try process.run()

            let deadline = ProcessInfo.processInfo.systemUptime + 3
            var pollDescriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                if poll(&pollDescriptor, 1, 50) > 0, Self.confirmStartup(listener, challenge: challenge) {
                    return
                }
            }
            throw CaddyError.exposeBridgeFailed("Caddy did not confirm startup for \(site.domain). See Logs for details.")
        } catch {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            logPipe.fileHandleForReading.readabilityHandler = nil
            phpManager.stopAllPools()
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func watchForExit(_ onExit: @escaping () -> Void) {
        process.terminationHandler = { _ in onExit() }
        if !process.isRunning {
            onExit()
        }
    }

    deinit {
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        logPipe.fileHandleForReading.readabilityHandler = nil
        phpManager.stopAllPools()
        try? FileManager.default.removeItem(at: directory)
    }

    private static func confirmStartup(_ listener: Int32, challenge: Data) -> Bool {
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { return false }
        defer { Darwin.close(connection) }
        var timeout = timeval(tv_sec: 0, tv_usec: 100_000)
        guard setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            return false
        }
        var bytes = Data(count: challenge.count)
        let count = bytes.withUnsafeMutableBytes { recv(connection, $0.baseAddress, $0.count, MSG_WAITALL) }
        return count == challenge.count && bytes == challenge
    }

    static func hasListener(on port: Int) -> Bool {
        guard let (socket, _) = try? bindLoopback(port: port) else { return true }
        Darwin.close(socket)
        return false
    }

    private static func bindLoopback(port: Int = 0) throws -> (Int32, Int) {
        guard (0...Int(UInt16.max)).contains(port) else {
            throw CaddyError.exposeBridgeFailed("Invalid loopback port.")
        }
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw CaddyError.exposeBridgeFailed("Could not open a loopback socket.")
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                guard Darwin.bind(descriptor, socketAddress, size) == 0 else { return false }
                return getsockname(descriptor, socketAddress, &size) == 0
            }
        }
        guard result else {
            Darwin.close(descriptor)
            throw CaddyError.exposeBridgeFailed("Could not bind a loopback socket.")
        }
        return (descriptor, Int(UInt16(bigEndian: address.sin_port)))
    }
}
