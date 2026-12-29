import AppKit
import Foundation
import HerdyCore

public enum DockerSubTab: String, CaseIterable, Identifiable {
    case containers
    case compose
    case images
    case volumes
    case networks
    case colimaVM

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .containers: return "Containers"
        case .compose: return "Compose"
        case .images: return "Images"
        case .volumes: return "Volumes"
        case .networks: return "Networks"
        case .colimaVM: return "Colima VM"
        }
    }

    public var symbolName: String {
        switch self {
        case .containers: return "cube.box"
        case .compose: return "square.stack.3d.up"
        case .images: return "opticaldisc"
        case .volumes: return "internaldrive"
        case .networks: return "network"
        case .colimaVM: return "desktopcomputer"
        }
    }
}

public enum DockerContainerFilter: String, CaseIterable, Identifiable {
    case all
    case running
    case stopped

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .running: return "Running"
        case .stopped: return "Stopped"
        }
    }
}

public enum DockerInspectorTab: String, CaseIterable, Identifiable {
    case terminal
    case logs
    case inspect

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .terminal: return "Terminal"
        case .logs: return "Live Logs"
        case .inspect: return "Inspect"
        }
    }
}

public enum DockerOperationTarget: Equatable {
    case container(String)
    case composeStack(String)
}

@MainActor
public final class DockerViewModel: ObservableObject {
    @Published public var toolStatus: DockerToolStatus?
    @Published public var profiles: [ColimaProfileStatus] = []
    @Published public var settings: DockerSettings = DockerSettings()
    @Published public var containers: [DockerContainer] = []
    @Published public var statsByContainerID: [String: DockerContainerStats] = [:]
    @Published public var composeStacks: [DockerComposeStack] = []
    @Published public var images: [DockerImage] = []
    @Published public var volumes: [DockerVolume] = []
    @Published public var networks: [DockerNetwork] = []

    @Published public var selectedSubTab: DockerSubTab = .containers
    @Published public var searchText: String = ""
    @Published public var containerFilter: DockerContainerFilter = .all
    @Published public var groupContainersByCompose: Bool = true

    @Published public var isRefreshing: Bool = false
    @Published public var isBusy: Bool = false
    @Published public var activeOperationLabel: String? = nil
    @Published public var activeOperationTarget: DockerOperationTarget? = nil
    @Published public var operationLogs: [String] = []
    @Published public var lastError: String? = nil

    // Container Inspector / Logs / Terminal
    @Published public var inspectedContainerRef: DockerContainer? = nil
    @Published public var inspectorInitialTab: DockerInspectorTab = .logs
    @Published public var inspectedDetails: DockerContainerInspect? = nil
    @Published public var isLoadingInspect: Bool = false
    @Published public var activeLogLines: [String] = []
    @Published public var isLogPaused: Bool = false

    // Compose Logs Sheet
    @Published public var composeLogsStack: DockerComposeStack? = nil

    private let engine: HerdyEngine
    private var currentSites: [DetectedSite] = []
    private var isDockerTabVisible: Bool = false

    private var pollingTask: Task<Void, Never>?
    private var eventDebounceTask: Task<Void, Never>?
    private var eventsStreamHandle: DockerProcessStreamHandle?
    private var logStreamHandle: DockerProcessStreamHandle?
    private var bufferedPausedLogLines: [String] = []

    var onToast: ((String, String) -> Void)?
    var onOpenTerminal: ((String) -> Void)?
    var onOpenInFinder: ((String) -> Void)?
    var onSettingsPersisted: (() -> Void)?

    init(engine: HerdyEngine) {
        self.engine = engine
        self.settings = engine.config.docker
        self.currentSites = engine.sites
    }

    // MARK: - Computed Helpers

    public var activeProfileName: String {
        let name = settings.activeProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "default" : name
    }

    public var activeProfileStatus: ColimaProfileStatus? {
        profiles.first { $0.name == activeProfileName }
    }

    public var isActiveProfileRunning: Bool {
        activeProfileStatus?.status.isRunning == true
    }

