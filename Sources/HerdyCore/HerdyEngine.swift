import Foundation

public final class HerdyEngine {
    public let paths: HerdyPaths
    public let configStore: ConfigStore
    public let phpManager: PHPManager
    public let runtimeManager: RuntimeManager
    public let caddyManager: CaddyManager
    public let dnsServer: EmbeddedDNSServer
    public let supervisor: ProcessSupervisor
    public let serviceManager: ManagedServiceManager
    public let logWatcher: LogFileWatcher
    public let exposeManager: ExposeManager
    public let colimaManager: ColimaManager
    public let dockerManager: DockerManager

    private var directoryWatchers: [DispatchSourceFileSystemObject] = []
    private let logLock = NSLock()
    private var logBuffer: [LogEntry] = []
    private let maxLogs = 1200

    public private(set) var config: HerdyConfig
    public private(set) var phpInstallations: [PHPInstallation] = []
    public private(set) var runtimeInstallations: [ManagedRuntimeKind: [RuntimeInstallation]] = [:]
    public private(set) var sites: [DetectedSite] = []
    public private(set) var discoveredLogFiles: [DiscoveredLogFile] = []

    public var onSitesChanged: (([DetectedSite]) -> Void)?
    public var onLogAppended: ((LogEntry) -> Void)?
    public var onServiceStateChanged: (() -> Void)?
    public var onSiteProcessStateChanged: ((String, ProcessState) -> Void)?
    public var onManagedServiceStateChanged: ((String, ProcessState) -> Void)?
    public var onExposeSessionsChanged: (([ExposeSession]) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths()) throws {
        self.paths = paths
        self.configStore = ConfigStore(paths: paths)
        self.phpManager = PHPManager(paths: paths)
        self.runtimeManager = RuntimeManager(paths: paths, phpManager: self.phpManager)
        self.caddyManager = CaddyManager(paths: paths)
        self.dnsServer = EmbeddedDNSServer()
        self.supervisor = ProcessSupervisor(paths: paths)
        self.serviceManager = ManagedServiceManager(paths: paths)
        self.logWatcher = LogFileWatcher()
        self.exposeManager = ExposeManager(paths: paths)
        let colima = ColimaManager()
        self.colimaManager = colima
        self.dockerManager = DockerManager(colimaManager: colima)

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
        runtimeManager.onLog = logSink
        caddyManager.onLog = logSink
        dnsServer.onLog = logSink
        supervisor.onLog = logSink
        serviceManager.onLog = logSink
        exposeManager.onLog = logSink
        colimaManager.onLog = logSink
        dockerManager.onLog = logSink

        caddyManager.onStateChange = { [weak self] _ in
            self?.onServiceStateChanged?()
        }
        dnsServer.onStateChange = { [weak self] _ in
            self?.onServiceStateChanged?()
        }
        supervisor.onStateChange = { [weak self] siteId, state in
            self?.onSiteProcessStateChanged?(siteId, state)
        }
        serviceManager.onStateChange = { [weak self] serviceId, state in
            self?.onManagedServiceStateChanged?(serviceId, state)
        }
        exposeManager.onSessionsChanged = { [weak self] sessions in
            self?.onExposeSessionsChanged?(sessions)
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
        runtimeInstallations[.php] = runtimeManager.phpInstallationsAsRuntimes(phpInstallations)
        sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phpInstallations)
        refreshLogFiles()
        rebuildDirectoryWatchers()
        onSitesChanged?(sites)
    }

    public func refreshLogFiles() {
        discoveredLogFiles = LogFileWatcher.discoverLogFiles(sites: sites, paths: paths)
    }

    public func refreshRuntimes() {
        phpInstallations = phpManager.discoverInstallations()
        runtimeInstallations = runtimeManager.discoverAll(phpInstallations: phpInstallations)
    }

    public func reconcileAfterRuntimeUninstall(
        kind: ManagedRuntimeKind,
        removedInstallation: RuntimeInstallation
    ) {
        refreshRuntimes()
        if RuntimeManager.shouldClearGlobalVersion(
            configured: config.globalRuntimeVersion(for: kind),
            removed: removedInstallation,
            remaining: runtimeInstallations[kind] ?? []
        ) {
            try? updateConfig { $0.setGlobalRuntimeVersion(nil, for: kind) }
        }
        if kind == .php {
            try? reloadProxyAndPHP()
        } else {
            refresh()
        }
    }

