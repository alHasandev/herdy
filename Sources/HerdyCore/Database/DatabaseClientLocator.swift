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
        preferredBinDirectory: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        findMySQLFamilyTool(
            "mysql",
            preferredVersion: preferredVersion,
            preferredBinDirectory: preferredBinDirectory,
            paths: paths
        )
    }

    public static func findMySQLDumpBinary(
        preferredVersion: String? = nil,
        preferredBinDirectory: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        findMySQLFamilyTool(
            "mysqldump",
            preferredVersion: preferredVersion,
            preferredBinDirectory: preferredBinDirectory,
            paths: paths
        )
    }

    public static func findPsqlBinary(
        preferredVersion: String? = nil,
        preferredBinDirectory: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        findPostgreSQLFamilyTool(
            "psql",
            preferredVersion: preferredVersion,
            preferredBinDirectory: preferredBinDirectory,
            paths: paths
        )
    }

    public static func findPgDumpBinary(
        preferredVersion: String? = nil,
        preferredBinDirectory: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        findPostgreSQLFamilyTool(
            "pg_dump",
            preferredVersion: preferredVersion,
            preferredBinDirectory: preferredBinDirectory,
            paths: paths
        )
    }

    public static func findPgRestoreBinary(
        preferredVersion: String? = nil,
        preferredBinDirectory: String? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> String? {
        findPostgreSQLFamilyTool(
            "pg_restore",
            preferredVersion: preferredVersion,
            preferredBinDirectory: preferredBinDirectory,
            paths: paths
        )
    }

    private static func findMySQLFamilyTool(
        _ toolName: String,
        preferredVersion: String?,
        preferredBinDirectory: String?,
        paths: HerdyPaths
    ) -> String? {
        let discovered = ServiceCatalog.discoverVersions(for: .mysql, paths: paths)
        var discoveredDirs: [String] = []
        if let preferredVersion, !preferredVersion.isEmpty {
            for ver in discovered where ver.version == preferredVersion {
                discoveredDirs.append(ver.binDir)
            }
        }
        for ver in discovered {
            discoveredDirs.append(ver.binDir)
        }

        return findMySQLFamilyTool(
            toolName,
            preferredBinDirectory: preferredBinDirectory,
            discoveredBinDirs: discoveredDirs,
            runningBinDirs: {
                LocalDatabaseDetector.detectRunningServices(paths: paths)
                    .filter { $0.engine == .mysql }
                    .compactMap(\.binaryDirectory)
            }
        )
    }

    static func findMySQLFamilyTool(
        _ toolName: String,
        preferredBinDirectory: String? = nil,
        discoveredBinDirs: [String] = [],
        optRoots: [String] = ["/opt/homebrew/opt", "/usr/local/opt"],
        standardBinDirs: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
        dbnginRoot: String = "/Users/Shared/DBngin",
        mysqlInstallerRoot: String = "/usr/local",
        mampRoot: String = "/Applications/MAMP/Library/bin",
        herdRoot: String = NSString(string: "~/Library/Application Support/Herd").expandingTildeInPath,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        runningBinDirs: () -> [String] = { [] }
    ) -> String? {
        let fm = FileManager.default
        let toolNames = mysqlFamilyToolAliases(for: toolName)
        var candidateDirs: [String] = []

        if let preferredBinDirectory {
            let expanded = NSString(string: preferredBinDirectory).expandingTildeInPath
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !expanded.isEmpty {
                candidateDirs.append(expanded)
            }
        }

        candidateDirs.append(contentsOf: discoveredBinDirs)

        for root in optRoots {
            let entries = sortedDirectoryEntriesDescending(at: root, fileManager: fm)
            for entry in entries
                where entry == "mysql" || entry.hasPrefix("mysql@") || entry == "mysql-client" || entry.hasPrefix("mysql-client@") {
                candidateDirs.append((root as NSString).appendingPathComponent("\(entry)/bin"))
            }
            for entry in entries where entry == "mariadb" || entry.hasPrefix("mariadb@") {
                candidateDirs.append((root as NSString).appendingPathComponent("\(entry)/bin"))
            }
        }

        candidateDirs.append(contentsOf: standardBinDirs)

        // DBngin
        let dbnginMySQLRoot = (dbnginRoot as NSString).appendingPathComponent("mysql")
        for versionDir in sortedDirectoryEntriesDescending(at: dbnginMySQLRoot, fileManager: fm) {
            candidateDirs.append((dbnginMySQLRoot as NSString).appendingPathComponent("\(versionDir)/bin"))
        }
        let dbnginMariaDBRoot = (dbnginRoot as NSString).appendingPathComponent("mariadb")
        for versionDir in sortedDirectoryEntriesDescending(at: dbnginMariaDBRoot, fileManager: fm) {
            candidateDirs.append((dbnginMariaDBRoot as NSString).appendingPathComponent("\(versionDir)/bin"))
        }

        // Official MySQL Installer
        candidateDirs.append((mysqlInstallerRoot as NSString).appendingPathComponent("mysql/bin"))
        for entry in sortedDirectoryEntriesDescending(at: mysqlInstallerRoot, fileManager: fm) where entry.hasPrefix("mysql-") {
            candidateDirs.append((mysqlInstallerRoot as NSString).appendingPathComponent("\(entry)/bin"))
        }

        // MAMP
        for entry in sortedDirectoryEntriesDescending(at: mampRoot, fileManager: fm) where entry.hasPrefix("mysql") {
            candidateDirs.append((mampRoot as NSString).appendingPathComponent("\(entry)/bin"))
        }
        candidateDirs.append(mampRoot)

        // Laravel Herd
        let herdBin = (herdRoot as NSString).appendingPathComponent("bin")
        candidateDirs.append(herdBin)
        let herdMySQLRoot = (herdBin as NSString).appendingPathComponent("services/mysql")
        for entry in sortedDirectoryEntriesDescending(at: herdMySQLRoot, fileManager: fm) {
            candidateDirs.append((herdMySQLRoot as NSString).appendingPathComponent("\(entry)/bin"))
        }

        if let pathEnv {
            for dir in pathEnv.split(separator: ":") {
                candidateDirs.append(String(dir))
            }
        }

        if let found = firstExecutable(for: toolNames, in: candidateDirs, fileManager: fm) {
            return found
        }

        return firstExecutable(for: toolNames, in: runningBinDirs(), fileManager: fm)
    }

    private static func findPostgreSQLFamilyTool(
        _ toolName: String,
        preferredVersion: String?,
        preferredBinDirectory: String?,
        paths: HerdyPaths
    ) -> String? {
        let discovered = ServiceCatalog.discoverVersions(for: .postgresql, paths: paths)
        var discoveredDirs: [String] = []
        if let preferredVersion, !preferredVersion.isEmpty {
            for ver in discovered where ver.version == preferredVersion {
                discoveredDirs.append(ver.binDir)
            }
        }
        for ver in discovered {
            discoveredDirs.append(ver.binDir)
        }

        return findPostgreSQLFamilyTool(
            toolName,
            preferredBinDirectory: preferredBinDirectory,
            discoveredBinDirs: discoveredDirs,
            runningBinDirs: {
                LocalDatabaseDetector.detectRunningServices(paths: paths)
                    .filter { $0.engine == .postgresql }
                    .compactMap(\.binaryDirectory)
            }
        )
    }

    static func findPostgreSQLFamilyTool(
        _ toolName: String,
        preferredBinDirectory: String? = nil,
        discoveredBinDirs: [String] = [],
        optRoots: [String] = ["/opt/homebrew/opt", "/usr/local/opt"],
        standardBinDirs: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
        dbnginRoot: String = "/Users/Shared/DBngin",
        postgresAppVersionsRoot: String = "/Applications/Postgres.app/Contents/Versions",
        edbPostgresRoot: String = "/Library/PostgreSQL",
        herdRoot: String = NSString(string: "~/Library/Application Support/Herd").expandingTildeInPath,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        runningBinDirs: () -> [String] = { [] }
    ) -> String? {
        let fm = FileManager.default
        let toolNames = [toolName]
        var candidateDirs: [String] = []

        if let preferredBinDirectory {
            let expanded = NSString(string: preferredBinDirectory).expandingTildeInPath
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !expanded.isEmpty {
                candidateDirs.append(expanded)
            }
        }

        candidateDirs.append(contentsOf: discoveredBinDirs)

        for root in optRoots {
            let entries = sortedDirectoryEntriesDescending(at: root, fileManager: fm)
            for entry in entries
                where entry == "postgresql" || entry.hasPrefix("postgresql@") || entry == "libpq" || entry.hasPrefix("libpq@") {
                candidateDirs.append((root as NSString).appendingPathComponent("\(entry)/bin"))
            }
        }

        candidateDirs.append(contentsOf: standardBinDirs)

        // DBngin
        let dbnginPostgresRoot = (dbnginRoot as NSString).appendingPathComponent("postgresql")
        for versionDir in sortedDirectoryEntriesDescending(at: dbnginPostgresRoot, fileManager: fm) {
            candidateDirs.append((dbnginPostgresRoot as NSString).appendingPathComponent("\(versionDir)/bin"))
        }

        // Postgres.app
        candidateDirs.append((postgresAppVersionsRoot as NSString).appendingPathComponent("latest/bin"))
        for versionDir in sortedDirectoryEntriesDescending(at: postgresAppVersionsRoot, fileManager: fm) where versionDir != "latest" {
            candidateDirs.append((postgresAppVersionsRoot as NSString).appendingPathComponent("\(versionDir)/bin"))
        }

        // Official PostgreSQL Installer (EDB)
        for versionDir in sortedDirectoryEntriesDescending(at: edbPostgresRoot, fileManager: fm) {
            candidateDirs.append((edbPostgresRoot as NSString).appendingPathComponent("\(versionDir)/bin"))
        }

        // Laravel Herd
        candidateDirs.append((herdRoot as NSString).appendingPathComponent("bin"))

        if let pathEnv {
            for dir in pathEnv.split(separator: ":") {
                candidateDirs.append(String(dir))
            }
        }

        if let found = firstExecutable(for: toolNames, in: candidateDirs, fileManager: fm) {
            return found
        }

        return firstExecutable(for: toolNames, in: runningBinDirs(), fileManager: fm)
    }

    private static func mysqlFamilyToolAliases(for toolName: String) -> [String] {
        switch toolName {
        case "mysql":
            return ["mysql", "mariadb"]
        case "mysqldump":
            return ["mysqldump", "mariadb-dump"]
        default:
            return [toolName]
        }
    }

    private static func sortedDirectoryEntriesDescending(at root: String, fileManager: FileManager) -> [String] {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: root) else {
            return []
        }
        return entries
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
    }

    private static func firstExecutable(for toolNames: [String], in binDirs: [String], fileManager: FileManager) -> String? {
        for dir in binDirs where !dir.isEmpty {
            for toolName in toolNames {
                let path = (dir as NSString).appendingPathComponent(toolName)
                if fileManager.isExecutableFile(atPath: path) {
                    return path
                }
            }
        }
        return nil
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
                let execDir = (executable as NSString).deletingLastPathComponent
                let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
                let execPrefix = execDir.isEmpty ? "" : "\(execDir):"
                env["PATH"] = "\(execPrefix)/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(basePath)"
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
