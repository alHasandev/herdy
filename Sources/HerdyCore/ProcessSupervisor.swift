import Foundation
import Darwin

public final class ProcessSupervisor {
    static func launchEnvironment(site: DetectedSite, extraPathDirs: [String]) -> [String: String] {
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
        if site.nativeProfile != nil {
            env.removeValue(forKey: "DATABASE_URL")
        } else if site.isLocalPilot { env.removeValue(forKey: "DATABASE_URL") }
        env["HOST"] = "127.0.0.1"
        if let port = site.port {
            env["PORT"] = String(port)
        }
        for (k, v) in site.env {
            env[k] = v
        }
        if site.nativeProfile != nil {
            // User-supplied site variables must not redirect database administration.
            env["PATH"] = (NativeStack.pgDirs + orderedDirs + [basePath]).joined(separator: ":")
            env["PORT"] = site.port.map(String.init)
            for key in ["ZDOTDIR", "PGDATA", "PGSERVICE", "PGSERVICEFILE", "PGHOSTADDR", "PGOPTIONS"] {
                env.removeValue(forKey: key)
            }
        }
        if let port = site.port {
            env["HERDY_UPSTREAM_PORT"] = String(port)
        }
        env["HERDY_SITE_DOMAIN"] = site.domain
        if site.runtime == .vite || site.command?.hasPrefix("herdy:run ") == true,
           env["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"] == nil,
           site.domain.range(of: #"^[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?$"#, options: .regularExpression) != nil {
            env["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"] = site.domain
        }
        return env
    }

    private struct ManagedProcess {
        let process: Process
        let outPipe: Pipe
        let errPipe: Pipe
        let lease: FileHandle
        let record: SiteProcessRegistry.Record
    }

    private struct Listener: Equatable {
        let pid: Int32
        let startedSeconds: UInt64
        let startedMicroseconds: UInt64
    }

    private struct ProjectLocation {
        let rootPath: String
        let pilotServerPath: String?
    }

    private struct AttachedSite {
        let project: ProjectLocation
        let listeners: [Int: Listener]
        let lease: FileHandle
        let record: SiteProcessRegistry.Record
    }

    private struct WorkspaceManifest: Decodable {
        let workspaces: [String]
    }

