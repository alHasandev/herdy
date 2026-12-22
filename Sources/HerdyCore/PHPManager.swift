import Foundation

public final class PHPManager {
    public let paths: HerdyPaths
    private var processes: [String: Process] = [:]
    private let lock = NSLock()
    public var onLog: ((LogEntry) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths()) {
        self.paths = paths
    }

    public func discoverInstallations() -> [PHPInstallation] {
        let fm = FileManager.default
        var foundByVersion: [String: PHPInstallation] = [:]

        let roots = [
            "/opt/homebrew/opt",
            "/usr/local/opt"
        ]

        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries where entry == "php" || entry.hasPrefix("php@") {
                let base = (root as NSString).appendingPathComponent(entry)
                let phpBin = (base as NSString).appendingPathComponent("bin/php")
                let fpmBin = (base as NSString).appendingPathComponent("sbin/php-fpm")
                guard fm.isExecutableFile(atPath: phpBin), fm.isExecutableFile(atPath: fpmBin) else {
                    continue
                }
                if let full = readPHPVersion(phpBinary: phpBin),
                   let minor = extractMajorMinor(from: full),
                   foundByVersion[minor] == nil {
                    foundByVersion[minor] = PHPInstallation(
                        version: minor,
                        fullVersion: full,
                        phpBinary: phpBin,
                        phpFpmBinary: fpmBin,
                        source: entry == "php" ? "Homebrew" : "Homebrew (\(entry))"
                    )
                }
            }
        }

        // Also check Herd-managed PHP binaries if present on host
        let herdBinDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Herd/bin")
        if let herdEntries = try? fm.contentsOfDirectory(atPath: herdBinDir) {
            for entry in herdEntries where entry.hasPrefix("php") && entry.count <= 6 {
                let phpBin = (herdBinDir as NSString).appendingPathComponent(entry)
                let fpmBin = (herdBinDir as NSString).appendingPathComponent(entry.replacingOccurrences(of: "php", with: "php-fpm"))
                guard fm.isExecutableFile(atPath: phpBin), fm.isExecutableFile(atPath: fpmBin) else {
                    continue
                }
                if let full = readPHPVersion(phpBinary: phpBin),
                   let minor = extractMajorMinor(from: full),
                   foundByVersion[minor] == nil {
                    foundByVersion[minor] = PHPInstallation(
                        version: minor,
                        fullVersion: full,
                        phpBinary: phpBin,
                        phpFpmBinary: fpmBin,
                        source: "Herd Binaries"
                    )
                }
            }
        }

