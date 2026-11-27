import AppKit
import Foundation
import HerdyCore
import SwiftUI

public enum SidebarTab: String, CaseIterable, Identifiable {
    case sites = "Sites"
    case php = "PHP"
    case services = "Services"
    case logs = "Logs"
    case settings = "Settings"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .sites: return "globe"
        case .php: return "chevron.left.forwardslash.chevron.right"
        case .services: return "server.rack"
        case .logs: return "doc.text.magnifyingglass"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var selectedTab: SidebarTab = .sites
    @Published public var sites: [DetectedSite] = []
    @Published public var phpInstallations: [PHPInstallation] = []
    @Published public var config: HerdyConfig = HerdyConfig()
    @Published public var diagnostics: EnvironmentDiagnostics?
    @Published public var logs: [LogEntry] = []
    @Published public var siteStates: [String: ProcessState] = [:]

    @Published public var dnsRunning: Bool = false
    @Published public var caddyRunning: Bool = false
    @Published public var activeFPMPools: Set<String> = []
    @Published public var lastError: String?

    @Published public var requirements: [RequirementStatus] = []
    @Published public var isInstallingDependencies: Bool = false
    @Published public var installProgressLines: [String] = []
    @Published public var showOnboardingSheet: Bool = false

    @Published public var searchText: String = ""
    @Published public var selectedCategory: RuntimeCategory? = nil
    @Published public var selectedSiteID: String? = nil

    private var hasEvaluatedInitialOnboarding = false
    private let engine: HerdyEngine

    public init() {
        do {
            self.engine = try HerdyEngine()
        } catch {
            fatalError("Failed to initialize HerdyEngine: \(error)")
        }

        syncFromEngine()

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
                self?.siteStates[siteId] = state
            }
        }
        engine.onLogAppended = { [weak self] entry in
            Task { @MainActor in
                guard let self else { return }
                self.logs.append(entry)
                if self.logs.count > 800 {
                    self.logs.removeFirst(self.logs.count - 800)
                }
            }
        }

        refreshDiagnostics()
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
        CaddyManager.generateCaddyfile(config: config, sites: sites, phpManager: engine.phpManager)
    }

    public var setupInstructions: String {
        Diagnostics.setupInstructions(config: config, caddyPath: diagnostics?.caddyPath)
    }

    public var herdyHomePath: String {
        engine.paths.rootDir.path
    }

    public func syncFromEngine() {
        config = engine.config
        sites = engine.sites
        phpInstallations = engine.phpInstallations
        logs = engine.logs()
        siteStates = engine.supervisor.allStates()
        syncServiceStates()
        if selectedSiteID == nil || !sites.contains(where: { $0.id == selectedSiteID }) {
            selectedSiteID = sites.first?.id
        }
    }

    public func syncServiceStates() {
        dnsRunning = engine.dnsServer.isRunning
        caddyRunning = engine.caddyManager.isRunning
        activeFPMPools = engine.phpManager.runningVersions()
    }

    public func refreshAll() {
        engine.refresh()
        syncFromEngine()
        refreshDiagnostics()
    }

    public func refreshDiagnostics() {
        let eng = engine
        Task.detached(priority: .utility) {
            let diag = eng.runDiagnostics()
            let reqs = DependencyInstaller.checkRequirements(
                config: eng.config,
                caddyManager: eng.caddyManager,
                phpManager: eng.phpManager
            )
            await MainActor.run {
                self.diagnostics = diag
                self.requirements = reqs
                if !self.hasEvaluatedInitialOnboarding {
                    self.hasEvaluatedInitialOnboarding = true
                    if diag.caddyPath == nil {
                        self.showOnboardingSheet = true
                    }
                }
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

    public func startAllServices() {
        lastError = nil
        do {
            try engine.startCoreServices()
            syncServiceStates()
            refreshDiagnostics()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopAllServices() {
        lastError = nil
        engine.stopCoreServices()
        syncServiceStates()
        refreshDiagnostics()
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
        do {
            try engine.startSite(siteId)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func stopSite(_ siteId: String) {
        engine.stopSite(siteId)
    }

    public func restartSite(_ siteId: String) {
        lastError = nil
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

    public func setSitePHPVersion(_ siteId: String, version: String?) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteId) { $0.phpVersion = version }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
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

    public func setSiteAutoStart(_ siteId: String, enabled: Bool) {
        lastError = nil
        do {
            try engine.updateSiteOverride(siteName: siteId) { $0.autoStart = enabled }
            syncFromEngine()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func saveSiteCommand(_ siteId: String, command: String?, port: Int?) {
        lastError = nil
        do {
            let trimmed = command?.trimmingCharacters(in: .whitespacesAndNewlines)
            try engine.updateSiteOverride(siteName: siteId) {
                $0.command = (trimmed?.isEmpty == false) ? trimmed : nil
                $0.port = port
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

    public func updateNetworkSettings(tld: String, dnsPort: Int, httpPort: Int, httpsPort: Int, caddyPath: String?) {
        lastError = nil
        do {
            let cleanTld = tld.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            let cleanCaddy = caddyPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            try engine.updateConfig {
                $0.tld = cleanTld.isEmpty ? "test" : cleanTld
                $0.dnsPort = dnsPort
                $0.httpPort = httpPort
                $0.httpsPort = httpsPort
                $0.caddyBinaryPath = (cleanCaddy?.isEmpty == false) ? cleanCaddy : nil
            }
            syncFromEngine()
            refreshDiagnostics()
        } catch {
            lastError = error.localizedDescription
        }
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

    public func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func phpSocketPath(for version: String) -> String {
        engine.phpManager.socketPath(for: version)
    }

    public func shutdown() {
        engine.shutdown()
    }
}
