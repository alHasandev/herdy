import Foundation
import Darwin

public final class ProcessSupervisor {
    private struct ManagedProcess {
        let process: Process
        let outPipe: Pipe
        let errPipe: Pipe
    }

    private var managed: [String: ManagedProcess] = [:]
    private var states: [String: ProcessState] = [:]
    private let lock = NSLock()

    public var onStateChange: ((String, ProcessState) -> Void)?
    public var onLog: ((LogEntry) -> Void)?

    public init() {}

    public func state(for siteId: String) -> ProcessState {
        lock.lock()
        defer { lock.unlock() }
        return states[siteId] ?? .stopped
    }

    public func allStates() -> [String: ProcessState] {
        lock.lock()
        defer { lock.unlock() }
        return states
    }

    public func start(site: DetectedSite, extraPathDirs: [String] = []) throws {
        guard let command = site.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = "No dev command configured for \(site.name)."
            updateState(site.id, .failed(msg))
            throw NSError(domain: "HerdySupervisor", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if state(for: site.id).isRunning {
            return
        }

        updateState(site.id, .starting)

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
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            self.lock.lock()
            let stillTracked = self.managed[site.id]?.process === process
            if stillTracked {
                self.managed.removeValue(forKey: site.id)
            }
            self.lock.unlock()

            let code = process.terminationStatus
            if code == 0 || process.terminationReason == .uncaughtSignal {
                self.updateState(site.id, .stopped)
            } else {
                self.updateState(site.id, .failed("Exited with status \(code)"))
            }
            self.onLog?(LogEntry(source: site.id, stream: .system, message: "Process exited (status \(code))"))
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            updateState(site.id, .failed(error.localizedDescription))
            throw error
        }

        lock.lock()
        managed[site.id] = ManagedProcess(process: proc, outPipe: outPipe, errPipe: errPipe)
        lock.unlock()

        updateState(site.id, .running(pid: proc.processIdentifier))
        onLog?(LogEntry(source: site.id, stream: .system, message: "Started `\(command)` (PID \(proc.processIdentifier))"))
    }

    public func stop(siteId: String) {
        lock.lock()
        let entry = managed.removeValue(forKey: siteId)
        lock.unlock()

        guard let entry else {
            updateState(siteId, .stopped)
            return
        }

        let proc = entry.process
        if proc.isRunning {
            let rootPid = proc.processIdentifier
            let descendants = collectDescendants(of: rootPid)

            for pid in descendants.reversed() {
                Darwin.kill(pid, SIGTERM)
            }
            proc.terminate()

            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                usleep(50_000)
            }

            if proc.isRunning {
                for pid in descendants.reversed() {
                    Darwin.kill(pid, SIGKILL)
                }
                Darwin.kill(rootPid, SIGKILL)
            }
        }

        entry.outPipe.fileHandleForReading.readabilityHandler = nil
        entry.errPipe.fileHandleForReading.readabilityHandler = nil
        updateState(siteId, .stopped)
        onLog?(LogEntry(source: siteId, stream: .system, message: "Stopped process"))
    }

    public func stopAll() {
        lock.lock()
        let ids = Array(managed.keys)
        lock.unlock()
        for id in ids {
            stop(siteId: id)
        }
    }

    private func updateState(_ siteId: String, _ newState: ProcessState) {
        lock.lock()
        states[siteId] = newState
        lock.unlock()
        onStateChange?(siteId, newState)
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
