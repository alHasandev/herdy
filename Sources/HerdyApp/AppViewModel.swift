import AppKit
import Foundation
import HerdyCore
import SwiftUI

public enum SidebarTab: Hashable, Identifiable {
    case sites
    case runtime(ManagedRuntimeKind)
    case services
    case docker
    case expose
    case logs
    case infrastructure
    case assistant
    case settings

    public var id: String {
        switch self {
        case .sites: return "sites"
        case .runtime(let kind): return "runtime:\(kind.rawValue)"
        case .services: return "services"
        case .docker: return "docker"
        case .expose: return "expose"
        case .logs: return "logs"
        case .infrastructure: return "infrastructure"
        case .assistant: return "assistant"
        case .settings: return "settings"
        }
    }
}

public struct ToastNotification: Equatable, Identifiable {
    public let id: UUID
    public let message: String
    public let systemImage: String

    public init(id: UUID = UUID(), message: String, systemImage: String = "checkmark.circle.fill") {
        self.id = id
        self.message = message
        self.systemImage = systemImage
    }
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published var serviceFindings: [ServiceFinding] = []
    @Published var scanningServices = false
    @Published var scanError: String?
    @Published var scanDate: Date?
    var serviceScanner: ServiceDiagnostics {
        ServiceDiagnostics(paths: engine.paths, services: managedServices, states: serviceStates)
    }
    @Published public var selectedTab: SidebarTab = .sites
    @Published public var sites: [DetectedSite] = []
    @Published public var phpInstallations: [PHPInstallation] = []
    @Published public var runtimeInstallations: [ManagedRuntimeKind: [RuntimeInstallation]] = [:]
    @Published public var isInstallingRuntime: Bool = false
    @Published public var installingRecipeID: String? = nil
    @Published public var isUninstallingRuntime: Bool = false
    @Published public var uninstallingInstallationID: String? = nil
    @Published public var runtimeInstallLogs: [String] = []
    @Published public var lastInstalledRuntimeKind: ManagedRuntimeKind? = nil

    public var isMutatingRuntime: Bool {
        isInstallingRuntime || isUninstallingRuntime
    }

    public var herdyBinDir: String {
        engine.paths.binDir.path
    }
    @Published public var config: HerdyConfig = HerdyConfig()
    @Published public var diagnostics: EnvironmentDiagnostics?
    @Published public var logs: [LogEntry] = []
    @Published public var siteHealth: [String: SiteHealthStatus] = [:]
    private var healthChecks: [String: Task<Void, Never>] = [:]
    private var healthTargets: [String: String] = [:]
    private var scheduledSiteHealthRefresh: Task<Void, Never>?

    @Published public var siteStates: [String: ProcessState] = [:]

    @Published public var dnsRunning: Bool = false
    @Published public var caddyRunning: Bool = false
    @Published public var activeFPMPools: Set<String> = []
    @Published public var lastError: String?
    @Published public var activeToast: ToastNotification? = nil
    private var toastDismissTask: Task<Void, Never>? = nil

    @Published public var requirements: [RequirementStatus] = []
    @Published public var isInstallingDependencies: Bool = false
    @Published public var installProgressLines: [String] = []
    @Published public var showOnboardingSheet: Bool = false

    // Managed Services
    @Published public var managedServices: [ManagedServiceInstance] = []
    @Published public var serviceStates: [String: ProcessState] = [:]
    @Published public var serviceAvailability: [ManagedServiceType: ServiceAvailability] = [:]
    @Published public var detectedLocalDatabases: [DetectedLocalDatabaseService] = []
    @Published public var isInstallingService: Bool = false
    @Published public var isUninstallingService: Bool = false
    public var isMutatingService: Bool { isInstallingService || isUninstallingService }
    @Published public var serviceInstallLogs: [String] = []
    @Published public var showAddServiceSheet: Bool = false
    @Published public var standaloneReverbProvisioned: Bool = false
    @Published public var remoteProbeResults: [String: RemoteStorageProbeResult] = [:]
    @Published public var testingRemoteServiceIDs: Set<String> = []

    // Expose
    @Published public var exposeSessions: [ExposeSession] = []
    @Published public var cloudflaredPath: String? = nil
    @Published public var tailscaleStatus: TailscaleStatus = TailscaleStatus(installed: false, running: false, detail: "Checking...")
    @Published public var isInstallingCloudflared: Bool = false

    // Logs Hub
    @Published public var discoveredLogFiles: [DiscoveredLogFile] = []
    @Published public var selectedLogFilePath: String? = nil
    @Published public var parsedFileLogs: [ParsedLogEntry] = []

    @Published public var searchText: String = ""
    @Published public var selectedCategory: RuntimeCategory? = nil
    @Published public var selectedSiteID: String? = nil
    @Published private var scriptCatalog: (path: String, scripts: [ProjectScript])?
    private var scriptScan: Task<Void, Never>?

    private var hasEvaluatedInitialOnboarding = false
    private let engine: HerdyEngine
    let sourceUpdater: SourceUpdater
    let assistant: AssistantViewModel
    public let docker: DockerViewModel

    public convenience init() {
        do {
            try self.init(engine: HerdyEngine())
        } catch {
            fatalError("Failed to initialize HerdyEngine: \(error)")
        }
    }

