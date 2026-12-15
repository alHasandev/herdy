import Foundation

public struct ListeningSocketEntry: Equatable, Hashable, Sendable {
    public let pid: Int32
    public let processName: String
    public let host: String
    public let port: Int

    public init(pid: Int32, processName: String, host: String, port: Int) {
        self.pid = pid
        self.processName = processName
        self.host = host
        self.port = port
    }
}

public struct DetectedLocalDatabaseService: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(engine.rawValue):\(port):\(pid)" }
    public let engine: DatabaseEngine
    public let processName: String
    public let pid: Int32
    public let host: String
    public let port: Int
    public let source: String
    public let dataDirectory: String?
    public let socketPath: String?
    public let binaryDirectory: String?
    public let commandLine: String
    public let isManagedByHerdy: Bool
    public let managedServiceID: String?

    public init(
        engine: DatabaseEngine,
        processName: String,
        pid: Int32,
        host: String,
        port: Int,
        source: String,
        dataDirectory: String? = nil,
        socketPath: String? = nil,
        binaryDirectory: String? = nil,
        commandLine: String = "",
        isManagedByHerdy: Bool = false,
        managedServiceID: String? = nil
    ) {
        self.engine = engine
        self.processName = processName
        self.pid = pid
        self.host = host
        self.port = port
        self.source = source
        self.dataDirectory = dataDirectory
        self.socketPath = socketPath
        self.binaryDirectory = binaryDirectory
        self.commandLine = commandLine
        self.isManagedByHerdy = isManagedByHerdy
        self.managedServiceID = managedServiceID
    }

    public func toConnectionConfig(id overrideID: String? = nil) -> DatabaseConnectionConfig {
        let username: String
        let defaultDB: String
        switch engine {
        case .mysql:
            username = "root"
            defaultDB = ""
        case .postgresql:
            username = (source == "Homebrew" || source == "Postgres.app") ? NSUserName() : "postgres"
            defaultDB = "postgres"
        case .redis:
            username = ""
            defaultDB = ""
        }

        return DatabaseConnectionConfig(
            id: overrideID ?? "detected:\(engine.rawValue):\(port):\(pid)",
            name: "\(engine.displayName) (\(source) :\(port))",
            engine: engine,
            host: host,
            port: port,
            username: username,
            password: "",
            defaultDatabase: defaultDB,
            redisDB: 0,
            socketPath: nil,
            clientBinDirectory: binaryDirectory,
            managedServiceID: nil
        )
    }

    public static func isLocalHost(_ host: String) -> Bool {
        switch host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "127.0.0.1", "localhost", "::1", "0.0.0.0", "*":
            return true
        default:
            return false
        }
    }

    public func matchesSavedConnection(_ connection: DatabaseConnectionConfig) -> Bool {
        guard !connection.usesSSHTunnel else {
            return false
        }
        guard connection.engine == engine, connection.port == port else {
            return false
        }
        if Self.isLocalHost(host) && Self.isLocalHost(connection.host) {
            return true
        }
        return host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == connection.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func isSaved(in connections: [DatabaseConnectionConfig]) -> Bool {
        connections.contains { matchesSavedConnection($0) }
    }
}

public enum LocalDatabaseDetector {
    public static func detectRunningServices(
        managedServices: [ManagedServiceInstance] = [],
        managedServiceStates: [String: ProcessState] = [:],
        paths: HerdyPaths = HerdyPaths()
    ) -> [DetectedLocalDatabaseService] {
        guard let lsofOutput = runUtility("/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]) else {
            return []
        }

        let sockets = parseListeningSockets(from: lsofOutput)
        let matched = sockets.compactMap { entry -> (entry: ListeningSocketEntry, engine: DatabaseEngine)? in
            guard let engine = classifyEngine(processName: entry.processName, port: entry.port) else { return nil }
            return (entry, engine)
        }
        guard !matched.isEmpty else { return [] }

        let uniquePIDs = Array(Set(matched.map { $0.entry.pid })).sorted()
        let pidList = uniquePIDs.map(String.init).joined(separator: ",")
        let psOutput = runUtility("/bin/ps", arguments: ["-p", pidList, "-o", "pid=,args="]) ?? ""
        let commandsByPID = parsePSOutput(psOutput)

        var services: [DetectedLocalDatabaseService] = []
        var seenKeys = Set<String>()

        for (entry, engine) in matched {
            let dedupKey = "\(engine.rawValue):\(entry.port):\(entry.pid)"
            guard seenKeys.insert(dedupKey).inserted else { continue }

            let cmd = commandsByPID[entry.pid] ?? entry.processName
            let inspected = inspectCommandLine(
                cmd,
                processName: entry.processName,
                engine: engine,
                pid: entry.pid,
                managedServices: managedServices,
                managedServiceStates: managedServiceStates,
                paths: paths
            )

            let binaryDir = extractBinaryDirectory(from: cmd, engine: engine)

            services.append(DetectedLocalDatabaseService(
                engine: engine,
                processName: entry.processName,
                pid: entry.pid,
                host: entry.host,
                port: entry.port,
                source: inspected.source,
                dataDirectory: inspected.dataDirectory,
                socketPath: inspected.socketPath,
                binaryDirectory: binaryDir,
                commandLine: cmd,
                isManagedByHerdy: inspected.isManagedByHerdy,
                managedServiceID: inspected.managedServiceID
            ))
        }

        return services.sorted { lhs, rhs in
            if lhs.engine.rawValue != rhs.engine.rawValue {
                return lhs.engine.rawValue < rhs.engine.rawValue
            }
            if lhs.port != rhs.port {
                return lhs.port < rhs.port
            }
            return lhs.pid < rhs.pid
        }
    }

