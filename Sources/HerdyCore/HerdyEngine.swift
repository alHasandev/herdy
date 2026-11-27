import Foundation

public final class HerdyEngine {
    public let paths: HerdyPaths
    public let configStore: ConfigStore
    public let phpManager: PHPManager
    public let caddyManager: CaddyManager
    public let dnsServer: EmbeddedDNSServer
    public let supervisor: ProcessSupervisor

    private var directoryWatchers: [DispatchSourceFileSystemObject] = []
    private let logLock = NSLock()
    private var logBuffer: [LogEntry] = []
    private let maxLogs = 800

    public private(set) var config: HerdyConfig
    public private(set) var phpInstallations: [PHPInstallation] = []
    public private(set) var sites: [DetectedSite] = []

    public var onSitesChanged: (([DetectedSite]) -> Void)?
    public var onLogAppended: ((LogEntry) -> Void)?
    public var onServiceStateChanged: (() -> Void)?
    public var onSiteProcessStateChanged: ((String, ProcessState) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths()) throws {
        self.paths = paths
        self.configStore = ConfigStore(paths: paths)
        self.phpManager = PHPManager(paths: paths)
        self.caddyManager = CaddyManager(paths: paths)
        self.dnsServer = EmbeddedDNSServer()
        self.supervisor = ProcessSupervisor()

        try paths.ensureDirectories()
        self.config = try configStore.load()

        wireCallbacks()
        refresh()
    }

    private func wireCallbacks() {
        let logSink: (LogEntry) -> Void = { [weak self] entry in
            self?.appendLog(entry)
        }
        phpManager.onLog = logSink
        caddyManager.onLog = logSink
        dnsServer.onLog = logSink
        supervisor.onLog = logSink

        caddyManager.onStateChange = { [weak self] _ in
            self?.onServiceStateChanged?()
        }
        dnsServer.onStateChange = { [weak self] _ in
            self?.onServiceStateChanged?()
        }
        supervisor.onStateChange = { [weak self] siteId, state in
            self?.onSiteProcessStateChanged?(siteId, state)
        }
    }

    public func logs() -> [LogEntry] {
        logLock.lock()
        defer { logLock.unlock() }
        return logBuffer
    }

    public func clearLogs() {
        logLock.lock()
        logBuffer.removeAll()
        logLock.unlock()
    }

    private func appendLog(_ entry: LogEntry) {
        logLock.lock()
        logBuffer.append(entry)
        if logBuffer.count > maxLogs {
            logBuffer.removeFirst(logBuffer.count - maxLogs)
        }
        logLock.unlock()
        onLogAppended?(entry)
    }

    public func refresh() {
        if let reloaded = try? configStore.load() {
            config = reloaded
        }
        phpInstallations = phpManager.discoverInstallations()
        sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phpInstallations)
        rebuildDirectoryWatchers()
        onSitesChanged?(sites)
    }

    public func reloadProxyAndPHP() throws {
        refresh()
        let neededPHPs = Set(sites.compactMap { $0.runtime.usesPHPFPM ? $0.phpVersion : nil })
        if caddyManager.isRunning || !phpManager.runningVersions().isEmpty {
            try phpManager.ensurePools(for: neededPHPs, installations: phpInstallations)
        }
        if caddyManager.isRunning {
            try caddyManager.reload(config: config, sites: sites, phpManager: phpManager)
        }
    }

    public func startCoreServices() throws {
        refresh()

        if !dnsServer.isRunning {
            try dnsServer.start(port: config.dnsPort, tld: config.tld)
        }

        let neededPHPs = Set(sites.compactMap { $0.runtime.usesPHPFPM ? $0.phpVersion : nil })
        try phpManager.ensurePools(for: neededPHPs, installations: phpInstallations)

        try caddyManager.start(config: config, sites: sites, phpManager: phpManager)

        for site in sites where site.autoStart && site.runtime.usesReverseProxy {
            if !supervisor.state(for: site.id).isRunning {
                try? supervisor.start(site: site)
            }
        }
        onServiceStateChanged?()
    }

    public func stopCoreServices() {
        supervisor.stopAll()
        caddyManager.stop()
        phpManager.stopAllPools()
        dnsServer.stop()
        onServiceStateChanged?()
    }

    public func startSite(_ siteId: String) throws {
        guard let site = sites.first(where: { $0.id == siteId }) else {
            return
        }
        try supervisor.start(site: site)
    }

    public func stopSite(_ siteId: String) {
        supervisor.stop(siteId: siteId)
    }

    public func restartSite(_ siteId: String) throws {
        stopSite(siteId)
        try startSite(siteId)
    }

    public func park(path: String) throws {
        config = try configStore.park(path: path)
        try reloadProxyAndPHP()
    }

    public func unpark(path: String) throws {
        config = try configStore.unpark(path: path)
        try reloadProxyAndPHP()
    }

    public func link(name: String, path: String) throws {
        config = try configStore.link(name: name, path: path)
        try reloadProxyAndPHP()
    }

    public func unlink(name: String) throws {
        config = try configStore.unlink(name: name)
        try reloadProxyAndPHP()
    }

    public func updateSiteOverride(siteName: String, mutate: (inout SiteOverride) -> Void) throws {
        config = try configStore.setSiteOverride(siteName: siteName, mutate: mutate)
        try reloadProxyAndPHP()
    }

    public func updateConfig(_ mutate: (inout HerdyConfig) -> Void) throws {
        let wasCaddyRunning = caddyManager.isRunning
        let wasDnsRunning = dnsServer.isRunning
        let oldDnsPort = config.dnsPort
        let oldTld = config.tld
        let oldHttp = config.httpPort
        let oldHttps = config.httpsPort

        config = try configStore.update(mutate)
        refresh()

        if wasDnsRunning && (oldDnsPort != config.dnsPort || oldTld != config.tld) {
            dnsServer.stop()
            try? dnsServer.start(port: config.dnsPort, tld: config.tld)
        }
        if wasCaddyRunning {
            if oldHttp != config.httpPort || oldHttps != config.httpsPort {
                caddyManager.stop()
                try caddyManager.start(config: config, sites: sites, phpManager: phpManager)
            } else {
                try caddyManager.reload(config: config, sites: sites, phpManager: phpManager)
            }
        }
        onServiceStateChanged?()
    }

    public func runDiagnostics() -> EnvironmentDiagnostics {
        Diagnostics.diagnose(
            config: config,
            caddyManager: caddyManager,
            phpManager: phpManager,
            ignoreManagedCaddy: caddyManager.isRunning
        )
    }

    public func shutdown() {
        for watcher in directoryWatchers {
            watcher.cancel()
        }
        directoryWatchers.removeAll()
        stopCoreServices()
    }

    private func rebuildDirectoryWatchers() {
        for watcher in directoryWatchers {
            watcher.cancel()
        }
        directoryWatchers.removeAll()

        for parked in config.parkedPaths {
            let expanded = NSString(string: parked).expandingTildeInPath
            let fd = open(expanded, O_EVTONLY)
            guard fd >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                try? self?.reloadProxyAndPHP()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            directoryWatchers.append(source)
        }
    }
}