    private var managed: [String: ManagedProcess] = [:]
    private var attached: [String: AttachedSite] = [:]
    private var nextAttachmentCheck = DispatchTime.now()
    private var observedStates: [String: ProcessState] = [:]
    private let registry: SiteProcessRegistry
    private let paths: HerdyPaths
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
        self.paths = paths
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
            var portFailure: (String, ProcessState)?
            if let apiPort = site.apiPort, apiPort == site.port {
                let message = "Web and API ports must be different. Both are set to \(apiPort)."
                portFailure = (message, .failed(message))
            } else {
                let ports = upstreamPorts(for: site)
                let conflictsByPort = upstreamConflicts(ports)
                if let conflict = ports.compactMap({ conflictsByPort[$0]?.first }).first {
                    let owner = conflict.pid.map { "\(conflict.processName) (PID \($0))" } ?? conflict.processName
                    let reason = "127.0.0.1:\(conflict.port) is already in use by \(owner)."
                    if attachmentPorts(for: site) != nil,
                       projectListeners(conflictsByPort, project: projectLocation(for: site)) != nil {
                        let message = "\(reason) This project's dev server is already running."
                        portFailure = (message, .attachablePortConflict(message))
                    } else {
                        let message = "\(reason) Stop that process before starting this site. For an older Herdy CLI session, press Ctrl+C in its terminal."
                        portFailure = (message, .failed(message))
                    }
                }
            }
            if let (message, state) = portFailure {
                try finish(record, lease: lease, state: state)
                onLog?(LogEntry(source: site.id, stream: .system, message: message))
                throw NSError(domain: "HerdySupervisor", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        if command == NativeProfile.command {
            do { proc.arguments = try NativeStack.arguments(site, paths: paths) }
            catch {
                try finish(record, lease: lease, state: .failed(error.localizedDescription))
                throw error
            }
        } else if command.hasPrefix("herdy:run ") {
            guard let toml = ProjectFiles(site.path).read("herdy.toml"),
                  let named = HerdyTomlParser.script(command, in: toml), named.apiPort == site.apiPort else {
                let message = "Missing or invalid script in herdy.toml. Refresh the site and check " + command
                try finish(record, lease: lease, state: .failed(message))
                throw NSError(domain: "HerdySupervisor", code: 4, userInfo: [NSLocalizedDescriptionKey: message])
            }
            var services = site.serviceCommands
            if let api = named.api, let port = named.apiPort {
                services.append("export PORT=\(port)\n" + api)
            }
            proc.arguments = ["-lc", ProjectServices.launch(command: named.web, services: services)]
        } else {
            proc.arguments = ["-lc", ProjectServices.launch(command: command, services: site.serviceCommands)]
        }
        proc.currentDirectoryURL = URL(fileURLWithPath: site.path, isDirectory: true)

        let env = Self.launchEnvironment(site: site, extraPathDirs: extraPathDirs)
        if site.varlockEnabled {
            let integration = Varlock(site: site, environment: env)
            if let issue = integration.issue {
                try finish(record, lease: lease, state: .failed(issue))
                throw NSError(domain: "HerdySupervisor", code: 5, userInfo: [NSLocalizedDescriptionKey: issue])
            }
            // run validates before spawning zsh, including all companion services.
            proc.executableURL = integration.executable
            proc.arguments = ["run", "--inject", "vars", "--redact-stdout", "--", "/bin/zsh"] + (proc.arguments ?? [])
            proc.standardInput = FileHandle.nullDevice
        }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        attachPipe(outPipe, siteId: site.id, stream: .stdout)
        let diagnostics = site.varlockEnabled ? VarlockStartupDiagnostics() : nil
        attachPipe(errPipe, siteId: site.id, stream: .stderr, diagnostics: diagnostics)

        proc.terminationHandler = { [weak self] process in
            let failure = process.terminationStatus == 0 ? nil : diagnostics?.failure()
            self?.processExited(process, siteID: site.id, failure: failure)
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

    public func attach(site: DetectedSite) throws {
        lock.lock()
        defer { lock.unlock() }
        let project = projectLocation(for: site)
        guard let ports = attachmentPorts(for: site), let port = site.port else {
            throw attachmentError()
        }
        guard let listeners = projectListeners(upstreamConflicts(ports), project: project),
              let upstream = listeners[port] else { throw attachmentError() }
        try registry.withLock {
            guard let lease = try registry.claim(site.id) else {
                throw NSError(domain: "HerdySupervisor", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "This site is already tracked by Herdy."
                ])
            }
            let record = SiteProcessRegistry.Record(
                siteID: site.id, generation: UUID(), state: .runningExternally(pid: upstream.pid)
            )
            try registry.write(record)
            attached[site.id] = AttachedSite(project: project, listeners: listeners, lease: lease, record: record)
        }
        let pids = Set(listeners.values.map(\.pid)).sorted().map(String.init).joined(separator: ", ")
        onLog?(LogEntry(source: site.id, stream: .system, message: "Attached to external dev server (PID: \(pids))"))
    }

    public func stop(siteId: String) throws {
        if try stopManagedIfOwned(siteId) { return }
        try requestStop(siteId, detachOnly: false)
    }

    public func detachSite(_ siteId: String) throws {
        try requestStop(siteId, detachOnly: true)
    }

    private func requestStop(_ siteId: String, detachOnly: Bool) throws {
        let generation = try registry.withLock { () -> UUID? in
            guard var record = try registry.read(siteId) else { return nil }
            switch try registry.state(for: record) {
            case .runningExternally:
                if record.stopRequested || record.externalStopRequested == true {
                    throw externalStopError("Another action is already in progress for this external dev server.")
                }
                record.stopRequested = detachOnly
                record.externalStopRequested = detachOnly ? nil : true
                record.externalStopError = nil
                try registry.write(record)
                return record.generation
            case .starting, .running:
                guard !detachOnly else { return nil }
                record.stopRequested = true
                try registry.write(record)
                return record.generation
            case .failed, .attachablePortConflict:
                guard !detachOnly else { return nil }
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
                if let message = record.externalStopError { throw externalStopError(message) }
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

    private func stopManagedIfOwned(_ siteId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard managed[siteId] != nil else { return false }
        try stopOwned(siteId)
        return true
    }

    @discardableResult
    public func stopIfOwned(_ siteId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if attached[siteId] != nil {
            try detach(siteId)
            return true
        }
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
        for siteID in Array(attached.keys) {
            try? detach(siteID)
        }
    }

    private func upstreamPorts(for site: DetectedSite) -> [Int] {
        [site.port, site.apiPort].compactMap { $0 }.filter { (1...65535).contains($0) }
    }

    private func attachmentPorts(for site: DetectedSite) -> [Int]? {
        let ports = upstreamPorts(for: site)
        guard site.runtime.usesReverseProxy, let port = site.port, site.apiPort != port,
              ports.count == (site.apiPort == nil ? 1 : 2) else { return nil }
        return ports
    }

    private func upstreamConflicts(_ ports: [Int]) -> [Int: [PortConflict]] {
        Dictionary(uniqueKeysWithValues: ports.map {
            ($0, Diagnostics.portConflicts(port: $0, ipv4Address: "127.0.0.1"))
        })
    }

    private func projectListeners(_ conflicts: [Int: [PortConflict]], project: ProjectLocation) -> [Int: Listener]? {
        var listeners: [Int: Listener] = [:]
        for (port, owners) in conflicts {
            guard owners.count == 1, let pid = owners.first?.pid,
                  let listener = projectListener(pid: pid, project: project) else { return nil }
            listeners[port] = listener
        }
        return listeners
    }

    private func projectListener(pid: Int32, project: ProjectLocation) -> Listener? {
        var pathInfo = proc_vnodepathinfo()
        let pathSize = Int32(MemoryLayout.size(ofValue: pathInfo))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &pathInfo, pathSize) == pathSize else { return nil }
        let cwd = withUnsafeBytes(of: &pathInfo.pvi_cdir.vip_path) { bytes in
            String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
        }
        guard let cwd, !cwd.isEmpty, belongsToProject(canonicalPath(cwd), project: project) else { return nil }

        return listenerIdentity(pid: pid)
    }

    private func listenerIdentity(pid: Int32) -> Listener? {
        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize,
              info.pbi_uid == geteuid() else { return nil }
        return Listener(pid: pid, startedSeconds: info.pbi_start_tvsec, startedMicroseconds: info.pbi_start_tvusec)
    }

    private func belongsToProject(_ cwd: String, project: ProjectLocation) -> Bool {
        let projectPath = project.rootPath
        if cwd == projectPath || cwd == project.pilotServerPath { return true }
        let prefix = projectPath == "/" ? "/" : projectPath + "/"
        let root = URL(fileURLWithPath: projectPath, isDirectory: true)
        guard cwd.hasPrefix(prefix),
              FileManager.default.fileExists(atPath: cwd + "/package.json"),
              let data = try? Data(contentsOf: root.appendingPathComponent("package.json")),
              let manifest = try? JSONDecoder().decode(WorkspaceManifest.self, from: data) else { return false }
        let relativePath = String(cwd.dropFirst(prefix.count))
        return manifest.workspaces.contains { fnmatch($0, relativePath, FNM_PATHNAME) == 0 }
    }

    private func projectLocation(for site: DetectedSite) -> ProjectLocation {
        let rootPath = canonicalPath(site.path)
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let pilotServerPath = site.nativeProfile.map { root.appendingPathComponent($0.server).path } ?? (site.isLocalPilot ? root.appendingPathComponent(ProjectServices.pilotServerDirectory).path : nil)
        return ProjectLocation(rootPath: rootPath, pilotServerPath: pilotServerPath)
    }

    private func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func attachmentError() -> NSError {
        NSError(domain: "HerdySupervisor", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Herdy could not verify that this project's dev server is listening on every configured upstream port."
        ])
    }

    private func detach(_ siteID: String) throws {
        guard let entry = attached.removeValue(forKey: siteID) else { return }
        try finish(entry.record, lease: entry.lease, state: .stopped)
        onLog?(LogEntry(source: siteID, stream: .system, message: "Detached from external dev server"))
    }

    private func stopExternal(_ siteID: String, entry: AttachedSite) throws {
        let ports = Array(entry.listeners.keys)
        let listeners = Set(entry.listeners.values.map(\.pid))
        guard !listeners.contains(getpid()),
              projectListeners(upstreamConflicts(ports), project: entry.project) == entry.listeners else {
            throw externalStopError("The external listeners changed. Verify the dev server with Take Over again before stopping it.")
        }
        for pid in listeners.sorted() {
            guard let listener = projectListener(pid: pid, project: entry.project),
                  entry.listeners.values.contains(listener) else { continue }
            if Darwin.kill(pid, SIGTERM) != 0, errno != ESRCH {
                throw externalStopError("Could not send SIGTERM to the external process (PID \(pid)).")
            }
        }

        let deadline = DispatchTime.now() + .seconds(2)
        repeat {
            let current = upstreamConflicts(ports)
            let stillListening = entry.listeners.contains { port, listener in
                current[port]?.contains { $0.pid == listener.pid } == true &&
                    listenerIdentity(pid: listener.pid) == listener
            }
            if !stillListening {
                let occupiedPorts = ports.filter { current[$0]?.isEmpty == false }.sorted()
                if occupiedPorts.isEmpty {
                    try finish(entry.record, lease: entry.lease, state: .stopped)
                } else {
                    let portList = occupiedPorts.map(String.init).joined(separator: ", ")
                    let message = "The original dev server released its ports, but another process is now listening on \(portList)."
                    let state: ProcessState = projectListeners(current, project: entry.project) != nil
                        ? .attachablePortConflict(message) : .failed(message)
                    try finish(entry.record, lease: entry.lease, state: state, externalStopError: message)
                }
                attached.removeValue(forKey: siteID)
                onLog?(LogEntry(source: siteID, stream: .system, message: "Stopped external dev server"))
                return
            }
            usleep(50_000)
        } while DispatchTime.now() < deadline
        throw externalStopError("The external dev server is still listening after SIGTERM.")
    }

    private func externalStopError(_ message: String) -> NSError {
        NSError(domain: "HerdySupervisor", code: 6, userInfo: [NSLocalizedDescriptionKey: message])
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

    private func processExited(_ process: Process, siteID: String, failure: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = managed[siteID], entry.process === process else { return }
        managed.removeValue(forKey: siteID)
        detachPipes(entry)

        let code = process.terminationStatus
        let state: ProcessState = code == 0 || process.terminationReason == .uncaughtSignal
            ? .stopped
            : .failed(failure ?? "Exited with status \(code)")
        do {
            try finish(entry.record, lease: entry.lease, state: state)
        } catch {
            onLog?(LogEntry(source: siteID, stream: .system, message: error.localizedDescription))
        }
        onLog?(LogEntry(source: siteID, stream: .system, message: "Process exited (status \(code))"))
    }

    private func finish(
        _ record: SiteProcessRegistry.Record, lease: FileHandle,
        state: ProcessState, externalStopError: String? = nil
    ) throws {
        try registry.withLock {
            defer { try? lease.close() }
            let current = try registry.read(record.siteID)
            var finished = record
            finished.state = current?.stopRequested == true ? .stopped : state
            finished.externalStopError = externalStopError ?? current?.externalStopError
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
            try (Array(managed.keys) + attached.keys).compactMap { siteID -> SiteProcessRegistry.Record? in
                guard let record = try registry.read(siteID),
                      record.stopRequested || record.externalStopRequested == true else { return nil }
                return record
            }
        }
        for record in requested ?? [] {
            if let entry = attached[record.siteID] {
                if record.externalStopRequested == true {
                    do {
                        try stopExternal(record.siteID, entry: entry)
                    } catch {
                        try? registry.withLock {
                            var failed = record
                            failed.externalStopRequested = nil
                            failed.externalStopError = error.localizedDescription
                            try registry.write(failed)
                        }
                    }
                } else {
                    try? detach(record.siteID)
                }
            } else {
                try? stopOwned(record.siteID)
            }
        }
        if !attached.isEmpty, DispatchTime.now() >= nextAttachmentCheck {
            nextAttachmentCheck = .now() + .seconds(1)
            let disconnected = attached.filter { _, entry in
                let current = upstreamConflicts(Array(entry.listeners.keys))
                return projectListeners(current, project: entry.project) != entry.listeners
            }
            for siteID in disconnected.keys {
                try? detach(siteID)
            }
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

    private func attachPipe(_ pipe: Pipe, siteId: String, stream: LogStream, diagnostics: VarlockStartupDiagnostics? = nil) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            diagnostics?.receive(data)
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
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