    public static func parseListeningSockets(from lsofOutput: String) -> [ListeningSocketEntry] {
        var currentPID: Int32?
        var currentName: String = ""
        var results: [ListeningSocketEntry] = []
        var seen = Set<String>()

        for rawLine in lsofOutput.components(separatedBy: .newlines) {
            guard let prefix = rawLine.first else { continue }
            let payload = String(rawLine.dropFirst())
            switch prefix {
            case "p":
                currentPID = Int32(payload)
                currentName = ""
            case "c":
                currentName = payload
            case "n":
                guard let pid = currentPID, !currentName.isEmpty else { continue }
                guard let parsed = parseEndpoint(payload) else { continue }
                let key = "\(pid):\(parsed.port)"
                if seen.insert(key).inserted {
                    results.append(ListeningSocketEntry(
                        pid: pid,
                        processName: currentName,
                        host: parsed.host,
                        port: parsed.port
                    ))
                }
            default:
                break
            }
        }
        return results
    }

    public static func classifyEngine(processName: String, port: Int) -> DatabaseEngine? {
        let lower = processName.lowercased()
        if lower.contains("mysqld") || lower.contains("mariadbd") || lower == "mysql" {
            if port == 33060 {
                return nil
            }
            return .mysql
        }
        if lower.contains("postgres") || lower.contains("postmaster") {
            return .postgresql
        }
        if lower.contains("redis") || lower.contains("valkey") {
            return .redis
        }

        let containerKeywords = ["com.docker", "docker", "vpnkit", "orbstack", "colima", "limactl", "qemu"]
        if containerKeywords.contains(where: { lower.contains($0) }) {
            if (3306...3309).contains(port) {
                return .mysql
            }
            if (5432...5439).contains(port) {
                return .postgresql
            }
            if (6379...6385).contains(port) {
                return .redis
            }
        }

        return nil
    }

