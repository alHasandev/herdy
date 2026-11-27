import Darwin
import Foundation

public enum ExposeError: LocalizedError {
    case cloudflaredMissing
    case tailscaleMissing
    case tailscaleNotRunning(String)
    case cloudflareTokenMissing

    public var errorDescription: String? {
        switch self {
        case .cloudflaredMissing:
            return "cloudflared is not installed. Click Install Cloudflare Tunnel or run `brew install cloudflared`."
        case .tailscaleMissing:
            return "Tailscale CLI is not installed. Install Tailscale from https://tailscale.com/download/mac."
        case .tailscaleNotRunning(let detail):
            return "Tailscale is not connected: \(detail)"
        case .cloudflareTokenMissing:
            return "Cloudflare Named Tunnel token is empty. Set it in Settings or use Cloudflare Quick Tunnel."
        }
    }
}

public final class ExposeManager {
    private struct ActiveProcess {
        let session: ExposeSession
        let bridgeRoute: ExposeBridgeRoute?
        let process: Process?
        let pipe: Pipe?
    }

    public let paths: HerdyPaths
    private var active: [String: ActiveProcess] = [:]
    private let lock = NSLock()
    private var nextBridgePort = 18400

    public var onSessionsChanged: (([ExposeSession]) -> Void)?
    public var onLog: ((LogEntry) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths()) {
        self.paths = paths
    }

    public func sessions() -> [ExposeSession] {
        lock.lock()
        defer { lock.unlock() }
        return active.values.map(\.session).sorted { $0.startedAt < $1.startedAt }
    }

    public func activeBridgeRoutes() -> [ExposeBridgeRoute] {
        lock.lock()
        defer { lock.unlock() }
        return active.values.compactMap(\.bridgeRoute)
    }