    public var runningContainersCount: Int {
        containers.filter(\.state.isRunning).count
    }

    // Keep standalone containers in the dashboard, but count Compose services once.
    private var dashboardCounts: String {
        var remaining = Set(containers.map(\.id))
        var running = 0
        var total = 0
        for stack in composeStacks where stack.activeServices != nil && !stack.containers.isEmpty {
            guard stack.containers.contains(where: { remaining.contains($0.id) }) else { continue }
            remaining.subtract(stack.containers.map(\.id))
            running += stack.runningCount
            total += stack.totalCount
        }
        running += containers.filter { remaining.contains($0.id) && $0.state.isRunning }.count
        return "\(running)/\(total + remaining.count)"
    }

    public var sidebarStatusDetail: String {
        guard toolStatus?.colimaPath != nil else { return "Not Installed" }
        if isActiveProfileRunning {
            return dashboardCounts
        }
        return activeProfileStatus == nil ? "Stopped" : activeProfileStatus!.status.label
    }

    public var menuBarStatusDetail: String {
        guard toolStatus?.colimaPath != nil else { return "Not Installed" }
        if isActiveProfileRunning {
            return "\(dashboardCounts) running"
        }
        return activeProfileStatus == nil ? "Stopped" : activeProfileStatus!.status.label
    }

