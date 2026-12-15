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
        var session: ExposeSession
        let bridge: ExposeBridge?
        let process: Process?
        let pipe: Pipe?
    }

    public let paths: HerdyPaths
    private var active: [String: ActiveProcess] = [:]
    private let lock = NSLock()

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

    func startExpose(
        site: DetectedSite,
        provider: ExposeProvider,
        config: HerdyConfig,
        startBridge: () throws -> ExposeBridge
    ) throws -> ExposeSession {
        guard !site.isLocalPilot else {
            throw NSError(domain: "HerdyExpose", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Ruang SKD pilot accounts are restricted to localhost."
            ])
        }
        let sessionID = "\(site.id)-\(provider.rawValue)-\(UUID().uuidString.prefix(6).lowercased())"

        switch provider {
        case .cloudflareQuick, .cloudflareNamed:
            guard let binary = findCloudflaredBinary() else {
                throw ExposeError.cloudflaredMissing
            }

            let bridge: ExposeBridge?
            let arguments: [String]
            if provider == .cloudflareQuick {
                let configPath = try ensureCloudflaredQuickConfig()
                let localBridge = try startBridge()
                bridge = localBridge
                arguments = Self.cloudflareQuickArguments(configPath: configPath, bridgePort: localBridge.port)
            } else {
                guard let token = config.cloudflareTunnelToken?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !token.isEmpty else {
                    throw ExposeError.cloudflareTokenMissing
                }
                bridge = nil
                arguments = ["tunnel", "--no-autoupdate", "run", "--token", token]
            }
            let session = ExposeSession(
                id: sessionID,
                siteID: site.id,
                siteDomain: site.domain,
                provider: provider,
                publicURL: nil,
                state: .starting,
                bridgePort: bridge?.port
            )
            return try launchCloudflared(binary: binary, arguments: arguments, session: session, bridge: bridge)

        case .tailscaleServe, .tailscaleFunnel:
            guard let binary = findTailscaleBinary() else {
                throw ExposeError.tailscaleMissing
            }
            let status = inspectTailscaleStatus()
            guard status.running, let hostname = status.dnsName else {
                throw ExposeError.tailscaleNotRunning(status.running ? "MagicDNS hostname is unavailable." : status.detail)
            }

            let bridge = try startBridge()
            let tailscalePort = try withTailscaleConfigLock {
                let current = try readTailscaleConfig(binary: binary)
                let used = current.usedPorts
                guard let port = [443, 8443, 10000].first(where: { !used.contains($0) }) else {
                    throw ExposeError.tailscaleNotRunning("All sharing ports (443, 8443, 10000) are in use.")
                }
                let command = provider == .tailscaleFunnel ? "funnel" : "serve"
                try runTailscale(binary: binary, arguments: [command, "--bg", "--https=\(port)", "http://127.0.0.1:\(bridge.port)"])
                return port
            }
            let url = tailscalePort == 443 ? "https://\(hostname)" : "https://\(hostname):\(tailscalePort)"
            let session = ExposeSession(
                id: sessionID,
                siteID: site.id,
                siteDomain: site.domain,
                provider: provider,
                publicURL: url,
                state: .running(pid: 0),
                tailscalePort: tailscalePort,
                bridgePort: bridge.port
            )
            lock.lock()
            active[sessionID] = ActiveProcess(session: session, bridge: bridge, process: nil, pipe: nil)
            lock.unlock()
            watchBridge(bridge, sessionID: session.id)
            onLog?(LogEntry(source: "expose-\(site.id)", stream: .system, message: "Started \(provider.displayName) at \(url) -> 127.0.0.1:\(bridge.port)"))
            notifySessionsChanged()
            return session
        }
    }

    func launchCloudflared(
        binary: String,
        arguments: [String],
        session: ExposeSession,
        bridge: ExposeBridge?
    ) throws -> ExposeSession {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let message = String(line)
                self?.onLog?(LogEntry(source: "expose-\(session.siteID)", stream: .stdout, message: message))
                if let url = Self.parseCloudflareURL(from: message) {
                    self?.setCloudflareURL(url, sessionID: session.id)
                }
            }
        }

        process.terminationHandler = { [weak self] process in
            pipe.fileHandleForReading.readabilityHandler = nil
            guard let self, let removed = self.removeSession(session.id) else { return }
            self.onLog?(LogEntry(source: "expose-\(removed.session.siteID)", stream: .system, message: "Cloudflare tunnel exited (status \(process.terminationStatus))"))
            self.notifySessionsChanged()
        }

        // Publish the running session before either process callback can change it.
        lock.lock()
        var started = session
        do {
            try process.run()
            started.state = .running(pid: process.processIdentifier)
            active[session.id] = ActiveProcess(session: started, bridge: bridge, process: process, pipe: pipe)
            lock.unlock()
        } catch {
            lock.unlock()
            pipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }

        if let bridge {
            watchBridge(bridge, sessionID: session.id)
        }
        onLog?(LogEntry(source: "expose-\(session.siteID)", stream: .system, message: "Started \(session.provider.displayName) for \(session.siteDomain)"))
        notifySessionsChanged()
        return started
    }

    private func watchBridge(_ bridge: ExposeBridge, sessionID: String) {
        bridge.watchForExit { [weak self] in
            self?.stopExpose(sessionID: sessionID)
        }
    }

    public func stopExpose(sessionID: String) {
        guard let entry = removeSession(sessionID) else { return }
        if let process = entry.process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        entry.pipe?.fileHandleForReading.readabilityHandler = nil

        if entry.session.provider.isTailscale,
           let binary = findTailscaleBinary(),
           let port = entry.session.tailscalePort,
           let bridge = entry.bridge {
            do {
                try withTailscaleConfigLock {
                    let current = try readTailscaleConfig(binary: binary)
                    guard current.proxies(on: port, to: bridge.port) else { return }
                    let command = entry.session.provider == .tailscaleFunnel ? "funnel" : "serve"
                    try runTailscale(binary: binary, arguments: [command, "--https=\(port)", "off"])
                }
            } catch {
                onLog?(LogEntry(source: "expose-\(entry.session.siteID)", stream: .stderr, message: error.localizedDescription))
            }
        }
        onLog?(LogEntry(source: "expose-\(entry.session.siteID)", stream: .system, message: "Stopped \(entry.session.provider.displayName)"))
        notifySessionsChanged()
    }

    public func stopAll() {
        for session in sessions() {
            stopExpose(sessionID: session.id)
        }
    }

    private func removeSession(_ id: String) -> ActiveProcess? {
        lock.lock()
        defer { lock.unlock() }
        return active.removeValue(forKey: id)
    }

    private func setCloudflareURL(_ url: String, sessionID: String) {
        lock.lock()
        let exists = active[sessionID] != nil
        active[sessionID]?.session.publicURL = url
        lock.unlock()
        if exists {
            notifySessionsChanged()
        }
    }

    private func notifySessionsChanged() {
        onSessionsChanged?(sessions())
    }

    struct TailscaleServeConfig: Decodable {
        struct WebServer: Decodable {
            struct Handler: Decodable {
                let Proxy: String?
            }

            let Handlers: [String: Handler]?
        }

        struct PortHandler: Decodable {}

        let TCP: [String: PortHandler]?
        let Web: [String: WebServer]?
        let Foreground: [String: TailscaleServeConfig]?

        var usedPorts: Set<Int> {
            var ports = Set(TCP?.keys.compactMap(Int.init) ?? [])
            for config in (Foreground ?? [:]).values {
                ports.formUnion(config.usedPorts)
            }
            return ports
        }

        func proxies(on port: Int, to bridgePort: Int) -> Bool {
            Web?.contains { host, server in
                host.hasSuffix(":\(port)") && server.Handlers?["/"]?.Proxy == "http://127.0.0.1:\(bridgePort)"
            } == true
        }
    }

    private func withTailscaleConfigLock<T>(_ operation: () throws -> T) throws -> T {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("herdy-tailscale.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw ExposeError.tailscaleNotRunning("Could not open the Tailscale sharing lock.")
        }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw ExposeError.tailscaleNotRunning("Could not lock the Tailscale sharing configuration.")
        }
        return try operation()
    }

    private func readTailscaleConfig(binary: String) throws -> TailscaleServeConfig {
        let output = try runTailscale(binary: binary, arguments: ["serve", "status", "--json"])
        do {
            return try JSONDecoder().decode(TailscaleServeConfig?.self, from: output)
                ?? TailscaleServeConfig(TCP: nil, Web: nil, Foreground: nil)
        } catch {
            throw ExposeError.tailscaleNotRunning("Could not read Tailscale sharing status: \(error.localizedDescription)")
        }
    }

    @discardableResult
    private func runTailscale(binary: String, arguments: [String]) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if proc.terminationStatus != 0 {
            throw ExposeError.tailscaleNotRunning(out.isEmpty ? "tailscale exited with status \(proc.terminationStatus)" : out)
        }
        return data
    }
}