    public func findCloudflaredBinary() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/opt/homebrew/bin/cloudflared",
            "/usr/local/bin/cloudflared",
            "/usr/bin/cloudflared"
        ]
        for p in candidates where fm.isExecutableFile(atPath: p) {
            return p
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let p = (String(dir) as NSString).appendingPathComponent("cloudflared")
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    public func findTailscaleBinary() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        ]
        for p in candidates where fm.isExecutableFile(atPath: p) {
            return p
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let p = (String(dir) as NSString).appendingPathComponent("tailscale")
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    public func installCloudflared(onOutput: ((String) -> Void)? = nil) throws {
        if let existing = findCloudflaredBinary() {
            onOutput?("[SKIP] cloudflared is already installed at \(existing)")
            return
        }
        guard let brew = DependencyInstaller.findHomebrewBinary() else {
            throw DependencyInstallerError.homebrewMissing
        }
        let plan = InstallPlan(missingFormulas: ["cloudflared"], skippedNames: [], homebrewPath: brew)
        try DependencyInstaller.installMissing(plan: plan, onOutput: onOutput)
    }

    public func inspectTailscaleStatus() -> TailscaleStatus {
        guard let bin = findTailscaleBinary() else {
            return TailscaleStatus(installed: false, running: false, detail: "Tailscale CLI not found")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["status", "--json"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            if proc.terminationStatus == 0, !data.isEmpty {
                return Self.parseTailscaleStatusJSON(data)
            }
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Not running"
            return TailscaleStatus(installed: true, running: false, detail: errText.isEmpty ? "Tailscale is stopped" : errText)
        } catch {
            return TailscaleStatus(installed: true, running: false, detail: error.localizedDescription)
        }
    }

    public static func parseTailscaleStatusJSON(_ data: Data) -> TailscaleStatus {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return TailscaleStatus(installed: true, running: false, detail: "Invalid status JSON")
        }
        let backend = json["BackendState"] as? String ?? "Unknown"
        let isRunning = backend.lowercased() == "running"

        var dnsName: String?
        if let selfDict = json["Self"] as? [String: Any],
           let rawDns = selfDict["DNSName"] as? String {
            dnsName = rawDns.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }

        var tailnetName: String?
        if let tailnet = json["CurrentTailnet"] as? [String: Any] {
            tailnetName = tailnet["Name"] as? String
        }

        return TailscaleStatus(
            installed: true,
            running: isRunning,
            dnsName: dnsName,
            tailnetName: tailnetName,
            detail: isRunning ? "Connected (\(dnsName ?? tailnetName ?? "Tailnet"))" : "BackendState: \(backend)"
        )
    }

    private static let cloudflareURLRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"https://[a-zA-Z0-9-]+\.trycloudflare\.com"#)
    }()

    private static let ignoredCloudflareHosts: Set<String> = [
        "api.trycloudflare.com",
        "www.trycloudflare.com",
        "update.trycloudflare.com"
    ]

    public static func parseCloudflareURL(from text: String) -> String? {
        guard let regex = cloudflareURLRegex else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let candidate = String(text[swiftRange])
            if let host = URL(string: candidate)?.host?.lowercased(),
               ignoredCloudflareHosts.contains(host) {
                continue
            }
            return candidate
        }
        return nil
    }

    public static func cloudflareQuickArguments(configPath: String, bridgePort: Int) -> [String] {
        [
            "tunnel",
            "--config", configPath,
            "--no-autoupdate",
            "--url", "http://127.0.0.1:\(bridgePort)"
        ]
    }

    private func ensureCloudflaredQuickConfig() throws -> String {
        try paths.ensureDirectories()
        // Empty YAML object suppresses cloudflared's default ~/.cloudflared/config.yml lookup without empty-file warnings.
        try "{}\n".write(to: paths.cloudflaredQuickConfigPath, atomically: true, encoding: .utf8)
        return paths.cloudflaredQuickConfigPath.path
    }

    public func startExpose(
        site: DetectedSite,
        provider: ExposeProvider,
        config: HerdyConfig,
        caddyReload: @escaping ([ExposeBridgeRoute]) throws -> Void
    ) throws -> ExposeSession {
        let sessionID = "\(site.id)-\(provider.rawValue)-\(UUID().uuidString.prefix(6).lowercased())"

        switch provider {
        case .cloudflareQuick:
            guard let cfBin = findCloudflaredBinary() else {
                throw ExposeError.cloudflaredMissing
            }

            let quickConfigPath = try ensureCloudflaredQuickConfig()
            let bridgePort = allocateBridgePort()
            let bridge = ExposeBridgeRoute(id: sessionID, site: site, bridgePort: bridgePort)

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cfBin)
            proc.arguments = Self.cloudflareQuickArguments(configPath: quickConfigPath, bridgePort: bridgePort)

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            let initialSession = ExposeSession(
                id: sessionID,
                siteID: site.id,
                siteDomain: site.domain,
                provider: provider,
                publicURL: nil,
                state: .starting,
                bridgePort: bridgePort
            )

            lock.lock()
            active[sessionID] = ActiveProcess(session: initialSession, bridgeRoute: bridge, process: proc, pipe: pipe)
            let routes = active.values.compactMap(\.bridgeRoute)
            lock.unlock()

            do {
                try caddyReload(routes)

                pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                        handle.readabilityHandler = nil
                        return
                    }
                    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                        let msg = String(line)
                        self?.onLog?(LogEntry(source: "expose-\(site.id)", stream: .stdout, message: msg))
                        if let url = Self.parseCloudflareURL(from: msg) {
                            self?.updateSession(sessionID) { sess in
                                sess.publicURL = url
                            }
                        }
                    }
                }

                proc.terminationHandler = { [weak self] process in
                    pipe.fileHandleForReading.readabilityHandler = nil
                    guard let self else { return }
                    self.lock.lock()
                    let removed = self.active.removeValue(forKey: sessionID)
                    let remainingRoutes = self.active.values.compactMap(\.bridgeRoute)
                    self.lock.unlock()

                    guard let removed else { return }
                    if removed.bridgeRoute != nil {
                        try? caddyReload(remainingRoutes)
                    }
                    self.onLog?(LogEntry(source: "expose-\(site.id)", stream: .system, message: "Cloudflare tunnel exited (status \(process.terminationStatus))"))
                    self.notifySessionsChanged()
                }

                try proc.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                lock.lock()
                active.removeValue(forKey: sessionID)
                let rollbackRoutes = active.values.compactMap(\.bridgeRoute)
                lock.unlock()
                try? caddyReload(rollbackRoutes)
                throw error
            }

            var started = initialSession
            started.state = .running(pid: proc.processIdentifier)

            lock.lock()
            if active[sessionID] != nil {
                active[sessionID] = ActiveProcess(session: started, bridgeRoute: bridge, process: proc, pipe: pipe)
            }
            lock.unlock()

            onLog?(LogEntry(source: "expose-\(site.id)", stream: .system, message: "Started \(provider.displayName) for \(site.domain) -> 127.0.0.1:\(bridgePort)"))
            notifySessionsChanged()
            return started

        case .cloudflareNamed:
            guard let cfBin = findCloudflaredBinary() else {
                throw ExposeError.cloudflaredMissing
            }
            guard let token = config.cloudflareTunnelToken?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty else {
                throw ExposeError.cloudflareTokenMissing
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cfBin)
            proc.arguments = ["tunnel", "--no-autoupdate", "run", "--token", token]

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            let initialSession = ExposeSession(
                id: sessionID,
                siteID: site.id,
                siteDomain: site.domain,
                provider: provider,
                publicURL: nil,
                state: .starting
            )

            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                    handle.readabilityHandler = nil
                    return
                }
                for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                    let msg = String(line)
                    self?.onLog?(LogEntry(source: "expose-\(site.id)", stream: .stdout, message: msg))
                    if let url = Self.parseCloudflareURL(from: msg) {
                        self?.updateSession(sessionID) { sess in
                            sess.publicURL = url
                        }
                    }
                }
            }

            proc.terminationHandler = { [weak self] process in
                pipe.fileHandleForReading.readabilityHandler = nil
                guard let self else { return }
                self.lock.lock()
                let removed = self.active.removeValue(forKey: sessionID)
                self.lock.unlock()
                guard removed != nil else { return }
                self.onLog?(LogEntry(source: "expose-\(site.id)", stream: .system, message: "Cloudflare tunnel exited (status \(process.terminationStatus))"))
                self.notifySessionsChanged()
            }

            try proc.run()

            var started = initialSession
            started.state = .running(pid: proc.processIdentifier)

            lock.lock()
            active[sessionID] = ActiveProcess(session: started, bridgeRoute: nil, process: proc, pipe: pipe)
            lock.unlock()

            onLog?(LogEntry(source: "expose-\(site.id)", stream: .system, message: "Started \(provider.displayName) for \(site.domain)"))
            notifySessionsChanged()
            return started

        case .tailscaleServe, .tailscaleFunnel:
            guard let tsBin = findTailscaleBinary() else {
                throw ExposeError.tailscaleMissing
            }
            let status = inspectTailscaleStatus()
            guard status.running else {
                throw ExposeError.tailscaleNotRunning(status.detail)
            }

            let bridgePort = allocateBridgePort()
            let tsPort = allocateTailscalePort()
            let bridge = ExposeBridgeRoute(id: sessionID, site: site, bridgePort: bridgePort)

            let hostLabel = status.dnsName ?? "your-device.ts.net"
            let url = tsPort == 443 ? "https://\(hostLabel)" : "https://\(hostLabel):\(tsPort)"

            let session = ExposeSession(
                id: sessionID,
                siteID: site.id,
                siteDomain: site.domain,
                provider: provider,
                publicURL: url,
                state: .running(pid: 0),
                tailscalePort: tsPort,
                bridgePort: bridgePort
            )

            lock.lock()
            active[sessionID] = ActiveProcess(session: session, bridgeRoute: bridge, process: nil, pipe: nil)
            let routes = active.values.compactMap(\.bridgeRoute)
            lock.unlock()

            do {
                try caddyReload(routes)
                let subCmd = (provider == .tailscaleFunnel) ? "funnel" : "serve"
                try runTailscale(
                    binary: tsBin,
                    arguments: [subCmd, "--bg", "--https=\(tsPort)", "http://127.0.0.1:\(bridgePort)"]
                )
            } catch {
                lock.lock()
                active.removeValue(forKey: sessionID)
                let rollbackRoutes = active.values.compactMap(\.bridgeRoute)
                lock.unlock()
                try? caddyReload(rollbackRoutes)
                throw error
            }

            onLog?(LogEntry(source: "expose-\(site.id)", stream: .system, message: "Started \(provider.displayName) at \(url) -> 127.0.0.1:\(bridgePort)"))
            notifySessionsChanged()
            return session
        }
    }

    public func stopExpose(sessionID: String, caddyReload: ([ExposeBridgeRoute]) throws -> Void) {
        lock.lock()
        let entry = active.removeValue(forKey: sessionID)
        let remainingRoutes = active.values.compactMap(\.bridgeRoute)
        lock.unlock()

        guard let entry else { return }

        if let proc = entry.process {
            if proc.isRunning {
                proc.terminate()
                proc.waitUntilExit()
            }
            entry.pipe?.fileHandleForReading.readabilityHandler = nil
        }

        if entry.session.provider.isTailscale,
           let tsBin = findTailscaleBinary(),
           let tsPort = entry.session.tailscalePort {
            let subCmd = (entry.session.provider == .tailscaleFunnel) ? "funnel" : "serve"
            try? runTailscale(binary: tsBin, arguments: [subCmd, "--https=\(tsPort)", "off"])
        }

        if entry.bridgeRoute != nil {
            try? caddyReload(remainingRoutes)
        }

        onLog?(LogEntry(source: "expose-\(entry.session.siteID)", stream: .system, message: "Stopped \(entry.session.provider.displayName)"))
        notifySessionsChanged()
    }

    public func stopAll(caddyReload: ([ExposeBridgeRoute]) throws -> Void) {
        let ids = sessions().map(\.id)
        for id in ids {
            stopExpose(sessionID: id, caddyReload: caddyReload)
        }
    }

    private func updateSession(_ sessionID: String, mutate: (inout ExposeSession) -> Void) {
        lock.lock()
        if let item = active[sessionID] {
            var sess = item.session
            mutate(&sess)
            active[sessionID] = ActiveProcess(session: sess, bridgeRoute: item.bridgeRoute, process: item.process, pipe: item.pipe)
        }
        lock.unlock()
        notifySessionsChanged()
    }

    private func notifySessionsChanged() {
        let current = sessions()
        onSessionsChanged?(current)
    }

    private func allocateBridgePort() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let used = Set(active.values.compactMap(\.bridgeRoute?.bridgePort))
        var candidate = nextBridgePort
        for _ in 0..<200 {
            if !used.contains(candidate) && Self.isLoopbackPortAvailable(candidate) {
                nextBridgePort = candidate + 1
                return candidate
            }
            candidate += 1
        }
        while used.contains(candidate) {
            candidate += 1
        }
        nextBridgePort = candidate + 1
        return candidate
    }

    private static func isLoopbackPortAvailable(_ port: Int) -> Bool {
        guard port > 0 && port <= Int(UInt16.max) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    private func allocateTailscalePort() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let used = Set(active.values.compactMap(\.session.tailscalePort))
        for p in [443, 8443, 10000] where !used.contains(p) {
            return p
        }
        return 8443
    }

    private func runTailscale(binary: String, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if proc.terminationStatus != 0 {
            throw ExposeError.tailscaleNotRunning(out.isEmpty ? "tailscale exited with status \(proc.terminationStatus)" : out)
        }
    }
}