    public var filteredContainers: [DockerContainer] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return containers.filter { container in
            switch containerFilter {
            case .all: break
            case .running: if !container.state.isRunning { return false }
            case .stopped: if container.state.isRunning { return false }
            }
            if q.isEmpty { return true }
            return container.name.lowercased().contains(q)
                || container.image.lowercased().contains(q)
                || container.shortID.lowercased().contains(q)
                || (container.composeProject?.lowercased().contains(q) ?? false)
        }
    }

    public var filteredImages: [DockerImage] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return images }
        return images.filter {
            $0.repository.lowercased().contains(q)
                || $0.tag.lowercased().contains(q)
                || $0.id.lowercased().contains(q)
        }
    }

    public var filteredVolumes: [DockerVolume] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return volumes }
        return volumes.filter {
            $0.name.lowercased().contains(q) || $0.driver.lowercased().contains(q)
        }
    }

    public var filteredNetworks: [DockerNetwork] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return networks }
        return networks.filter {
            $0.name.lowercased().contains(q) || $0.driver.lowercased().contains(q)
        }
    }

    public var filteredComposeStacks: [DockerComposeStack] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return composeStacks }
        return composeStacks.filter {
            $0.name.lowercased().contains(q) || $0.workingDir.lowercased().contains(q)
        }
    }

    public func composeStack(for site: DetectedSite) -> DockerComposeStack? {
        let target = URL(fileURLWithPath: site.path).standardizedFileURL.path
        return composeStacks.first { stack in
            if !stack.workingDir.isEmpty {
                let stackPath = URL(fileURLWithPath: stack.workingDir).standardizedFileURL.path
                if stackPath == target { return true }
            }
            if case .herdySite(let siteID, _) = stack.source {
                return siteID == site.id
            }
            return false
        }
    }

    // MARK: - Sync & Visibility Lifecycle

    public func updateSites(_ sites: [DetectedSite]) {
        currentSites = sites
        if isActiveProfileRunning {
            let previous = composeStacks
            composeStacks = DockerOutputParser.mergeComposeStacks(
                daemonStacks: composeStacks.filter { $0.source == .dockerDaemon },
                containers: containers,
                sites: sites,
                customDirs: settings.customComposeDirs
            ).map { stack in
                var updated = stack
                updated.activeServices = previous.first { $0.id == stack.id && $0.configFiles == stack.configFiles }?.activeServices
                return updated
            }
        } else {
            composeStacks = DockerOutputParser.mergeComposeStacks(
                daemonStacks: [],
                containers: [],
                sites: sites,
                customDirs: settings.customComposeDirs
            )
        }
    }

    // The Sites card can launch Compose outside DockerViewModel via the dev server.
    // Keep its snapshot current without polling images, stats, volumes or networks.
    func monitorSiteCompose(siteID: String) async {
        let profile = activeProfileName
        let colima = engine.colimaManager
        let docker = engine.dockerManager
        while !Task.isCancelled && profile == activeProfileName {
            guard let site = currentSites.first(where: { $0.id == siteID }),
                  let stack = composeStack(for: site) else { return }
            let (profiles, snapshot, services) = await Task.detached(priority: .utility) {
                let profiles = colima.listProfiles()
                let running = profiles.contains { $0.name == profile && $0.status.isRunning && $0.isDockerRuntime }
                let snapshot: [DockerContainer]? = running ? (try? docker.listContainers(profile: profile)) : []
                let services = running ? docker.composeServices(stack: stack, site: site, profile: profile) : nil
                return (profiles, snapshot, services)
            }.value
            guard !Task.isCancelled, profile == activeProfileName else { return }
            if let snapshot {
                applySiteContainers(snapshot, profiles: profiles)
                if let index = composeStacks.firstIndex(where: { $0.id == stack.id }),
                   composeStacks[index].activeServices != services {
                    composeStacks[index].activeServices = services
                }
            }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    func applySiteContainers(_ snapshot: [DockerContainer], profiles: [ColimaProfileStatus]) {
        guard self.profiles != profiles || containers != snapshot else { return }
        if self.profiles != profiles { self.profiles = profiles }
        containers = snapshot
        updateSites(currentSites)
    }

    public func syncSettings(_ newSettings: DockerSettings) {
        let profileChanged = settings.activeProfile != newSettings.activeProfile
        settings = newSettings
        if profileChanged {
            refreshAll()
            reconfigureLiveMonitoring()
        }
    }

    public func setDockerTabVisible(_ visible: Bool) {
        guard isDockerTabVisible != visible else { return }
        isDockerTabVisible = visible
        if visible {
            refreshAll()
            reconfigureLiveMonitoring()
        } else {
            stopLiveMonitoring()
        }
    }

    public func shutdown() {
        stopLiveMonitoring()
        stopLogStream()
    }

    private func reconfigureLiveMonitoring() {
        stopLiveMonitoring()
        guard isDockerTabVisible, isActiveProfileRunning else { return }

        let profile = activeProfileName
        let dockerManager = engine.dockerManager

        eventsStreamHandle = try? dockerManager.watchEvents(
            profile: profile,
            onEvent: { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleDebouncedEventRefresh()
                }
            },
            onExit: nil
        )

        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.isDockerTabVisible else { break }
                await self.refreshStatsAndVMStatus()
            }
        }
    }

    private func stopLiveMonitoring() {
        pollingTask?.cancel()
        pollingTask = nil
        eventDebounceTask?.cancel()
        eventDebounceTask = nil
        eventsStreamHandle?.stop()
        eventsStreamHandle = nil
    }

    private func scheduleDebouncedEventRefresh() {
        eventDebounceTask?.cancel()
        eventDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.isDockerTabVisible else { return }
            self.refreshResourcesOnly()
        }
    }

    // MARK: - Refresh

    public func refreshAll() {
        let profile = activeProfileName
        let sites = currentSites
        let customDirs = settings.customComposeDirs
        let colima = engine.colimaManager
        let docker = engine.dockerManager

        isRefreshing = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let status = colima.checkToolStatus(activeProfile: profile)
            let profiles = colima.listProfiles()
            let activeProfile = profiles.first(where: { $0.name == profile })
            let vmRunning = activeProfile?.status.isRunning == true && (activeProfile?.isDockerRuntime ?? true)

            var fetchedContainers: [DockerContainer] = []
            var fetchedStats: [String: DockerContainerStats] = [:]
            var fetchedImages: [DockerImage] = []
            var fetchedVolumes: [DockerVolume] = []
            var fetchedNetworks: [DockerNetwork] = []
            var fetchedError: String? = nil

            if vmRunning && status.dockerPath != nil {
                do {
                    fetchedContainers = try docker.listContainers(profile: profile, all: true)
                    fetchedStats = (try? docker.containerStats(profile: profile)) ?? [:]
                    fetchedImages = (try? docker.listImages(profile: profile)) ?? []
                    fetchedVolumes = (try? docker.listVolumes(profile: profile)) ?? []
                    fetchedNetworks = (try? docker.listNetworks(profile: profile)) ?? []
                } catch {
                    fetchedError = error.localizedDescription
                }
            }

            let fetchedCompose = docker.listComposeStacks(
                profile: profile,
                sites: sites,
                customDirs: customDirs,
                containers: fetchedContainers,
                isVMRunning: vmRunning
            )

            let containersSnapshot = fetchedContainers
            let statsSnapshot = fetchedStats
            let imagesSnapshot = fetchedImages
            let volumesSnapshot = fetchedVolumes
            let networksSnapshot = fetchedNetworks
            let errorSnapshot = fetchedError

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.toolStatus = status
                self.profiles = profiles
                self.containers = containersSnapshot
                self.statsByContainerID = statsSnapshot
                self.composeStacks = fetchedCompose
                self.images = imagesSnapshot
                self.volumes = volumesSnapshot
                self.networks = networksSnapshot
                if let errorSnapshot {
                    self.lastError = errorSnapshot
                }
                self.isRefreshing = false
                self.reconfigureLiveMonitoring()
            }
        }
    }

    private func refreshResourcesOnly() {
        let profile = activeProfileName
        let sites = currentSites
        let customDirs = settings.customComposeDirs
        let docker = engine.dockerManager
        guard isActiveProfileRunning else { return }

        Task.detached(priority: .utility) { [weak self] in
            let fetchedContainers = (try? docker.listContainers(profile: profile, all: true)) ?? []
            let fetchedStats = (try? docker.containerStats(profile: profile)) ?? [:]
            let fetchedImages = (try? docker.listImages(profile: profile)) ?? []
            let fetchedVolumes = (try? docker.listVolumes(profile: profile)) ?? []
            let fetchedNetworks = (try? docker.listNetworks(profile: profile)) ?? []
            let fetchedCompose = docker.listComposeStacks(
                profile: profile,
                sites: sites,
                customDirs: customDirs,
                containers: fetchedContainers,
                isVMRunning: true
            )

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.containers = fetchedContainers
                self.statsByContainerID = fetchedStats
                self.composeStacks = fetchedCompose
                self.images = fetchedImages
                self.volumes = fetchedVolumes
                self.networks = fetchedNetworks
            }
        }
    }

    private func refreshStatsAndVMStatus() async {
        let profile = activeProfileName
        let colima = engine.colimaManager
        let docker = engine.dockerManager

        let result = await Task.detached(priority: .utility) { () -> ([ColimaProfileStatus], [String: DockerContainerStats]) in
            let profiles = colima.listProfiles()
            let running = profiles.first(where: { $0.name == profile })?.status.isRunning == true
            let stats = running ? ((try? docker.containerStats(profile: profile)) ?? [:]) : [:]
            return (profiles, stats)
        }.value

        profiles = result.0
        statsByContainerID = result.1
        if !isActiveProfileRunning {
            stopLiveMonitoring()
            containers = []
            composeStacks = DockerOutputParser.mergeComposeStacks(
                daemonStacks: [],
                containers: [],
                sites: currentSites,
                customDirs: settings.customComposeDirs
            )
        }
    }

    // MARK: - Settings & Profile Selection

    public func selectProfile(_ name: String) {
        updateDockerSettings { $0.activeProfile = name }
    }

    public func updateDockerSettings(_ mutate: (inout DockerSettings) -> Void) {
        lastError = nil
        do {
            try engine.updateConfig { cfg in
                mutate(&cfg.docker)
            }
            settings = engine.config.docker
            onSettingsPersisted?()
            refreshAll()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func addCustomComposeDir(_ path: String) {
        let std = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.path
        let files = DockerOutputParser.discoverComposeFiles(in: std)
        guard !files.isEmpty else {
            lastError = "No compose.yaml / docker-compose.yml found in \(std)."
            return
        }
        updateDockerSettings { s in
            if !s.customComposeDirs.contains(std) {
                s.customComposeDirs.append(std)
            }
        }
        onToast?("Added Compose folder", "square.stack.3d.up")
    }

    public func removeCustomComposeDir(_ path: String) {
        let std = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.path
        updateDockerSettings { s in
            s.customComposeDirs.removeAll {
                URL(fileURLWithPath: $0).standardizedFileURL.path == std
            }
        }
    }

    // MARK: - Tool Setup & Context

    public func installMissingTools() {
        runOperation(label: "Installing Docker & Colima via Homebrew...") { colima, _, emit in
            try colima.installMissingTools(onOutput: emit)
        } successToast: { "Docker & Colima tools installed" }
    }

    public func configureCLIPlugins() {
        lastError = nil
        do {
            let changed = try engine.colimaManager.configureDockerCLIPlugins()
            refreshAll()
            onToast?(
                changed ? "Configured Docker CLI plugins" : "Docker CLI plugins already configured",
                "checkmark.circle.fill"
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func activateCLIContext(profile: String? = nil) {
        let target = profile ?? activeProfileName
        let colima = engine.colimaManager
        lastError = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try colima.activateDockerContext(profile: target)
                await MainActor.run { [weak self] in
                    self?.refreshAll()
                    self?.onToast?("Activated CLI context for '\(target)'", "checkmark.circle.fill")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.lastError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Colima VM Actions

    public func loadProfileConfig(_ profile: String) -> ColimaProfileConfig {
        engine.colimaManager.loadProfileConfig(profile: profile)
    }

    public func startActiveProfile() {
        let profile = activeProfileName
        let config = engine.colimaManager.loadProfileConfig(profile: profile)
        startProfile(config: config)
    }

    public func startProfile(config: ColimaProfileConfig) {
        let shouldSwitchActive = config.profileName != activeProfileName
        runOperation(label: "Starting Colima '\(config.profileName)'...") { colima, _, emit in
            try colima.start(config: config, onOutput: emit)
        } afterSuccess: { [weak self] in
            if shouldSwitchActive {
                self?.updateDockerSettings { $0.activeProfile = config.profileName }
            }
        } successToast: { "Colima '\(config.profileName)' is running" }
    }

    public func stopActiveProfile() {
        stopProfile(activeProfileName)
    }

    public func stopProfile(_ profile: String) {
        runOperation(label: "Stopping Colima '\(profile)'...") { colima, _, emit in
            try colima.stop(profile: profile, onOutput: emit)
        } successToast: { "Colima '\(profile)' stopped" }
    }

    public func restartProfile(config: ColimaProfileConfig) {
        runOperation(label: "Restarting Colima '\(config.profileName)'...") { colima, _, emit in
            try colima.restart(config: config, onOutput: emit)
        } successToast: { "Colima '\(config.profileName)' restarted" }
    }

    public func deleteProfile(_ profile: String) {
        runOperation(label: "Deleting Colima '\(profile)'...") { colima, _, emit in
            try colima.delete(profile: profile, force: true, onOutput: emit)
        } afterSuccess: { [weak self] in
            guard let self else { return }
            if self.activeProfileName == profile {
                self.updateDockerSettings { $0.activeProfile = "default" }
            }
        } successToast: { "Deleted profile '\(profile)'" }
    }

    public func toggleActiveProfile() {
        guard !isBusy else { return }
        if isActiveProfileRunning {
            stopActiveProfile()
        } else {
            startActiveProfile()
        }
    }

    public func ensureActiveProfileStartedIfNeeded() {
        guard !isBusy else { return }
        let status = engine.colimaManager.checkToolStatus(activeProfile: activeProfileName)
        guard status.colimaPath != nil else { return }
        let profiles = engine.colimaManager.listProfiles()
        if profiles.first(where: { $0.name == activeProfileName })?.status.isRunning == true {
            return
        }
        startActiveProfile()
    }

    // MARK: - Container Actions

    public func startContainer(_ container: DockerContainer) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Starting \(container.name)...", target: .container(container.id)) { docker in
            try docker.startContainer(id: container.id, profile: profile)
        } toast: { "Started \(container.name)" }
    }

    public func stopContainer(_ container: DockerContainer) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Stopping \(container.name)...", target: .container(container.id)) { docker in
            try docker.stopContainer(id: container.id, profile: profile)
        } toast: { "Stopped \(container.name)" }
    }

    public func restartContainer(_ container: DockerContainer) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Restarting \(container.name)...", target: .container(container.id)) { docker in
            try docker.restartContainer(id: container.id, profile: profile)
        } toast: { "Restarted \(container.name)" }
    }

    public func togglePauseContainer(_ container: DockerContainer) {
        let profile = activeProfileName
        let isPaused = container.state.isPaused
        runSimpleDockerAction(label: isPaused ? "Resuming \(container.name)..." : "Pausing \(container.name)...", target: .container(container.id)) { docker in
            if isPaused {
                try docker.unpauseContainer(id: container.id, profile: profile)
            } else {
                try docker.pauseContainer(id: container.id, profile: profile)
            }
        } toast: { isPaused ? "Resumed \(container.name)" : "Paused \(container.name)" }
    }

    public func removeContainer(_ container: DockerContainer, force: Bool = true) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Removing \(container.name)...", target: .container(container.id)) { docker in
            try docker.removeContainer(id: container.id, force: force, profile: profile)
        } toast: { "Removed \(container.name)" }
    }

    public func runContainer(request: DockerRunContainerRequest, completion: @escaping (Bool) -> Void) {
        let profile = activeProfileName
        runOperation(label: "Running container '\(request.image)'...") { _, docker, emit in
            _ = try docker.runContainer(request: request, profile: profile, onOutput: emit)
        } afterSuccess: {
            completion(true)
        } onError: {
            completion(false)
        } successToast: { "Container started from \(request.image)" }
    }

    public func openContainerShellInTerminalApp(_ container: DockerContainer) {
        do {
            let cmd = try engine.dockerManager.shellCommand(containerID: container.id, profile: activeProfileName)
            onOpenTerminal?(cmd)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func execProcessSpec(for container: DockerContainer) throws -> DockerExecProcessSpec {
        try engine.dockerManager.execProcessSpec(containerID: container.id, profile: activeProfileName)
    }

    // MARK: - Inspector & Streaming Logs

    public func openContainerInspector(_ container: DockerContainer, tab: DockerInspectorTab) {
        inspectedContainerRef = container
        inspectorInitialTab = tab
        inspectedDetails = nil
        loadInspect(for: container)
        startContainerLogStream(for: container)
    }

    public func closeContainerInspector() {
        stopLogStream()
        inspectedContainerRef = nil
        inspectedDetails = nil
        activeLogLines = []
        isLogPaused = false
    }

    public func openComposeLogs(_ stack: DockerComposeStack) {
        composeLogsStack = stack
        startComposeLogStream(for: stack)
    }

    public func closeComposeLogs() {
        stopLogStream()
        composeLogsStack = nil
        activeLogLines = []
        isLogPaused = false
    }

    public func loadInspect(for container: DockerContainer) {
        let profile = activeProfileName
        let docker = engine.dockerManager
        isLoadingInspect = true

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let details = try docker.inspectContainer(id: container.id, profile: profile)
                await MainActor.run { [weak self] in
                    self?.inspectedDetails = details
                    self?.isLoadingInspect = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.lastError = error.localizedDescription
                    self?.isLoadingInspect = false
                }
            }
        }
    }

    public func startContainerLogStream(for container: DockerContainer) {
        stopLogStream()
        activeLogLines = []
        bufferedPausedLogLines = []
        isLogPaused = false

        let profile = activeProfileName
        do {
            logStreamHandle = try engine.dockerManager.streamContainerLogs(
                containerID: container.id,
                tail: 200,
                profile: profile,
                onLine: { [weak self] line in
                    Task { @MainActor [weak self] in
                        self?.appendStreamedLogLine(line)
                    }
                },
                onExit: nil
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func startComposeLogStream(for stack: DockerComposeStack) {
        stopLogStream()
        activeLogLines = []
        bufferedPausedLogLines = []
        isLogPaused = false

        let profile = activeProfileName
        do {
            logStreamHandle = try engine.dockerManager.streamComposeLogs(
                stack: stack,
                tail: 200,
                profile: profile,
                onLine: { [weak self] line in
                    Task { @MainActor [weak self] in
                        self?.appendStreamedLogLine(line)
                    }
                },
                onExit: nil
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopLogStream() {
        logStreamHandle?.stop()
        logStreamHandle = nil
    }

    public func toggleLogPause() {
        isLogPaused.toggle()
        if !isLogPaused && !bufferedPausedLogLines.isEmpty {
            activeLogLines.append(contentsOf: bufferedPausedLogLines)
            bufferedPausedLogLines.removeAll()
            trimActiveLogLines()
        }
    }

    public func clearActiveLogs() {
        activeLogLines.removeAll()
        bufferedPausedLogLines.removeAll()
    }

    private func appendStreamedLogLine(_ line: String) {
        if isLogPaused {
            bufferedPausedLogLines.append(line)
            if bufferedPausedLogLines.count > 1000 {
                bufferedPausedLogLines.removeFirst(bufferedPausedLogLines.count - 1000)
            }
            return
        }
        activeLogLines.append(line)
        trimActiveLogLines()
    }

    private func trimActiveLogLines() {
        if activeLogLines.count > 2000 {
            activeLogLines.removeFirst(activeLogLines.count - 2000)
        }
    }

    // MARK: - Compose Actions

    public func composeUp(_ stack: DockerComposeStack, build: Bool = false) {
        let profile = activeProfileName
        runOperation(label: build ? "Building & starting '\(stack.name)'..." : "Starting Compose '\(stack.name)'...", target: .composeStack(stack.id)) { _, docker, emit in
            try docker.composeUp(stack: stack, build: build, profile: profile, onOutput: emit)
        } successToast: { "Compose '\(stack.name)' is up" }
    }

    public func composeStop(_ stack: DockerComposeStack) {
        let profile = activeProfileName
        runOperation(label: "Stopping Compose '\(stack.name)'...", target: .composeStack(stack.id)) { _, docker, emit in
            try docker.composeStop(stack: stack, profile: profile, onOutput: emit)
        } successToast: { "Compose '\(stack.name)' stopped" }
    }

    public func composeDown(_ stack: DockerComposeStack, removeVolumes: Bool = false) {
        let profile = activeProfileName
        runOperation(label: "Stopping & removing '\(stack.name)'...", target: .composeStack(stack.id)) { _, docker, emit in
            try docker.composeDown(stack: stack, removeVolumes: removeVolumes, profile: profile, onOutput: emit)
        } successToast: { "Compose '\(stack.name)' down" }
    }

    public func composeRestart(_ stack: DockerComposeStack) {
        let profile = activeProfileName
        runOperation(label: "Restarting Compose '\(stack.name)'...", target: .composeStack(stack.id)) { _, docker, emit in
            try docker.composeRestart(stack: stack, profile: profile, onOutput: emit)
        } successToast: { "Compose '\(stack.name)' restarted" }
    }

    public func composePull(_ stack: DockerComposeStack) {
        let profile = activeProfileName
        runOperation(label: "Pulling images for '\(stack.name)'...", target: .composeStack(stack.id)) { _, docker, emit in
            try docker.composePull(stack: stack, profile: profile, onOutput: emit)
        } successToast: { "Pulled images for '\(stack.name)'" }
    }

    public func composeUp(for site: DetectedSite) {
        guard let stack = composeStack(for: site) else { return }
        composeUp(stack)
    }

    public func composeDown(for site: DetectedSite) {
        guard let stack = composeStack(for: site) else { return }
        composeDown(stack)
    }

    // MARK: - Images / Volumes / Networks Actions

    public func pullImage(_ reference: String, completion: @escaping (Bool) -> Void) {
        let profile = activeProfileName
        runOperation(label: "Pulling image '\(reference)'...") { _, docker, emit in
            try docker.pullImage(reference: reference, profile: profile, onOutput: emit)
        } afterSuccess: {
            completion(true)
        } onError: {
            completion(false)
        } successToast: { "Pulled \(reference)" }
    }

    public func removeImage(_ image: DockerImage, force: Bool = false) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Removing image \(image.fullReference)...") { docker in
            try docker.removeImage(id: image.id, force: force, profile: profile)
        } toast: { "Removed \(image.fullReference)" }
    }

    public func pruneImages(all: Bool = false) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Pruning unused images...") { docker in
            _ = try docker.pruneImages(all: all, profile: profile)
        } toast: { "Pruned unused images" }
    }

    public func removeVolume(_ volume: DockerVolume) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Removing volume \(volume.name)...") { docker in
            try docker.removeVolume(name: volume.name, profile: profile)
        } toast: { "Removed volume \(volume.name)" }
    }

    public func pruneVolumes() {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Pruning unused volumes...") { docker in
            _ = try docker.pruneVolumes(profile: profile)
        } toast: { "Pruned unused volumes" }
    }

    public func removeNetwork(_ network: DockerNetwork) {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Removing network \(network.name)...") { docker in
            try docker.removeNetwork(id: network.id, profile: profile)
        } toast: { "Removed network \(network.name)" }
    }

    public func pruneNetworks() {
        let profile = activeProfileName
        runSimpleDockerAction(label: "Pruning unused networks...") { docker in
            _ = try docker.pruneNetworks(profile: profile)
        } toast: { "Pruned unused networks" }
    }

    // MARK: - Operation Runners

    private func runSimpleDockerAction(
        label: String,
        target: DockerOperationTarget? = nil,
        action: @escaping @Sendable (DockerManager) throws -> Void,
        toast: @escaping () -> String
    ) {
        lastError = nil
        isBusy = true
        activeOperationLabel = label
        activeOperationTarget = target
        let docker = engine.dockerManager

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try action(docker)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isBusy = false
                    self.activeOperationLabel = nil
                    self.activeOperationTarget = nil
                    self.refreshAll()
                    self.onToast?(toast(), "checkmark.circle.fill")
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isBusy = false
                    self.activeOperationLabel = nil
                    self.activeOperationTarget = nil
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    private func runOperation(
        label: String,
        target: DockerOperationTarget? = nil,
        work: @escaping @Sendable (ColimaManager, DockerManager, @escaping @Sendable (String) -> Void) throws -> Void,
        afterSuccess: (() -> Void)? = nil,
        onError: (() -> Void)? = nil,
        successToast: @escaping () -> String
    ) {
        lastError = nil
        isBusy = true
        activeOperationLabel = label
        activeOperationTarget = target
        operationLogs = [label]

        let colima = engine.colimaManager
        let docker = engine.dockerManager
        let logSink: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOperationLog(line)
            }
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try work(colima, docker, logSink)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isBusy = false
                    self.activeOperationLabel = nil
                    self.activeOperationTarget = nil
                    afterSuccess?()
                    self.refreshAll()
                    self.onToast?(successToast(), "checkmark.circle.fill")
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isBusy = false
                    self.activeOperationLabel = nil
                    self.activeOperationTarget = nil
                    self.lastError = error.localizedDescription
                    self.appendOperationLog("ERROR: \(error.localizedDescription)")
                    onError?()
                    self.refreshAll()
                }
            }
        }
    }

    private func appendOperationLog(_ line: String) {
        operationLogs.append(line)
        if operationLogs.count > 400 {
            operationLogs.removeFirst(operationLogs.count - 400)
        }
    }
}