    init(engine: HerdyEngine) {
        self.engine = engine
        sourceUpdater = SourceUpdater(
            logDirectory: engine.paths.logsDir,
            updatesDirectory: engine.paths.updatesDir
        )
        assistant = AssistantViewModel(paths: engine.paths)
        docker = DockerViewModel(engine: engine)

        docker.onToast = { [weak self] message, symbol in
            self?.showToast(message, systemImage: symbol)
        }
        docker.onOpenTerminal = { [weak self] command in
            self?.runInTerminal(command)
        }
        docker.onOpenInFinder = { [weak self] path in
            self?.openInFinder(path)
        }
        docker.onSettingsPersisted = { [weak self] in
            self?.syncFromEngine()
        }

        syncFromEngine()
        scanServices()

        engine.onSitesChanged = { [weak self] _ in
            Task { @MainActor in
                self?.syncFromEngine()
            }
        }
        engine.onServiceStateChanged = { [weak self] in
            Task { @MainActor in
                self?.syncServiceStates()
            }
        }
        engine.onSiteProcessStateChanged = { [weak self] siteId, state in
            Task { @MainActor in
                guard let self else { return }
                guard self.engine.supervisor.state(for: siteId) == state else { return }
                self.siteStates[siteId] = state
                if state == .starting {
                    self.healthChecks[siteId]?.cancel()
                    self.siteHealth[siteId] = .pending
                } else if self.scheduledSiteHealthRefresh == nil {
                    self.refreshSiteHealth(siteId)
                }
            }
        }
        engine.onManagedServiceStateChanged = { [weak self] serviceId, state in
            Task { @MainActor in
                self?.serviceStates[serviceId] = state
            }
        }
        engine.onExposeSessionsChanged = { [weak self] sessions in
            Task { @MainActor in
                self?.exposeSessions = sessions
            }
        }
        engine.onLogAppended = { [weak self] entry in
            Task { @MainActor in
                guard let self else { return }
                self.logs.append(entry)
                if self.logs.count > 1200 {
                    self.logs.removeFirst(self.logs.count - 1200)
                }
            }
        }

        for site in sites { refreshSiteHealth(site.id) }
        refreshDiagnostics()
        docker.refreshAll()
    }

    deinit {
        scheduledSiteHealthRefresh?.cancel()
        for task in healthChecks.values { task.cancel() }
    }

    public var filteredSites: [DetectedSite] {
        sites.filter { site in
            let matchesCat = selectedCategory == nil || site.runtime.category == selectedCategory
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesQuery = q.isEmpty ||
                site.name.lowercased().contains(q) ||
                site.domain.lowercased().contains(q) ||
                site.runtime.displayName.lowercased().contains(q)
            return matchesCat && matchesQuery
        }
    }

    public var selectedSite: DetectedSite? {
        if let id = selectedSiteID, let match = sites.first(where: { $0.id == id }) {
            return match
        }
        return filteredSites.first ?? sites.first
    }

    public var generatedCaddyfilePreview: String {
        CaddyManager.generateCaddyfile(
            config: config,
            sites: sites,
            phpManager: engine.phpManager
        )
    }

    public var setupInstructions: String {
        Diagnostics.setupInstructions(config: config, caddyPath: diagnostics?.caddyPath)
    }

    public var herdyHomePath: String {
        engine.paths.rootDir.path
    }

    public var herdyPaths: HerdyPaths {
        engine.paths
    }