    public func preferredRuntimeBinDirs(for site: DetectedSite) -> [String] {
        if runtimeInstallations[.node] == nil {
            runtimeInstallations[.node] = runtimeManager.discoverInstallations(for: .node)
        }
        if runtimeInstallations[.bun] == nil {
            runtimeInstallations[.bun] = runtimeManager.discoverInstallations(for: .bun)
        }
        if runtimeInstallations[.python] == nil {
            runtimeInstallations[.python] = runtimeManager.discoverInstallations(for: .python)
        }

        let nodeBinDir = RuntimeManager.resolvePreferredInstallation(
            for: .node,
            config: config,
            installations: runtimeInstallations[.node] ?? []
        )?.binDir
        let bunBinDir = RuntimeManager.resolvePreferredInstallation(
            for: .bun,
            config: config,
            installations: runtimeInstallations[.bun] ?? []
        )?.binDir
        let pythonBinDir = RuntimeManager.resolvePreferredInstallation(
            for: .python,
            config: config,
            installations: runtimeInstallations[.python] ?? []
        )?.binDir

        if site.runtime == .laravelRust {
            return [nodeBinDir].compactMap { $0 }
        }

        switch site.runtime.category {
        case .javascript:
            if site.usesBun {
                return [bunBinDir, nodeBinDir].compactMap { $0 }
            } else {
                return [nodeBinDir, bunBinDir].compactMap { $0 }
            }
        case .python:
            return [pythonBinDir].compactMap { $0 }
        default:
            return []
        }
    }

    public func reloadProxyAndPHP() throws {
        refresh()
        let neededPHPs = Set(sites.compactMap { $0.runtime.usesPHPFPM ? $0.phpVersion : nil })
        if caddyManager.isRunning || !phpManager.runningVersions().isEmpty {
            try phpManager.ensurePools(for: neededPHPs, installations: phpInstallations)
        }
        if caddyManager.isRunning {
            try caddyManager.reload(
                config: config,
                sites: sites,
                phpManager: phpManager
            )
        }
    }

    // Only a user preference can run a project on app launch. A newly parked
    // repository's herdy.toml must not opt itself into unattended execution.
    public var launchSiteIDs: Set<String> {
        Set(sites.filter {
            $0.runtime.usesReverseProxy && $0.autoStart && config.siteOverrides[$0.id]?.autoStart == true
        }.map(\.id))
    }

    public func startCoreServices(onLaunch: Bool = false) throws {
        refresh()
        let launchIDs = onLaunch ? launchSiteIDs : nil
        if launchIDs?.isEmpty == true { return }

        if !dnsServer.isRunning {
            try dnsServer.start(port: config.dnsPort, tld: config.tld)
        }

        let neededPHPs = Set(sites.compactMap { $0.runtime.usesPHPFPM ? $0.phpVersion : nil })
        try phpManager.ensurePools(for: neededPHPs, installations: phpInstallations)

        try caddyManager.start(
            config: config,
            sites: sites,
            phpManager: phpManager
        )

        for site in sites where site.autoStart && site.runtime.usesReverseProxy {
            if let launchIDs, !launchIDs.contains(site.id) { continue }
            if !supervisor.state(for: site.id).isRunning {
                _ = try? startSite(site.id)
            }
        }
        for svc in config.managedServices where svc.autoStart && !svc.isRemote {
            if !serviceManager.state(for: svc.id).isRunning {
                try? serviceManager.start(instance: svc, sites: sites, phpInstallations: phpInstallations)
            }
        }
        onServiceStateChanged?()
    }

    public func stopCoreServices() {
        exposeManager.stopAll()
        supervisor.stopAll()
        serviceManager.stopAll()
        caddyManager.stop()
        phpManager.stopAllPools()
        dnsServer.stop()
        onServiceStateChanged?()
    }

    // MARK: - Managed Services

    public func addManagedService(_ instance: ManagedServiceInstance) throws {
        config = try configStore.update { cfg in
            cfg.managedServices.removeAll { $0.id == instance.id }
            cfg.managedServices.append(instance)
        }
        refresh()
    }