    public static func parsePSOutput(_ output: String) -> [Int32: String] {
        var map: [Int32: String] = [:]
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let splitIdx = trimmed.firstIndex(where: { $0.isWhitespace }) else { continue }
            let pidStr = String(trimmed[..<splitIdx])
            let cmdStr = trimmed[splitIdx...].trimmingCharacters(in: .whitespaces)
            if let pid = Int32(pidStr), !cmdStr.isEmpty {
                map[pid] = cmdStr
            }
        }
        return map
    }

    public static func inspectCommandLine(
        _ commandLine: String,
        processName: String,
        engine: DatabaseEngine,
        pid: Int32,
        managedServices: [ManagedServiceInstance] = [],
        managedServiceStates: [String: ProcessState] = [:],
        paths: HerdyPaths = HerdyPaths()
    ) -> (source: String, dataDirectory: String?, socketPath: String?, isManagedByHerdy: Bool, managedServiceID: String?) {
        let tokens = tokenizeCommandLine(commandLine)
        var dataDir: String?
        var socketPath: String?

        var idx = 0
        while idx < tokens.count {
            let tok = tokens[idx]
            let nextTok: String? = (idx + 1 < tokens.count) ? tokens[idx + 1] : nil

            if tok.hasPrefix("--datadir=") {
                dataDir = String(tok.dropFirst("--datadir=".count))
            } else if tok == "--datadir", let nextTok {
                dataDir = nextTok
                idx += 1
            } else if tok.hasPrefix("--pgdata=") {
                dataDir = String(tok.dropFirst("--pgdata=".count))
            } else if tok == "-D", let nextTok {
                dataDir = nextTok
                idx += 1
            } else if tok.hasPrefix("-D") && tok.count > 2 {
                dataDir = String(tok.dropFirst(2))
            } else if tok == "--dir", let nextTok, engine == .redis {
                dataDir = nextTok
                idx += 1
            } else if tok.hasPrefix("--socket=") {
                socketPath = String(tok.dropFirst("--socket=".count))
            } else if (tok == "--socket" || tok == "-S"), let nextTok {
                socketPath = nextTok
                idx += 1
            } else if tok == "-k", let nextTok, engine == .postgresql {
                socketPath = nextTok
                idx += 1
            }
            idx += 1
        }

        var matchedServiceID: String?
        for (svcID, state) in managedServiceStates {
            if case .running(let runningPID) = state, runningPID == pid {
                matchedServiceID = svcID
                break
            }
        }

        let herdyRoot = paths.rootDir.standardizedFileURL.path
        let mentionsHerdy = commandLine.contains(herdyRoot) || (dataDir?.contains(herdyRoot) == true) || (socketPath?.contains(herdyRoot) == true)
        if matchedServiceID == nil && mentionsHerdy {
            matchedServiceID = managedServices.first { svc in
                let resolvedDir = ServiceCatalog.resolveDataDirectory(for: svc, paths: paths)
                return dataDir == resolvedDir || commandLine.contains(svc.id)
            }?.id
        }

        let isManaged = matchedServiceID != nil || mentionsHerdy
        let lowerCmd = commandLine.lowercased()
        let lowerProc = processName.lowercased()

        let source: String
        if isManaged {
            source = "Herdy Managed"
        } else if lowerCmd.contains("dbngin") || (dataDir?.lowercased().contains("dbngin") == true) {
            source = "DBngin"
        } else if lowerCmd.contains("postgres.app") || (dataDir?.lowercased().contains("/application support/postgres/") == true) {
            source = "Postgres.app"
        } else if lowerCmd.contains("/herd/") || lowerCmd.contains("herd.app") {
            source = "Laravel Herd"
        } else if lowerCmd.contains("/mamp/") {
            source = "MAMP"
        } else if lowerCmd.contains("/opt/homebrew") || lowerCmd.contains("/usr/local/cellar") || lowerCmd.contains("/usr/local/opt") || lowerCmd.contains("/usr/local/var") {
            source = "Homebrew"
        } else if ["com.docker", "docker", "vpnkit", "orbstack", "colima", "limactl", "qemu"].contains(where: { lowerProc.contains($0) || lowerCmd.contains($0) }) {
            source = "Docker / Container"
        } else {
            source = "Local System"
        }

        return (source, dataDir, socketPath, isManaged, matchedServiceID)
    }

    public static func extractBinaryDirectory(from commandLine: String, engine: DatabaseEngine) -> String? {
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let executablePath: String?
        if trimmed.hasPrefix("\"") || trimmed.hasPrefix("'") {
            executablePath = tokenizeCommandLine(trimmed).first
        } else if trimmed.hasPrefix("/") {
            let candidate: String
            if let flagRange = trimmed.range(of: " -") {
                candidate = String(trimmed[..<flagRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else {
                candidate = trimmed
            }
            if FileManager.default.isExecutableFile(atPath: candidate) ||
                (!candidate.contains(" /") && isServerBinaryPath(candidate, engine: engine)) {
                executablePath = candidate
            } else {
                executablePath = tokenizeCommandLine(trimmed).first
            }
        } else {
            executablePath = tokenizeCommandLine(trimmed).first
        }

        guard let execPath = executablePath,
              execPath.hasPrefix("/"),
              isServerBinaryPath(execPath, engine: engine) else {
            return nil
        }

        let dir = (execPath as NSString).deletingLastPathComponent
        guard !dir.isEmpty, dir != "/" else { return nil }
        return dir
    }

    private static func isServerBinaryPath(_ path: String, engine: DatabaseEngine) -> Bool {
        let binaryName = (path as NSString).lastPathComponent.lowercased()
        switch engine {
        case .mysql:
            return binaryName.contains("mysql") || binaryName.contains("mariadb")
        case .postgresql:
            return binaryName.contains("postgres") || binaryName.contains("postmaster")
        case .redis:
            return binaryName.contains("redis") || binaryName.contains("valkey")
        }
    }

    private static func parseEndpoint(_ raw: String) -> (host: String, port: Int)? {
        // Ignore entries like `127.0.0.1:3306->...` if any, though LISTEN sockets are just `host:port`
        let target = raw.components(separatedBy: "->").first ?? raw
        guard let colonIdx = target.lastIndex(of: ":") else { return nil }
        let rawHost = String(target[..<colonIdx])
        let portStr = String(target[target.index(after: colonIdx)...])
        guard let port = Int(portStr) else { return nil }

        let normalizedHost: String
        switch rawHost {
        case "*", "::", "[::]", "::1", "[::1]", "0.0.0.0", "127.0.0.1", "localhost":
            normalizedHost = "127.0.0.1"
        default:
            normalizedHost = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        }
        return (normalizedHost, port)
    }

    private static func tokenizeCommandLine(_ commandLine: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?

        for ch in commandLine {
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func runUtility(_ executable: String, arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
