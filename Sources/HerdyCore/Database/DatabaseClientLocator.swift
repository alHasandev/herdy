import Foundation

public struct ProcessExecutionOutput: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let durationMs: Double
}

public enum DatabaseClientLocator {
    public static func findMySQLBinary(
        preferredVersion: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        let discovered = ServiceCatalog.discoverVersions(for: .mysql, paths: paths)
        if let preferredVersion, !preferredVersion.isEmpty {
            for ver in discovered where ver.version == preferredVersion {
                candidates.append((ver.binDir as NSString).appendingPathComponent("mysql"))
            }
        }
        for ver in discovered {
            candidates.append((ver.binDir as NSString).appendingPathComponent("mysql"))
        }

        let optRoots = ["/opt/homebrew/opt", "/usr/local/opt"]
        for root in optRoots {
            if let entries = try? fm.contentsOfDirectory(atPath: root) {
                for entry in entries.sorted().reversed()
                    where entry == "mysql" || entry.hasPrefix("mysql@") || entry == "mysql-client" || entry.hasPrefix("mysql-client@") {
                    candidates.append((root as NSString).appendingPathComponent("\(entry)/bin/mysql"))
                }
            }
        }

        candidates.append(contentsOf: [
            "/opt/homebrew/bin/mysql",
            "/usr/local/bin/mysql"
        ])

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append((String(dir) as NSString).appendingPathComponent("mysql"))
            }
        }

        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func findPsqlBinary(
        preferredVersion: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        let discovered = ServiceCatalog.discoverVersions(for: .postgresql, paths: paths)
        if let preferredVersion, !preferredVersion.isEmpty {
            for ver in discovered where ver.version == preferredVersion {
                candidates.append((ver.binDir as NSString).appendingPathComponent("psql"))
            }
        }
        for ver in discovered {
            candidates.append((ver.binDir as NSString).appendingPathComponent("psql"))
        }

        let optRoots = ["/opt/homebrew/opt", "/usr/local/opt"]
        for root in optRoots {
            if let entries = try? fm.contentsOfDirectory(atPath: root) {
                for entry in entries.sorted().reversed()
                    where entry == "postgresql" || entry.hasPrefix("postgresql@") || entry == "libpq" {
                    candidates.append((root as NSString).appendingPathComponent("\(entry)/bin/psql"))
                }
            }
        }

        candidates.append(contentsOf: [
            "/opt/homebrew/bin/psql",
            "/usr/local/bin/psql"
        ])

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append((String(dir) as NSString).appendingPathComponent("psql"))
            }
        }

        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func runProcessAsync(
        executable: String,
        arguments: [String],
        extraEnvironment: [String: String] = [:],
        stdinData: Data? = nil,
        timeoutSeconds: TimeInterval = 30
    ) async throws -> ProcessExecutionOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let start = CFAbsoluteTimeGetCurrent()
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                var env = ProcessInfo.processInfo.environment
                let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
                env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(basePath)"
                for (k, v) in extraEnvironment {
                    env[k] = v
                }
                process.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                var inPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    inPipe = pipe
                }

                let stateLock = NSLock()
                var outData = Data()
                var errData = Data()
                var finished = false

                let ioGroup = DispatchGroup()
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                if let stdinData, let inPipe {
                    DispatchQueue.global(qos: .utility).async {
                        inPipe.fileHandleForWriting.write(stdinData)
                        try? inPipe.fileHandleForWriting.close()
                    }
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    stateLock.lock()
                    let alreadyDone = finished
                    stateLock.unlock()
                    if !alreadyDone && process.isRunning {
                        process.terminate()
                    }
                }
                timer.resume()

                process.waitUntilExit()
                ioGroup.wait()
                timer.cancel()

                stateLock.lock()
                let timedOut = !finished && process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM
                finished = true
                stateLock.unlock()

                let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                if timedOut {
                    continuation.resume(throwing: DatabaseClientError.timeout("Command timed out after \(Int(timeoutSeconds))s"))
                    return
                }

                continuation.resume(returning: ProcessExecutionOutput(
                    exitCode: process.terminationStatus,
                    stdout: outData,
                    stderr: errData,
                    durationMs: elapsedMs
                ))
            }
        }
    }
}