    public func updateManagedService(_ instance: ManagedServiceInstance) throws {
        config = try configStore.update { cfg in
            if let idx = cfg.managedServices.firstIndex(where: { $0.id == instance.id }) {
                cfg.managedServices[idx] = instance
            }
        }
        refresh()
    }

    public func removeManagedService(_ instanceID: String, purgeData: Bool = false) throws {
        if purgeData {
            try serviceManager.deleteData(for: instanceID)
        } else {
            serviceManager.stop(instanceID: instanceID)
        }
        config = try configStore.update { cfg in
            cfg.managedServices.removeAll { $0.id == instanceID }
        }
        refresh()
    }

    public func startManagedService(_ instanceID: String) throws {
        guard let svc = config.managedServices.first(where: { $0.id == instanceID }) else { return }
        try serviceManager.start(instance: svc, sites: sites, phpInstallations: phpInstallations)
    }

    public func prepareForManagedServiceUninstall(_ plan: ServiceUninstallPlan) throws {
        guard ServiceCatalog.uninstallPlan(for: plan.type, binary: plan.binary, paths: paths) == plan else {
            throw ManagedServiceError.uninstallFailed("The installation changed. Refresh and try again.")
        }
        config = try configStore.update { cfg in
            for index in cfg.managedServices.indices where plan.affects(cfg.managedServices[index]) {
                cfg.managedServices[index].autoStart = false
            }
        }
    }

    public func stopManagedService(_ instanceID: String) {
        serviceManager.stop(instanceID: instanceID)
    }

    public func restartManagedService(_ instanceID: String) throws {
        guard let svc = config.managedServices.first(where: { $0.id == instanceID }) else { return }
        try serviceManager.restart(instance: svc, sites: sites, phpInstallations: phpInstallations)
    }

    // MARK: - Expose

    @discardableResult
    public func startExpose(siteID: String, provider: ExposeProvider) throws -> ExposeSession {
        guard let site = sites.first(where: { $0.id == siteID }) else {
            throw ManagedServiceError.missingLinkedSite(siteID)
        }
        return try exposeManager.startExpose(site: site, provider: provider, config: config) {
            let bridge = try ExposeBridge(
                site: site,
                config: config,
                caddyManager: caddyManager,
                phpInstallations: phpInstallations
            )
            if site.autoStart, site.runtime.usesReverseProxy, let port = site.port,
               !supervisor.state(for: site.id).isRunning, !ExposeBridge.hasListener(on: port) {
                _ = try? startSite(site.id)
            }
            return bridge
        }
    }

    public func stopExpose(sessionID: String) {
        exposeManager.stopExpose(sessionID: sessionID)
    }

    @discardableResult
    public func startSite(_ siteId: String) throws -> Bool {
        guard let site = sites.first(where: { $0.id == siteId }) else {
            return false
        }
        return try supervisor.start(site: site, extraPathDirs: preferredRuntimeBinDirs(for: site))
    }

    public func stopSite(_ siteId: String) throws {
        try supervisor.stop(siteId: siteId)
    }

    public func attachSite(_ siteId: String) throws {
        guard let site = sites.first(where: { $0.id == siteId }) else { return }
        try supervisor.attach(site: site)
    }

    public func restartSite(_ siteId: String) throws {
        guard let site = sites.first(where: { $0.id == siteId }) else { return }
        if case .runningExternally = supervisor.state(for: siteId),
           site.command?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            throw NSError(domain: "HerdyEngine", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Configure a dev command before restarting this external dev server."
            ])
        }
        try stopSite(siteId)
        guard try startSite(siteId) else {
            throw NSError(domain: "HerdyEngine", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Another Herdy instance started tracking this site before it could be restarted."
            ])
        }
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
        logWatcher.stopWatching()
        for watcher in directoryWatchers {
            watcher.cancel()
        }
        directoryWatchers.removeAll()
        stopCoreServices()
        if config.docker.stopOnQuit {
            let active = config.docker.activeProfile
            if colimaManager.listProfiles().first(where: { $0.name == active })?.status.isRunning == true {
                try? colimaManager.stop(profile: active)
            }
        }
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