    public func saveDatabaseConnection(_ connection: DatabaseConnectionConfig) {
        lastError = nil
        do {
            try engine.updateConfig { cfg in
                if let idx = cfg.databaseConnections.firstIndex(where: { $0.id == connection.id }) {
                    cfg.databaseConnections[idx] = connection
                } else {
                    cfg.databaseConnections.append(connection)
                }
            }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func deleteDatabaseConnection(id: String) {
        lastError = nil
        do {
            try engine.updateConfig { cfg in
                cfg.databaseConnections.removeAll { $0.id == id }
            }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func syncFromEngine() {
        config = engine.config
        sites = engine.sites
        phpInstallations = engine.phpInstallations
        runtimeInstallations[.php] = engine.runtimeManager.phpInstallationsAsRuntimes(engine.phpInstallations)
        logs = engine.logs()
        siteStates = engine.supervisor.allStates()
        managedServices = engine.config.managedServices
        serviceStates = engine.serviceManager.allStates()
        exposeSessions = engine.exposeManager.sessions()
        discoveredLogFiles = engine.discoveredLogFiles
        standaloneReverbProvisioned = engine.serviceManager.isStandaloneReverbProvisioned()
        syncServiceStates()
        docker.updateSites(sites)
        docker.syncSettings(config.docker)
        if selectedSiteID == nil || !sites.contains(where: { $0.id == selectedSiteID }) {
            selectedSiteID = sites.first?.id
        }
        reloadSiteScripts()
        syncHealthChecks()
    }

    private func syncHealthChecks() {
        let ids = Set(sites.map(\.id))
        for id in Array(healthTargets.keys) where !ids.contains(id) {
            healthChecks.removeValue(forKey: id)?.cancel()
            healthTargets[id] = nil
            siteHealth[id] = nil
        }
        for site in sites {
            let target = SiteHealthChecker.url(for: site, httpPort: config.httpPort, httpsPort: config.httpsPort)?.absoluteString ?? "disabled"
            let identity = "\(target)|\(site.healthRoute != nil)"
            guard healthTargets[site.id] != identity else { continue }
            healthChecks[site.id]?.cancel()
            healthTargets[site.id] = identity
            siteHealth[site.id] = .pending
        }
    }

    @discardableResult
    public func refreshSiteHealth(_ siteID: String, retryOnFailure: Bool = true) -> Task<Void, Never>? {
        guard let site = sites.first(where: { $0.id == siteID }) else { return nil }
        healthChecks[siteID]?.cancel()
        siteHealth[siteID] = .pending
        let httpPort = config.httpPort
        let httpsPort = config.httpsPort
        let delays: [Duration] = retryOnFailure ? [.zero, .seconds(3), .seconds(6), .seconds(9)] : [.zero]
        let check = Task { [weak self] in
            for delay in delays {
                if delay > .zero {
                    try? await Task.sleep(for: delay)
                }
                guard !Task.isCancelled else { return }
                let status = await SiteHealthChecker.check(site: site, httpPort: httpPort, httpsPort: httpsPort)
                guard !Task.isCancelled else { return }
                self?.siteHealth[siteID] = status
                guard case .unhealthy = status else { return }
            }
        }
        healthChecks[siteID] = check
        return check
    }

    func openAssistant(for site: DetectedSite) {
        assistant.selectSite(AssistantSite(site))
        selectedTab = .assistant
    }

    func assistantContext(for site: DetectedSite) -> String {
        "Site ID: \(site.id)\nDomain: \(site.domain)"
    }

    func diagnoseAssistantSite(_ target: AssistantSite) async -> AssistantDiagnosis? {
        await assistantDiagnosis(target, validateEnvironment: true)
    }

    private func assistantDiagnosis(_ target: AssistantSite, validateEnvironment: Bool) async -> AssistantDiagnosis? {
        guard let site = engine.sites.first(where: { AssistantSite($0) == target }) else { return nil }
        var result = await SiteDiagnosisService(paths: engine.paths).diagnose(
            site, httpPort: config.httpPort, httpsPort: config.httpsPort
        )
        guard !Task.isCancelled, engine.sites.contains(site) else { return nil }
        var snapshotAtValidation: VarlockDiagnosis?
        if site.varlockEnabled, assistant.site == target {
            let integration = varlock(for: site)
            let snapshot = VarlockDiagnosis.snapshot(integration, state: engine.supervisor.state(for: site.id))
            if validateEnvironment && integration.issue == nil {
                // Only an explicit local Diagnose click may run project executables.
                snapshotAtValidation = snapshot
                result.varlock = await Task.detached { VarlockDiagnosis.validation(integration.validate()) }.value
            } else {
                // Prefer a manual recheck over the same, now stale startup failure.
                let previous = assistant.turns.reversed().lazy.compactMap { $0.diagnosis }.first {
                    $0.target == target && $0.snapshotAtValidation != nil
                }
                result.varlock = previous?.snapshotAtValidation == snapshot ? previous?.result.varlock : snapshot
            }
            guard !Task.isCancelled, assistant.site == target, engine.sites.contains(site) else { return nil }
        }
        return AssistantDiagnosis(target: target, result: result, snapshotAtValidation: snapshotAtValidation)
    }

    func readAssistantSite(_ call: AssistantReadCall) async throws -> AssistantSiteReadResult {
        switch call.tool {
        case .listSites:
            let inventory = SiteDiagnosisService(paths: engine.paths).inventory(engine.sites)
            return AssistantSiteReadResult(providerMessage: String(decoding: try JSONEncoder().encode(inventory), as: UTF8.self))
        case .diagnoseSite:
            guard let site = engine.sites.first(where: { $0.id == call.siteID }),
                  let diagnosis = await assistantDiagnosis(AssistantSite(site), validateEnvironment: false) else {
                return AssistantSiteReadResult(providerMessage: "Site ID is unknown. Call list_sites to find registered sites.", isError: true)
            }
            let data = try JSONEncoder().encode(diagnosis.result)
            return AssistantSiteReadResult(providerMessage: String(decoding: data, as: UTF8.self), diagnosis: diagnosis)
        }
    }

    func openAssistantDiagnosis(_ target: AssistantSite) {
        guard sites.contains(where: { AssistantSite($0) == target }) else { return }
        selectedSiteID = target.id
        selectedTab = .sites
    }

    func performAssistantAction(_ action: AssistantSiteAction, on target: AssistantSite) async -> AssistantActionResult {
        guard !Task.isCancelled, let site = engine.sites.first(where: { AssistantSite($0) == target }) else {
            return AssistantActionResult("The selected site is no longer available.", isError: true)
        }
        if action == .refreshHealth {
            guard let check = refreshSiteHealth(site.id, retryOnFailure: false) else {
                return AssistantActionResult("The selected site is no longer available.", isError: true)
            }
            await check.value
            guard !check.isCancelled, engine.sites.contains(where: { AssistantSite($0) == target }),
                  let result = siteHealth[site.id] else {
                return AssistantActionResult("The health check was superseded.", isError: true)
            }
            return AssistantActionResult(result.label, providerMessage: assistantHealthStatus(result))
        }

        let state = engine.supervisor.state(for: site.id)
        if case .runningExternally = state {
            return AssistantActionResult("Use the controls in Sites to manage this external dev server.", isError: true)
        }
        guard site.runtime.usesReverseProxy, state != .starting,
              (action == .start && !state.isRunning) || (action != .start && state.isRunning) else {
            return AssistantActionResult("This action is unavailable for the site's current runtime or process state.", isError: true)
        }
        do {
            switch action {
            case .start:
                guard try engine.startSite(site.id) else {
                    return AssistantActionResult("The process state changed before Herdy could start the site.", isError: true)
                }
            case .stop: try engine.stopSite(site.id)
            case .restart: try engine.restartSite(site.id)
            case .refreshHealth: break
            }
            let result = engine.supervisor.state(for: site.id)
            siteStates[site.id] = result
            let matched = action == .stop ? result == .stopped : result.isRunning
            return AssistantActionResult(
                result.label, providerMessage: "Process: \(assistantProcessStatus(result)).", isError: !matched
            )
        } catch {
            siteStates[site.id] = engine.supervisor.state(for: site.id)
            return AssistantActionResult(
                error.localizedDescription, providerMessage: "\(action.title) failed.", isError: true
            )
        }
    }

    private func assistantProcessStatus(_ state: ProcessState) -> String {
        switch state {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running: return "Running"
        case .runningExternally: return "Running externally"
        case .failed: return "Failed"
        case .attachablePortConflict: return "Port in use"
        }
    }

    private func assistantHealthStatus(_ status: SiteHealthStatus) -> String {
        switch status {
        case .pending: return "Pending"
        case .healthy: return "Healthy"
        case .unhealthy(let reason):
            if reason.hasPrefix("HTTP "), let code = Int(reason.dropFirst(5)) { return "Unhealthy (HTTP \(code))" }
            return "Unhealthy"
        case .unavailable: return "Unavailable"
        }
    }

    private func scheduleSiteHealthRefresh() {
        scheduledSiteHealthRefresh?.cancel()
        scheduledSiteHealthRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.scheduledSiteHealthRefresh = nil
            for site in self.sites {
                self.refreshSiteHealth(site.id)
            }
        }
    }

    public func syncServiceStates() {
        dnsRunning = engine.dnsServer.isRunning
        caddyRunning = engine.caddyManager.isRunning
        activeFPMPools = engine.phpManager.runningVersions()
        serviceStates = engine.serviceManager.allStates()
    }

    public func refreshAll() {
        engine.refresh()
        syncFromEngine()
        refreshDiagnostics()
    }

    public func refreshDiagnostics() {
        let eng = engine
        Task.detached(priority: .utility) {
            eng.refreshRuntimes()
            let runtimes = eng.runtimeInstallations
            let phps = eng.phpInstallations
            let diag = eng.runDiagnostics()
            let reqs = DependencyInstaller.checkRequirements(
                config: eng.config,
                caddyManager: eng.caddyManager,
                phpManager: eng.phpManager
            )
            let avail = ServiceCatalog.discoverAllAvailability(paths: eng.paths, phpInstallations: phps)
            let detectedDBs = LocalDatabaseDetector.detectRunningServices(
                managedServices: eng.config.managedServices,
                managedServiceStates: eng.serviceManager.allStates(),
                paths: eng.paths
            )
            let cf = eng.exposeManager.findCloudflaredBinary()
            let ts = eng.exposeManager.inspectTailscaleStatus()
            let reverbReady = eng.serviceManager.isStandaloneReverbProvisioned()
            await MainActor.run {
                self.phpInstallations = phps
                self.runtimeInstallations = runtimes
                self.diagnostics = diag
                self.requirements = reqs
                self.serviceAvailability = avail
                self.detectedLocalDatabases = detectedDBs
                self.cloudflaredPath = cf
                self.tailscaleStatus = ts
                self.standaloneReverbProvisioned = reverbReady
                if !self.hasEvaluatedInitialOnboarding {
                    self.hasEvaluatedInitialOnboarding = true
                    if diag.caddyPath == nil {
                        self.showOnboardingSheet = true
                    }
                }
            }
        }
    }

    public func refreshDetectedLocalDatabases() {
        let eng = engine
        let services = eng.config.managedServices
        let states = eng.serviceManager.allStates()
        Task.detached(priority: .utility) {
            let detectedDBs = LocalDatabaseDetector.detectRunningServices(
                managedServices: services,
                managedServiceStates: states,
                paths: eng.paths
            )
            await MainActor.run {
                self.detectedLocalDatabases = detectedDBs
            }
        }
    }

    public var hasMissingInstallableRequirements: Bool {
        !DependencyInstaller.buildInstallPlan(from: requirements).isComplete
    }

    public func installMissingRequirements() {
        guard !isInstallingDependencies else { return }
        lastError = nil

        let currentReqs = requirements.isEmpty
            ? DependencyInstaller.checkRequirements(config: config, caddyManager: engine.caddyManager, phpManager: engine.phpManager)
            : requirements
        let plan = DependencyInstaller.buildInstallPlan(from: currentReqs)

        if plan.isComplete {
            installProgressLines.append("All requirements are already installed — nothing to install.")
            return
        }

        isInstallingDependencies = true
        installProgressLines = ["Preparing to install: \(plan.missingFormulas.joined(separator: ", "))"]

        Task.detached(priority: .userInitiated) {
            do {
                try DependencyInstaller.installMissing(plan: plan) { line in
                    Task { @MainActor in
                        self.installProgressLines.append(line)
                    }
                }
                await MainActor.run {
                    self.isInstallingDependencies = false
                    self.refreshAll()
                }
            } catch {
                await MainActor.run {
                    self.isInstallingDependencies = false
                    self.lastError = error.localizedDescription
                    self.installProgressLines.append("ERROR: \(error.localizedDescription)")
                }
            }
        }
    }

    public func configureDNSResolverWithPrompt() {
        lastError = nil
        let cmd = DependencyInstaller.buildResolverShellCommand(tld: config.tld, dnsPort: config.dnsPort)
        Task.detached(priority: .userInitiated) {
            do {
                _ = try DependencyInstaller.runWithAdminPrivileges(shellCommand: cmd)
                await MainActor.run {
                    self.installProgressLines.append("Configured /etc/resolver/\(self.config.tld) -> 127.0.0.1:\(self.config.dnsPort)")
                    self.refreshDiagnostics()
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func trustCaddyCAWithPrompt() {
        lastError = nil
        guard let caddyPath = diagnostics?.caddyPath ?? engine.caddyManager.findCaddyBinary(overridePath: config.caddyBinaryPath) else {
            lastError = "Install Caddy first before trusting the Root CA."
            return
        }
        let cmd = DependencyInstaller.buildTrustCAShellCommand(paths: engine.paths, caddyPath: caddyPath)
        Task.detached(priority: .userInitiated) {
            do {
                _ = try DependencyInstaller.runWithAdminPrivileges(shellCommand: cmd)
                await MainActor.run {
                    self.installProgressLines.append("Trusted Caddy local Root CA in macOS Keychain.")
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func startConfiguredSitesOnLaunch() {
        guard !engine.launchSiteIDs.isEmpty, !caddyRunning, !dnsRunning else { return }
        startServices(onLaunch: true)
    }

    public func startAllServices() {
        startServices(onLaunch: false)
    }

    private func startServices(onLaunch: Bool) {
        lastError = nil
        defer { scheduleSiteHealthRefresh() }
        do {
            try engine.startCoreServices(onLaunch: onLaunch)
            syncServiceStates()
            refreshDiagnostics()
            if !onLaunch && config.docker.autoStartOnCoreServices {
                docker.ensureActiveProfileStartedIfNeeded()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopAllServices() {
        lastError = nil
        engine.stopCoreServices()
        syncServiceStates()
        refreshDiagnostics()
        scheduleSiteHealthRefresh()
    }

    public func toggleAllServices() {
        if caddyRunning || dnsRunning {
            stopAllServices()
        } else {
            startAllServices()
        }
    }

    public func startSite(_ siteId: String) {
        lastError = nil
        defer { siteStates[siteId] = engine.supervisor.state(for: siteId) }
        do {
            try engine.startSite(siteId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopSite(_ siteId: String) {
        lastError = nil
        defer { siteStates[siteId] = engine.supervisor.state(for: siteId) }
        do {
            try engine.stopSite(siteId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func detachSite(_ siteId: String) {
        lastError = nil
        defer { siteStates[siteId] = engine.supervisor.state(for: siteId) }
        do {
            try engine.supervisor.detachSite(siteId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func attachSite(_ siteId: String) {
        lastError = nil
        do {
            try engine.attachSite(siteId)
            siteStates[siteId] = engine.supervisor.state(for: siteId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func restartSite(_ siteId: String) {
        lastError = nil
        defer { siteStates[siteId] = engine.supervisor.state(for: siteId) }
        do {
            try engine.restartSite(siteId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func parkDirectory(_ path: String) {
        lastError = nil
        do {
            try engine.park(path: path)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func unparkDirectory(_ path: String) {
        lastError = nil
        do {
            try engine.unpark(path: path)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func addProjectFolder(_ path: String) {
        let folder = URL(fileURLWithPath: path).standardizedFileURL
        let name: String
        if let existing = sites.first(where: { $0.path == folder.path && $0.isLinked }) {
            name = existing.id
        } else {
            let base = ProjectDetector.sanitizeSlug(folder.lastPathComponent)
            var candidate = base
            var suffix = 2
            while config.linkedSites[candidate] != nil ||
                    sites.contains(where: { $0.id == candidate && $0.path != folder.path }) {
                candidate = "\(base)-\(suffix)"
                suffix += 1
            }
            name = candidate
            linkDirectory(name: name, path: folder.path)
            guard lastError == nil else { return }
        }
        searchText = ""
        selectedCategory = nil
        selectedSiteID = name
    }

    public func linkDirectory(name: String, path: String) {
        lastError = nil
        do {
            try engine.link(name: name, path: path)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func unlinkSite(_ name: String) {
        lastError = nil
        do {
            try engine.unlink(name: name)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setGlobalPHPVersion(_ version: String) {
        lastError = nil
        do {
            try engine.updateConfig { $0.globalPHPVersion = version }
            try engine.reloadProxyAndPHP()
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func installations(for kind: ManagedRuntimeKind) -> [RuntimeInstallation] {
        if kind == .php {
            return runtimeInstallations[.php] ?? engine.runtimeManager.phpInstallationsAsRuntimes(phpInstallations)
        }
        return runtimeInstallations[kind] ?? []
    }

    public func defaultInstallation(for kind: ManagedRuntimeKind) -> RuntimeInstallation? {
        RuntimeManager.resolvePreferredInstallation(
            for: kind,
            config: config,
            installations: installations(for: kind)
        )
    }

    public func setGlobalRuntimeVersion(_ version: String, for kind: ManagedRuntimeKind) {
        if kind == .php {
            setGlobalPHPVersion(version)
            return
        }
        lastError = nil
        do {
            try engine.updateConfig { $0.setGlobalRuntimeVersion(version, for: kind) }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func installRuntime(recipe: RuntimeInstallRecipe) {
        guard !isMutatingRuntime else { return }
        lastError = nil
        isInstallingRuntime = true
        installingRecipeID = recipe.id
        lastInstalledRuntimeKind = recipe.kind
        runtimeInstallLogs = ["Preparing to install \(recipe.label)..."]
        let eng = engine

        Task.detached(priority: .userInitiated) {
            do {
                try eng.runtimeManager.install(recipe: recipe) { line in
                    Task { @MainActor in
                        self.runtimeInstallLogs.append(line)
                    }
                }
                await MainActor.run {
                    self.isInstallingRuntime = false
                    self.installingRecipeID = nil
                    self.refreshAll()
                }
            } catch {
                await MainActor.run {
                    self.isInstallingRuntime = false
                    self.installingRecipeID = nil
                    self.lastError = error.localizedDescription
                    self.runtimeInstallLogs.append("ERROR: \(error.localizedDescription)")
                }
            }
        }
    }

    public func uninstallRuntime(plan: RuntimeUninstallPlan) {
        guard !isMutatingRuntime else { return }
        lastError = nil
        isUninstallingRuntime = true
        uninstallingInstallationID = plan.id
        lastInstalledRuntimeKind = plan.installation.kind
        runtimeInstallLogs = ["Preparing to uninstall \(plan.label)..."]
        let eng = engine

        Task.detached(priority: .userInitiated) {
            do {
                try eng.runtimeManager.uninstall(plan: plan) { line in
                    Task { @MainActor in
                        self.runtimeInstallLogs.append(line)
                    }
                }
                await MainActor.run {
                    eng.reconcileAfterRuntimeUninstall(
                        kind: plan.installation.kind,
                        removedInstallation: plan.installation
                    )
                    self.isUninstallingRuntime = false
                    self.uninstallingInstallationID = nil
                    self.refreshAll()
                }
            } catch {
                await MainActor.run {
                    self.isUninstallingRuntime = false
                    self.uninstallingInstallationID = nil
                    self.lastError = error.localizedDescription
                    self.runtimeInstallLogs.append("ERROR: \(error.localizedDescription)")
                    self.refreshAll()
                }
            }
        }
    }

    public func clearRuntimeInstallLogs() {
        runtimeInstallLogs = []
        lastInstalledRuntimeKind = nil
    }

    public func sites(for kind: ManagedRuntimeKind) -> [DetectedSite] {
        switch kind {
        case .php:
            return sites.filter { $0.runtime.category == .php }
        case .bun:
            return sites.filter {
                $0.usesBun
            }
        case .node:
            return sites.filter {
                $0.runtime.category == .javascript && !$0.usesBun
            }
        case .python:
            return sites.filter { $0.runtime.category == .python }
        }
    }

    public func setSitePHPVersion(_ siteId: String, version: String?) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteId) { $0.phpVersion = version }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func reloadSiteConfiguration() throws {
        defer { syncFromEngine() }
        try engine.reloadProxyAndPHP()
    }

    public func setSiteHTTPS(_ siteId: String, enabled: Bool) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteId) { $0.https = enabled }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func varlock(for site: DetectedSite) -> Varlock {
        Varlock(site: site, extraPathDirs: engine.preferredRuntimeBinDirs(for: site))
    }

    func setVarlock(_ siteID: String, enabled: Bool) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteID) {
                $0.varlockEnabled = enabled ? true : nil
                if !enabled { $0.varlockSecrets = nil }
            }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setVarlockSecrets(_ siteID: String, enabled: Bool) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteID) {
                $0.varlockSecrets = enabled && $0.varlockEnabled == true ? true : nil
            }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setSiteAutoStart(_ siteId: String, enabled: Bool) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteId) { $0.autoStart = enabled }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func saveSiteCommand(_ siteId: String, command: String?, port: Int?, apiPort: Int?) {
        lastError = nil
        do {
            let trimmed = command?.trimmingCharacters(in: .whitespacesAndNewlines)
            let detectedAPIPort = sites.first(where: { $0.id == siteId })?.apiPort
            try engine.updateSiteOverride(siteName: siteId) {
                $0.command = (trimmed?.isEmpty == false) ? trimmed : nil
                $0.port = port
                if detectedAPIPort != nil, apiPort != detectedAPIPort {
                    $0.apiPort = apiPort
                }
            }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func switchToCoexistPorts() {
        lastError = nil
        do {
            try engine.updateConfig {
                $0.httpPort = 8080
                $0.httpsPort = 8443
            }
            syncFromEngine()
            refreshDiagnostics()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func switchToStandardPorts() {
        lastError = nil
        do {
            try engine.updateConfig {
                $0.httpPort = 80
                $0.httpsPort = 443
            }
            syncFromEngine()
            refreshDiagnostics()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func updateNetworkSettings(
        tld: String,
        dnsPort: Int,
        httpPort: Int,
        httpsPort: Int,
        caddyPath: String?,
        cloudflareToken: String? = nil
    ) {
        lastError = nil
        do {
            let cleanTld = tld.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            let cleanCaddy = caddyPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanToken = cloudflareToken?.trimmingCharacters(in: .whitespacesAndNewlines)
            try engine.updateConfig {
                $0.tld = cleanTld.isEmpty ? "test" : cleanTld
                $0.dnsPort = dnsPort
                $0.httpPort = httpPort
                $0.httpsPort = httpsPort
                $0.caddyBinaryPath = (cleanCaddy?.isEmpty == false) ? cleanCaddy : nil
                if cloudflareToken != nil {
                    $0.cloudflareTunnelToken = (cleanToken?.isEmpty == false) ? cleanToken : nil
                }
            }
            syncFromEngine()
            refreshDiagnostics()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Managed Services Actions

    public func addManagedService(
        type: ManagedServiceType,
        name: String?,
        version: String?,
        port: Int?,
        consolePort: Int?,
        autoStart: Bool,
        linkedSiteID: String?,
        reverbMode: String?,
        customDataDirectory: String? = nil,
        settingsOverrides: [String: String] = [:]
    ) {
        lastError = nil
        do {
            let instance = ServiceCatalog.makeInstance(
                type: type,
                name: name,
                version: version,
                port: port,
                consolePort: consolePort,
                autoStart: autoStart,
                linkedSiteID: linkedSiteID,
                reverbMode: reverbMode,
                customDataDirectory: customDataDirectory,
                settingsOverrides: settingsOverrides,
                existingInstances: config.managedServices
            )
            try engine.addManagedService(instance)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func updateManagedService(_ instance: ManagedServiceInstance) {
        lastError = nil
        do {
            try engine.updateManagedService(instance)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func installManagedServiceBinary(_ type: ManagedServiceType) {
        guard !isMutatingService else { return }
        lastError = nil
        isInstallingService = true
        serviceInstallLogs = ["Checking \(type.displayName)..."]
        let eng = engine
        let phps = phpInstallations

        Task.detached(priority: .userInitiated) {
            do {
                try eng.serviceManager.installBinary(for: type, phpInstallations: phps) { line in
                    Task { @MainActor in
                        self.serviceInstallLogs.append(line)
                    }
                }
                await MainActor.run {
                    self.isInstallingService = false
                    self.refreshAll()
                }
            } catch {
                await MainActor.run {
                    self.isInstallingService = false
                    self.lastError = error.localizedDescription
                    self.serviceInstallLogs.append("ERROR: \(error.localizedDescription)")
                }
            }
        }
    }

    public func managedServiceUninstallPlan(
        for type: ManagedServiceType,
        binary: ServiceBinaryVersion?
    ) -> ServiceUninstallPlan? {
        ServiceCatalog.uninstallPlan(for: type, binary: binary, paths: engine.paths)
    }

    public func uninstallManagedServiceBinary(plan: ServiceUninstallPlan) {
        guard !isMutatingService else { return }
        lastError = nil
        do {
            try engine.prepareForManagedServiceUninstall(plan)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
            serviceInstallLogs = ["ERROR: \(error.localizedDescription)"]
            return
        }
        isUninstallingService = true
        serviceInstallLogs = ["Preparing to uninstall \(plan.label)..."]
        let eng = engine
        Task.detached(priority: .userInitiated) {
            do {
                try eng.serviceManager.uninstall(plan: plan) { line in
                    Task { @MainActor in self.serviceInstallLogs.append(line) }
                }
                await MainActor.run {
                    self.serviceAvailability = ServiceCatalog.discoverAllAvailability(paths: eng.paths, phpInstallations: self.phpInstallations)
                    self.standaloneReverbProvisioned = eng.serviceManager.isStandaloneReverbProvisioned()
                    self.isUninstallingService = false
                    self.refreshAll()
                }
            } catch {
                await MainActor.run {
                    self.isUninstallingService = false
                    self.lastError = error.localizedDescription
                    self.serviceInstallLogs.append("ERROR: \(error.localizedDescription)")
                    self.refreshAll()
                }
            }
        }
    }

    public func startManagedService(_ id: String) {
        guard !isMutatingService else { return }
        lastError = nil
        do {
            try engine.startManagedService(id)
            syncServiceStates()
            refreshDetectedLocalDatabases()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopManagedService(_ id: String) {
        engine.stopManagedService(id)
        syncServiceStates()
        refreshDetectedLocalDatabases()
    }

    public func restartManagedService(_ id: String) {
        guard !isMutatingService else { return }
        lastError = nil
        do {
            try engine.restartManagedService(id)
            syncServiceStates()
            refreshDetectedLocalDatabases()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func removeManagedService(_ id: String, purgeData: Bool) {
        lastError = nil
        do {
            try engine.removeManagedService(id, purgeData: purgeData)
            remoteProbeResults.removeValue(forKey: id)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func testRemoteStorageConnection(_ instance: ManagedServiceInstance) {
        guard instance.isRemote, !testingRemoteServiceIDs.contains(instance.id) else { return }
        testingRemoteServiceIDs.insert(instance.id)
        Task.detached(priority: .userInitiated) {
            let result = await RemoteStorageClient.testConnection(for: instance)
            await MainActor.run {
                self.testingRemoteServiceIDs.remove(instance.id)
                self.remoteProbeResults[instance.id] = result
            }
        }
    }

    public func toggleManagedServiceAutoStart(_ id: String, enabled: Bool) {
        guard !isMutatingService else { return }
        guard var svc = managedServices.first(where: { $0.id == id }) else { return }
        svc.autoStart = enabled
        do {
            try engine.updateManagedService(svc)
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func showToast(_ message: String, systemImage: String = "checkmark.circle.fill", duration: Duration = .seconds(2.2)) {
        toastDismissTask?.cancel()
        let toast = ToastNotification(message: message, systemImage: systemImage)
        activeToast = toast
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            if self?.activeToast?.id == toast.id {
                self?.activeToast = nil
            }
        }
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        activeToast = nil
    }

    public func copyServiceEnv(_ instance: ManagedServiceInstance) {
        copyToClipboard(ServiceCatalog.envSnippet(for: instance))
        showToast("Copied .env for \(instance.name) to clipboard")
    }

    public func openServiceWebUI(_ instance: ManagedServiceInstance) {
        guard let urlStr = ServiceCatalog.webUIURL(for: instance), let url = URL(string: urlStr) else { return }
        NSWorkspace.shared.open(url)
    }

    public func openServiceCLI(_ instance: ManagedServiceInstance) {
        guard let cmd = ServiceCatalog.cliCommand(for: instance, paths: engine.paths) else { return }
        runInTerminal(cmd)
    }

    public func copyDatabaseConnectionEnv(_ connection: DatabaseConnectionConfig, activeTunnelPort: Int? = nil) {
        copyToClipboard(ServiceCatalog.envSnippet(for: connection, activeTunnelPort: activeTunnelPort))
        showToast("Copied .env for \(connection.name) to clipboard")
    }

    public func openDatabaseConnectionCLI(_ connection: DatabaseConnectionConfig) {
        runInTerminal(ServiceCatalog.cliCommand(for: connection))
    }

    private func runInTerminal(_ cmd: String) {
        let script = """
        on run argv
            set terminalCommand to item 1 of argv
            tell application id "com.apple.Terminal"
                activate
                do script terminalCommand
            end tell
        end run
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script, "--", cmd]
        proc.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        proc.standardError = errors
        proc.terminationHandler = { [weak self] process in
            guard process.terminationStatus != 0 else { return }
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                self?.lastError = detail.isEmpty ? "Could not run the command in Terminal."
                    : "Could not run the command in Terminal. \(detail)"
            }
        }
        do {
            try proc.run()
        } catch {
            lastError = "Could not open Terminal. \(error.localizedDescription)"
        }
    }

    // MARK: - Expose Actions

    public func startExpose(siteID: String, provider: ExposeProvider) {
        lastError = nil
        do {
            _ = try engine.startExpose(siteID: siteID, provider: provider)
            exposeSessions = engine.exposeManager.sessions()
            syncServiceStates()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopExpose(_ sessionID: String) {
        engine.stopExpose(sessionID: sessionID)
        exposeSessions = engine.exposeManager.sessions()
    }

    public func installCloudflared() {
        guard !isInstallingCloudflared else { return }
        lastError = nil
        isInstallingCloudflared = true
        let eng = engine
        Task.detached(priority: .userInitiated) {
            do {
                try eng.exposeManager.installCloudflared { line in
                    Task { @MainActor in
                        self.logs.append(LogEntry(source: "expose", stream: .system, message: line))
                    }
                }
                await MainActor.run {
                    self.isInstallingCloudflared = false
                    self.refreshDiagnostics()
                }
            } catch {
                await MainActor.run {
                    self.isInstallingCloudflared = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Logs Hub Actions

    public func selectLogFile(_ path: String?) {
        selectedLogFilePath = path
        guard let path else {
            engine.logWatcher.stopWatching()
            parsedFileLogs = []
            return
        }
        let label = discoveredLogFiles.first(where: { $0.path == path })?.sourceLabel ?? "file"
        engine.logWatcher.watchFile(path: path, source: label) { [weak self] entries, replace in
            Task { @MainActor in
                guard let self else { return }
                if replace {
                    self.parsedFileLogs = entries
                } else {
                    self.parsedFileLogs.append(contentsOf: entries)
                    if self.parsedFileLogs.count > 1500 {
                        self.parsedFileLogs.removeFirst(self.parsedFileLogs.count - 1500)
                    }
                }
            }
        }
    }

    public func truncateSelectedLogFile() {
        guard let path = selectedLogFilePath else { return }
        truncateLogFiles(at: [path])
    }

    public func clearAllLogFiles() {
        truncateLogFiles(at: discoveredLogFiles.map(\.path))
    }

    private func truncateLogFiles(at paths: [String]) {
        var failures: [String] = []
        for path in paths {
            do {
                try LogFileWatcher.truncateFile(at: path)
                if path == selectedLogFilePath {
                    parsedFileLogs = []
                }
            } catch {
                failures.append("\(URL(fileURLWithPath: path).lastPathComponent) — \(error.localizedDescription)")
            }
        }

        engine.refreshLogFiles()
        discoveredLogFiles = engine.discoveredLogFiles
        lastError = failures.isEmpty ? nil : "Could not clear \(failures.count) log file(s). \(failures.joined(separator: " "))"
    }

    public func clearLogs() {
        engine.clearLogs()
        logs.removeAll()
    }

    public func openSiteInBrowser(_ site: DetectedSite) {
        let str = site.urlString(httpPort: config.httpPort, httpsPort: config.httpsPort)
        if let url = URL(string: str) {
            NSWorkspace.shared.open(url)
        }
    }

    public func openInFinder(_ path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    public func openInTerminal(_ path: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", "Terminal", path]
        try? proc.run()
    }

    func reloadSiteScripts() {
        scriptScan?.cancel()
        let path = selectedSite?.path
        if scriptCatalog?.path != path { scriptCatalog = nil }
        guard let path else { return }
        let managerOverride = selectedSite?.managerOverride
        scriptScan = Task.detached(priority: .utility) { [weak self] in
            let scripts = ProjectScript.discover(in: path, managerOverride: managerOverride)
            await self?.publishSiteScripts(scripts, for: path)
        }
    }

    private func publishSiteScripts(_ scripts: [ProjectScript], for path: String) {
        guard !Task.isCancelled, selectedSite?.path == path else { return }
        scriptCatalog = (path, scripts)
    }

    func scripts(for site: DetectedSite) -> [ProjectScript] {
        guard let scriptCatalog, scriptCatalog.path == site.path else { return [] }
        return scriptCatalog.scripts
    }

    func runSiteScript(_ script: ProjectScript, at site: DetectedSite) {
        lastError = nil
        do {
            runInTerminal(try script.terminalCommand(in: site.path, managerOverride: site.managerOverride))
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func phpSocketPath(for version: String) -> String {
        engine.phpManager.socketPath(for: version)
    }

    public func openDockerCompose(stackID: String? = nil) {
        docker.selectedSubTab = .compose
        selectedTab = .docker
    }

    public func shutdown() {
        scriptScan?.cancel()
        docker.shutdown()
        engine.shutdown()
    }
}