        return foundByVersion.values.sorted { compareVersions($0.version, $1.version) > 0 }
    }

    public func socketPath(for version: String) -> String {
        let slug = version.replacingOccurrences(of: ".", with: "")
        return paths.runDir.appendingPathComponent("php-\(slug).sock").path
    }

    public func configPath(for version: String) -> String {
        let slug = version.replacingOccurrences(of: ".", with: "")
        return paths.fpmDir.appendingPathComponent("php-fpm-\(slug).conf").path
    }

    public func pidPath(for version: String) -> String {
        let slug = version.replacingOccurrences(of: ".", with: "")
        return paths.runDir.appendingPathComponent("php-fpm-\(slug).pid").path
    }

    public func errorLogPath(for version: String) -> String {
        let slug = version.replacingOccurrences(of: ".", with: "")
        return paths.logsDir.appendingPathComponent("php-fpm-\(slug).log").path
    }

    public static func generateFPMConfig(
        version: String,
        socketPath: String,
        pidPath: String,
        errorLogPath: String
    ) -> String {
        let slug = version.replacingOccurrences(of: ".", with: "")
        return """
        [global]
        pid = "\(pidPath)"
        error_log = "\(errorLogPath)"
        daemonize = no
        log_level = warning

        [herdy-\(slug)]
        listen = "\(socketPath)"
        listen.mode = 0660
        pm = ondemand
        pm.max_children = 10
        pm.process_idle_timeout = 30s
        pm.max_requests = 500
        catch_workers_output = yes
        decorate_workers_output = no
        clear_env = no
        ; Avoid macOS Kerberos credential lookup crashes in forked PHP workers.
        env[PGGSSENCMODE] = disable
        """
    }

    public func ensurePools(for versions: Set<String>, installations: [PHPInstallation]) throws {
        try paths.ensureDirectories()
        let installMap = Dictionary(uniqueKeysWithValues: installations.map { ($0.version, $0) })

        for version in runningVersions() where !versions.contains(version) {
            stopPool(version: version)
        }

        for version in versions.sorted() {
            guard let install = installMap[version] else {
                onLog?(LogEntry(source: "php-fpm", stream: .stderr, message: "PHP \(version) requested by a site, but no php-fpm installation was found."))
                continue
            }
            if !isPoolRunning(version: version) {
                try startPool(for: install)
            }
        }
    }

    public func startPool(for installation: PHPInstallation) throws {
        try paths.ensureDirectories()

        let version = installation.version
        if isPoolRunning(version: version) {
            return
        }

        let sock = socketPath(for: version)
        let pid = pidPath(for: version)
        let errLog = errorLogPath(for: version)
        let conf = configPath(for: version)

        // Clean stale socket
        try? FileManager.default.removeItem(atPath: sock)

        let contents = Self.generateFPMConfig(
            version: version,
            socketPath: sock,
            pidPath: pid,
            errorLogPath: errLog
        )
        try contents.write(toFile: conf, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: installation.phpFpmBinary)
        proc.arguments = ["-F", "-y", conf]

        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = FileHandle.nullDevice

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                handle.readabilityHandler = nil
                return
            }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                self?.onLog?(LogEntry(source: "php-\(version)", stream: .stderr, message: String(line)))
            }
        }

        proc.terminationHandler = { [weak self] process in
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            self?.lock.lock()
            self?.processes.removeValue(forKey: version)
            self?.lock.unlock()
            self?.onLog?(LogEntry(source: "php-\(version)", stream: .system, message: "PHP-FPM \(version) exited (status \(process.terminationStatus))"))
        }

        try proc.run()

        lock.lock()
        processes[version] = proc
        lock.unlock()

        onLog?(LogEntry(source: "php-\(version)", stream: .system, message: "Started PHP-FPM \(installation.fullVersion) on \(sock)"))
    }

    public func stopPool(version: String) {
        lock.lock()
        let proc = processes.removeValue(forKey: version)
        lock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
        }
        try? FileManager.default.removeItem(atPath: socketPath(for: version))
        try? FileManager.default.removeItem(atPath: pidPath(for: version))
    }

    public func stopAllPools() {
        let active = Array(runningVersions())
        for version in active {
            stopPool(version: version)
        }
    }

    public func isPoolRunning(version: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return processes[version]?.isRunning == true
    }

    public func runningVersions() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(processes.compactMap { $0.value.isRunning ? $0.key : nil })
    }

    private func readPHPVersion(phpBinary: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: phpBinary)
        proc.arguments = ["-r", "echo PHP_VERSION;"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (output?.isEmpty == false) ? output : nil
        } catch {
            return nil
        }
    }

    public func extractMajorMinor(from fullVersion: String) -> String? {
        let parts = fullVersion.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        let minorDigits = parts[1].prefix { $0.isNumber }
        guard !minorDigits.isEmpty else { return nil }
        return "\(parts[0]).\(minorDigits)"
    }

    private func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let l = lhs.split(separator: ".").compactMap { Int($0) }
        let r = rhs.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(l.count, r.count) {
            let lv = i < l.count ? l[i] : 0
            let rv = i < r.count ? r[i] : 0
            if lv != rv {
                return lv < rv ? -1 : 1
            }
        }
        return 0
    }
}
