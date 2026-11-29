import Foundation
import Darwin

public final class ProcessSupervisor {
    private struct ManagedProcess {
        let process: Process
        let outPipe: Pipe
        let errPipe: Pipe
        let lease: FileHandle
        let record: SiteProcessRegistry.Record
    }

    private var managed: [String: ManagedProcess] = [:]
    private var observedStates: [String: ProcessState] = [:]
    private let registry: SiteProcessRegistry
    private let lock = NSLock()
    private let pollTimer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "dev.herdy.site-processes"))

    private var stateCallback: ((String, ProcessState) -> Void)?
    public var onStateChange: ((String, ProcessState) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stateCallback
        }
        set {
            lock.lock()
            stateCallback = newValue
            lock.unlock()
        }
    }
    public var onLog: ((LogEntry) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths()) {
        registry = SiteProcessRegistry(paths: paths)
        pollTimer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        pollTimer.setEventHandler { [weak self] in self?.poll() }
        pollTimer.resume()
    }

    deinit {
        pollTimer.cancel()
        stopAll()
    }

    public func state(for siteId: String) -> ProcessState {
        (try? registry.withLock {
            guard let record = try registry.read(siteId) else { return .stopped }
            return try registry.state(for: record)
        }) ?? .stopped
    }

    public func allStates() -> [String: ProcessState] {
        (try? registry.withLock { try registry.allStates() }) ?? [:]
    }

    public func ownsProcess(for siteId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return managed[siteId] != nil
    }

    @discardableResult
    public func start(site: DetectedSite, extraPathDirs: [String] = []) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let claim = try registry.withLock { () -> (FileHandle, SiteProcessRegistry.Record)? in
            guard let lease = try registry.claim(site.id) else { return nil }
            let record = SiteProcessRegistry.Record(siteID: site.id, generation: UUID(), state: .starting)
            try registry.write(record)
            return (lease, record)
        }
        guard let (lease, record) = claim else { return false }

        guard let command = site.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = "No dev command configured for \(site.name)."
            try finish(record, lease: lease, state: .failed(msg))
            throw NSError(domain: "HerdySupervisor", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if site.runtime.usesReverseProxy {
            var portError: String?
            if let apiPort = site.apiPort, apiPort == site.port {
                portError = "Web and API ports must be different. Both are set to \(apiPort)."
            } else {
                for port in [site.port, site.apiPort].compactMap({ $0 }) where (1...65535).contains(port) {
                    guard let conflict = Diagnostics.checkPortConflict(port: port, ipv4Address: "127.0.0.1") else { continue }
                    let owner = conflict.pid.map { "\(conflict.processName) (PID \($0))" } ?? conflict.processName
                    portError = "127.0.0.1:\(port) is already in use by \(owner). "
                        + "Stop that process before starting this site. For an older Herdy CLI session, press Ctrl+C in its terminal."
                    break
                }
            }
            if let message = portError {
                try finish(record, lease: lease, state: .failed(message))
                onLog?(LogEntry(source: site.id, stream: .system, message: message))
                throw NSError(domain: "HerdySupervisor", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", command]
        proc.currentDirectoryURL = URL(fileURLWithPath: site.path, isDirectory: true)

        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var orderedDirs: [String] = []
        var seenDirs = Set<String>()
        for dir in extraPathDirs where !dir.isEmpty {
            if seenDirs.insert(dir).inserted {
                orderedDirs.append(dir)
            }
        }
        let defaultDirs = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "\(home)/.local/bin",
            "/usr/local/bin"
        ]
        for dir in defaultDirs where seenDirs.insert(dir).inserted {
            orderedDirs.append(dir)
        }
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = (orderedDirs + [basePath]).joined(separator: ":")
        env["HOST"] = "127.0.0.1"
        if let port = site.port {
            env["PORT"] = String(port)
        }
        for (k, v) in site.env {
            env[k] = v
        }
        if let port = site.port {
            env["HERDY_UPSTREAM_PORT"] = String(port)
        }
        env["HERDY_SITE_DOMAIN"] = site.domain
        if site.runtime == .vite,
           env["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"] == nil,
           site.domain.range(of: #"^[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?$"#, options: .regularExpression) != nil {
            env["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"] = site.domain
        }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        attachPipe(outPipe, siteId: site.id, stream: .stdout)
        attachPipe(errPipe, siteId: site.id, stream: .stderr)

        proc.terminationHandler = { [weak self] process in
            self?.processExited(process, siteID: site.id)
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try finish(record, lease: lease, state: .failed(error.localizedDescription))
            throw error
        }

        let entry = ManagedProcess(process: proc, outPipe: outPipe, errPipe: errPipe, lease: lease, record: record)
        managed[site.id] = entry
        do {
            try registry.withLock {
                var current = try registry.read(site.id) ?? record
                current.state = .running(pid: proc.processIdentifier)
                try registry.write(current)
            }
        } catch {
            try? stopOwned(site.id)
            throw error
        }

        onLog?(LogEntry(source: site.id, stream: .system, message: "Started `\(command)` (PID \(proc.processIdentifier))"))
        return true
    }

    public func stop(siteId: String) throws {
        if try stopIfOwned(siteId) { return }
        let generation = try registry.withLock { () -> UUID? in
            guard var record = try registry.read(siteId) else { return nil }
            switch try registry.state(for: record) {
            case .starting, .running:
                record.stopRequested = true
                try registry.write(record)
                return record.generation
            case .failed:
                record.state = .stopped
                try registry.write(record)
            case .stopped:
                break
            }
            return nil
        }
        guard let generation else { return }
        let deadline = DispatchTime.now() + .seconds(6)
        repeat {
            let pending = try registry.withLock {
                guard let record = try registry.read(siteId), record.generation == generation else { return false }
                let state = try registry.state(for: record)
                return state == .starting || state.isRunning
            }
            if !pending { return }
            usleep(50_000)
        } while DispatchTime.now() < deadline
        throw NSError(domain: "HerdySupervisor", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Timed out waiting for the Herdy instance running \(siteId) to stop."
        ])
    }

    @discardableResult
    public func stopIfOwned(_ siteId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard managed[siteId] != nil else { return false }
        try stopOwned(siteId)
        return true
    }

    public func stopAll() {
        lock.lock()
        defer { lock.unlock() }
        for siteID in Array(managed.keys) {
            try? stopOwned(siteID)
        }
    }

    private func stopOwned(_ siteID: String) throws {
        guard let entry = managed.removeValue(forKey: siteID) else { return }
        let proc = entry.process
        if proc.isRunning {
            let rootPid = proc.processIdentifier
            let ownsGroup = getpgid(rootPid) == rootPid
            let descendants = ownsGroup ? [] : Array(collectDescendants(of: rootPid).reversed())

            if ownsGroup {
                Darwin.kill(-rootPid, SIGTERM)
            } else {
                for pid in descendants { Darwin.kill(pid, SIGTERM) }
                proc.terminate()
            }

            let deadline = DispatchTime.now() + .seconds(2)
            while DispatchTime.now() < deadline {
                let groupAlive = ownsGroup && Darwin.kill(-rootPid, 0) == 0
                let childrenAlive = descendants.contains { Darwin.kill($0, 0) == 0 }
                if !proc.isRunning && !groupAlive && !childrenAlive { break }
                usleep(50_000)
            }

            if ownsGroup {
                if Darwin.kill(-rootPid, 0) == 0 { Darwin.kill(-rootPid, SIGKILL) }
            } else {
                for pid in descendants where Darwin.kill(pid, 0) == 0 { Darwin.kill(pid, SIGKILL) }
                if proc.isRunning { Darwin.kill(rootPid, SIGKILL) }
            }
            let killDeadline = DispatchTime.now() + .seconds(1)
            while proc.isRunning && DispatchTime.now() < killDeadline {
                usleep(20_000)
            }
        }

        detachPipes(entry)
        try finish(entry.record, lease: entry.lease, state: .stopped)
        onLog?(LogEntry(source: siteID, stream: .system, message: "Stopped process"))
    }

    private func processExited(_ process: Process, siteID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = managed[siteID], entry.process === process else { return }
        managed.removeValue(forKey: siteID)
        detachPipes(entry)

        let code = process.terminationStatus
        let state: ProcessState = code == 0 || process.terminationReason == .uncaughtSignal
            ? .stopped
            : .failed("Exited with status \(code)")
        do {
            try finish(entry.record, lease: entry.lease, state: state)
        } catch {
            onLog?(LogEntry(source: siteID, stream: .system, message: error.localizedDescription))
        }
        onLog?(LogEntry(source: siteID, stream: .system, message: "Process exited (status \(code))"))
    }

    private func finish(_ record: SiteProcessRegistry.Record, lease: FileHandle, state: ProcessState) throws {
        try registry.withLock {
            defer { try? lease.close() }
            let requested = try registry.read(record.siteID)?.stopRequested == true
            var finished = record
            finished.state = requested ? .stopped : state
            try registry.write(finished)
        }
    }

    private func detachPipes(_ entry: ManagedProcess) {
        entry.outPipe.fileHandleForReading.readabilityHandler = nil
        entry.errPipe.fileHandleForReading.readabilityHandler = nil
    }

    private func poll() {
        lock.lock()
        let requested = try? registry.withLock {
            try managed.keys.filter { try registry.read($0)?.stopRequested == true }
        }
        for siteID in requested ?? [] {
            try? stopOwned(siteID)
        }
        let current = allStates()
        let previous = observedStates
        let callback = stateCallback
        observedStates = current
        lock.unlock()

        for siteID in Set(current.keys).union(previous.keys) {
            let state = current[siteID] ?? .stopped
            if previous[siteID] != state { callback?(siteID, state) }
        }
    }

    private func attachPipe(_ pipe: Pipe, siteId: String, stream: LogStream) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                handle.readabilityHandler = nil
                return
            }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                self?.onLog?(LogEntry(source: siteId, stream: stream, message: String(line)))
            }
        }
    }

    private func collectDescendants(of parentPid: Int32) -> [Int32] {
        var result: [Int32] = []
        var queue: [Int32] = [parentPid]
        var visited = Set<Int32>([parentPid])

        while !queue.isEmpty {
            let current = queue.removeFirst()
            for child in directChildren(of: current) where visited.insert(child).inserted {
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    private func directChildren(of pid: Int32) -> [Int32] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            return output
                .split(whereSeparator: { $0.isNewline || $0.isWhitespace })
                .compactMap { Int32($0) }
        } catch {
            return []
        }
    }
}
