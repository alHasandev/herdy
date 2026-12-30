import AppKit
import HerdyCore
import SwiftUI

struct SitesView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var configSheet: ConfigSheet?

    private struct ConfigSheet: Identifiable {
        let id: DetectedSite.ID
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack {
                        Button {
                            pickDirectory { viewModel.addProjectFolder($0) }
                        } label: {
                            Label("Add Project Folder…", systemImage: "folder.badge.plus")
                        }
                        .help("Link only the selected folder as a single site")
                        Spacer()
                        Button("Park…") {
                            pickDirectory { viewModel.parkDirectory($0) }
                        }
                        .help("Add all projects inside a parent folder")
                    }
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Search sites or runtimes...", text: $viewModel.searchText)
                            .textFieldStyle(.plain)
                    }
                    .padding(7)
                    .background(Color.secondary.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            FilterPill(title: "All", selected: viewModel.selectedCategory == nil) {
                                viewModel.selectedCategory = nil
                            }
                            ForEach(RuntimeCategory.allCases, id: \.self) { category in
                                FilterPill(title: category.displayName, selected: viewModel.selectedCategory == category) {
                                    viewModel.selectedCategory = category
                                }
                            }
                        }
                    }
                }
                .padding(10)

                Divider()

                if viewModel.filteredSites.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.plus")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No Sites Detected")
                            .font(.headline)
                        Text("Add one project folder or park a parent folder to discover all its projects.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(viewModel.filteredSites, selection: $viewModel.selectedSiteID) { site in
                        SiteListRow(
                            site: site,
                            health: viewModel.siteHealth[site.id] ?? .pending,
                            httpPort: viewModel.config.httpPort,
                            httpsPort: viewModel.config.httpsPort
                        )
                        .tag(site.id)
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 280, idealWidth: 320)

            if let site = viewModel.selectedSite {
                SiteDetailView(viewModel: viewModel, site: site) {
                    configSheet = ConfigSheet(id: site.id)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Select a site to inspect or start")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $configSheet) { selection in
            SiteConfigSheetView(viewModel: viewModel, siteID: selection.id)
        }
    }

    private func pickDirectory(completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
        }
    }
}

private struct SiteConfigSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: AppViewModel
    let siteID: DetectedSite.ID

    var body: some View {
        Group {
            if let site = viewModel.sites.first(where: { $0.id == siteID }) {
                SiteConfigView(viewModel: viewModel, site: site)
                    .id(site.path)
            } else {
                VStack {
                    ContentUnavailableView("Site Unavailable", systemImage: "folder.badge.questionmark")
                    doneButton
                }
                .padding(20)
            }
        }
        .frame(width: 670, height: 560)
    }

    private var doneButton: some View {
        Button("Done") { dismiss() }
            .keyboardShortcut(.cancelAction)
    }
}

private struct FilterPill: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct SiteListRow: View {
    let site: DetectedSite
    let health: SiteHealthStatus
    let httpPort: Int
    let httpsPortValue: Int

    init(site: DetectedSite, health: SiteHealthStatus, httpPort: Int, httpsPort: Int) {
        self.site = site
        self.health = health
        self.httpPort = httpPort
        self.httpsPortValue = httpsPort
    }

    var body: some View {
        HStack(spacing: 10) {
            SiteHealthIndicator(status: health)
            Image(systemName: site.runtime.symbolName)
                .foregroundStyle(colorForRuntime(site.runtime.category))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(site.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if site.hasHerdyToml {
                        Text("herdy.toml")
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(site.urlString(httpPort: httpPort, httpsPort: httpsPortValue))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                Text(site.runtime.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                if site.runtime.usesPHPFPM {
                    Text("PHP \(site.phpVersion ?? "?")")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.blue)
                } else if site.runtime.usesReverseProxy {
                    Text(verbatim: ":\(site.port ?? 0)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct SiteDetailView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var viewModel: AppViewModel
    let site: DetectedSite
    let showConfigSheet: () -> Void

    @State private var showEnvironment = false
    @State private var editedCommand: String = ""
    @State private var editedPort: String = ""
    @State private var editedAPIPort: String = ""
    @State private var loadedSiteID: String = ""
    @State private var choosingServer = false
    @State private var quickConfigPlan: ViteQuickConfig.Plan?
    @State private var showQuickConfigConfirmation = false
    @State private var quickConfigStatus: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: site.runtime.symbolName)
                            .font(.title2)
                            .foregroundStyle(colorForRuntime(site.runtime.category))
                        SiteHealthIndicator(status: viewModel.siteHealth[site.id] ?? .pending)
                        Text(site.name)
                            .font(.title.bold())
                            .lineLimit(1)
                            .help(site.name)
                        Text(site.runtime.displayName)
                            .font(.caption.weight(.semibold))
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(colorForRuntime(site.runtime.category).opacity(0.15))
                            .foregroundStyle(colorForRuntime(site.runtime.category))
                            .clipShape(Capsule())

                        Spacer(minLength: 0)
                        siteActionsMenu
                    }

                    let url = site.urlString(httpPort: viewModel.config.httpPort, httpsPort: viewModel.config.httpsPort)
                    Button {
                        viewModel.openSiteInBrowser(site)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: site.https ? "lock.fill" : "lock.open")
                                .foregroundStyle(site.https ? .green : .orange)
                            Text(url)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "arrow.up.right.square")
                        }
                    }
                    .buttonStyle(.link)
                    .help(url)
                }

                Divider()

                Picker("Site details", selection: $showEnvironment) {
                    Text("Overview").tag(false)
                    Text("Environment").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if showEnvironment {
                    SiteEnvironmentView(viewModel: viewModel, site: site)
                        .id(site.id)
                } else {
                    overview
                }
            }
            .padding(20)
        }
        .onAppear { syncFields() }
        .onChange(of: site.id) { _, _ in syncFields() }
        .onChange(of: site.command) { old, new in
            if editedCommand == (old ?? "") { editedCommand = new ?? "" }
        }
        .onChange(of: site.port) { old, new in
            if editedPort == (old.map(String.init) ?? "") { editedPort = new.map(String.init) ?? "" }
        }
        .onChange(of: site.apiPort) { _, port in editedAPIPort = port.map(String.init) ?? "" }
        .onChange(of: site.path, initial: true) { _, _ in viewModel.reloadSiteScripts() }
        .alert("Apply Quick Config?", isPresented: $showQuickConfigConfirmation, presenting: quickConfigPlan) { plan in
            Button("Apply") { applyQuickConfig(plan) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text("""
            Update the dev script in \(plan.packagePath):
            \(plan.originalCommand) → \(plan.configuredCommand)

            Create \(plan.wrapperPath) to use Herdy's domain and upstream port when launched by Herdy.
            """)
        }
    }

    private var devServerControls: some View {
        let procState = viewModel.siteStates[site.id] ?? .stopped

        let validation: [String]
        if case .failed(let message) = procState, message.hasPrefix("Varlock validation failed\n") {
            validation = message.components(separatedBy: "\n")
        } else {
            validation = []
        }

        return GroupBox("Dev Server Process (Reverse Proxy)") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(procState.isRunning ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    if site.nativeProfile != nil, procState.isRunning,
                       let event = viewModel.logs.last(where: { $0.source == site.id && ($0.message.contains("[Degraded]") || $0.message.contains("[native] Ready")) }),
                       event.message.contains("[Degraded]") {
                        Text("Degraded").foregroundStyle(.orange).help(event.message)
                    }
                    if let title = validation.first {
                        Text(title).font(.callout.bold()).foregroundStyle(.red)
                    } else {
                        Text(procState.label).font(.callout.weight(.medium))
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if case .runningExternally = procState {
                            Button("Detach") {
                                viewModel.detachSite(site.id)
                            }
                            .help("Stop tracking this dev server in Herdy. The external server keeps running.")
                        }
                        if procState.isRunning {
                            Button("Restart") {
                                viewModel.restartSite(site.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.yellow)
                            Button("Stop", role: .destructive) {
                                viewModel.stopSite(site.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        } else if case .attachablePortConflict = procState {
                            Button("Start Server") {
                                viewModel.startSite(site.id)
                            }
                            Button("Take Over") {
                                viewModel.attachSite(site.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .help("Use the dev server already running for this project.")
                        } else {
                            Button("Start Server") {
                                viewModel.startSite(site.id)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .buttonStyle(.bordered)
                    .fixedSize(horizontal: true, vertical: false)
                }

                if !validation.isEmpty {
                    Text(validation.dropFirst().joined(separator: "\n"))
                        .font(.callout.monospaced())
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Button("Check Environment") { showEnvironment = true }
                        .buttonStyle(.link)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Command")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if [.javascript, .custom, .rust].contains(site.runtime.category) {
                            Button("Quick Config…") { choosingServer = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .sheet(isPresented: $choosingServer) {
                                    QuickConfigPanel(model: viewModel, site: site) {
                                        DispatchQueue.main.async { previewQuickConfig() }
                                    }
                                }
                        }
                    }
                    if let profile = site.nativeProfile {
                        Text(profile.services.joined(separator: " · ")).font(.caption)
                    }
                    if site.isLocalPilot {
                        Text("Pilot access is limited to this Mac. Public sharing is disabled.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !site.serviceCommands.isEmpty {
                        Text("Additional services in herdy.toml (\(site.serviceCommands.count))").font(.caption)
                    }
                    TextField("Command", text: $editedCommand, prompt: Text("e.g. bun run dev -- --port $PORT"))
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                    if let quickConfigStatus {
                        Text(quickConfigStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(site.apiPort == nil ? "Upstream Port (127.0.0.1)" : "Web Port (127.0.0.1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(site.apiPort == nil ? "Upstream Port" : "Web Port", text: $editedPort, prompt: Text("4100"))
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                        .frame(width: 88)
                        .disabled(site.isLocalPilot)
                }

                if site.apiPort != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("API Port (APP_PORT)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("API Port", text: $editedAPIPort, prompt: Text("Auto-detect"))
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.monospaced())
                            .frame(width: 88)
                        Text("Restart the site to apply port changes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        autoStartToggle.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        saveCommandButton
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        autoStartToggle
                        saveCommandButton.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .padding(6)
        }
    }

    private var siteOutputLogs: some View {
        let siteLogs = viewModel.logs.filter { $0.source == site.id }.suffix(40)
        return GroupBox("Site Output Logs") {
            if siteLogs.isEmpty {
                Text("No process output yet. Start the dev server to view live logs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(siteLogs)) { entry in
                            Text(entry.message)
                                .font(.caption.monospaced())
                                .foregroundStyle(entry.stream == .stderr ? .orange : .primary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                .frame(height: 170)
            }
        }
    }

    @ViewBuilder
    private var overview: some View {
        HStack {
            Text((viewModel.siteHealth[site.id] ?? .pending).label)
            Spacer()
            Text(site.healthRoute ?? "/up → /").font(.caption.monospaced())
            Button {
                viewModel.refreshSiteHealth(site.id, retryOnFailure: false)
            } label: {
                Label("Health Check", systemImage: "arrow.clockwise")
            }
            .disabled(site.healthRoute == "")
        }
        .foregroundStyle(.secondary)

        // Routing & HTTPS Settings
        GroupBox("Routing & Security") {
            VStack(alignment: .leading, spacing: 10) {
                InfoRow(label: "Project Path", value: site.path)
                InfoRow(label: "Document Root", value: site.resolvedDocumentRootPath)
                Toggle(
                    "Enable HTTPS (`tls internal`)",
                    isOn: Binding(
                        get: { site.https },
                        set: { viewModel.setSiteHTTPS(site.id, enabled: $0) }
                    )
                )

                if site.runtime.usesPHPFPM {
                    HStack {
                        Text("PHP Version")
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { site.phpVersion ?? viewModel.phpInstallations.first?.version ?? "" },
                                set: { newVal in
                                    viewModel.setSitePHPVersion(site.id, version: newVal.isEmpty ? nil : newVal)
                                }
                            )
                        ) {
                            ForEach(viewModel.phpInstallations) { php in
                                Text("PHP \(php.version) (\(php.fullVersion))").tag(php.version)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240)
                    }
                }
            }
            .padding(6)
        }

        if site.runtime.usesReverseProxy {
            devServerControls
            siteOutputLogs
        }

        SiteComposeQuickCard(viewModel: viewModel, docker: viewModel.docker, site: site)
    }

    private var autoStartToggle: some View {
        Toggle(
            "Auto-start with Herdy",
            isOn: Binding(
                get: { site.autoStart },
                set: { viewModel.setSiteAutoStart(site.id, enabled: $0) }
            )
        )
    }

    private var saveCommandButton: some View {
        Button(site.apiPort == nil ? "Save Command & Port" : "Save Command & Ports") {
            let web = editedPort.trimmingCharacters(in: .whitespacesAndNewlines)
            let api = editedAPIPort.trimmingCharacters(in: .whitespacesAndNewlines)
            let webPort = Int(web)
            let apiPort = Int(api)
            guard (web.isEmpty || webPort.map({ (1...65535).contains($0) }) == true),
                  (site.apiPort == nil || api.isEmpty || apiPort.map({ (1...65535).contains($0) }) == true)
            else {
                viewModel.lastError = "Enter a port between 1 and 65535, or leave it blank for automatic configuration."
                return
            }
            if let apiPort = apiPort ?? site.apiPort, apiPort == webPort {
                viewModel.lastError = "Web and API ports must be different."
                return
            }
            let command = !site.hasCustomCommand && editedCommand == site.command ? nil : editedCommand
            viewModel.saveSiteCommand(site.id, command: command, port: webPort, apiPort: apiPort)
            if viewModel.lastError == nil { quickConfigStatus = nil }
        }
        .buttonStyle(.borderedProminent)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var siteActionsMenu: some View {
        let scripts = viewModel.scripts(for: site)
        return Menu {
            Button {
                showConfigSheet()
            } label: {
                Label("Config Site…", systemImage: "slider.horizontal.3")
            }
            Button {
                viewModel.openAssistant(for: site)
            } label: {
                Label("Ask Assistant…", systemImage: "bubble.left.and.text.bubble.right")
            }
            Button {
                openWindow(id: "code-graph", value: site.id)
                NSApp.activate()
            } label: {
                Label("Project Explorer…", systemImage: "folder")
            }
            if !scripts.isEmpty {
                Menu {
                    ForEach(ProjectScript.Source.allCases, id: \.self) { source in
                        let entries = scripts.filter { $0.source == source }
                        if !entries.isEmpty {
                            Section(source.rawValue) {
                                ForEach(entries) { script in
                                    Button {
                                        viewModel.runSiteScript(script, at: site)
                                    } label: {
                                        Text(verbatim: script.name)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Label("Run Script", systemImage: "play")
                }
            }
            Menu {
                Button("Cloudflare Quick Tunnel") {
                    viewModel.startExpose(siteID: site.id, provider: .cloudflareQuick)
                    viewModel.selectedTab = .expose
                }
                Button("Tailscale Serve (Private)") {
                    viewModel.startExpose(siteID: site.id, provider: .tailscaleServe)
                    viewModel.selectedTab = .expose
                }
                Button("Tailscale Funnel (Public)") {
                    viewModel.startExpose(siteID: site.id, provider: .tailscaleFunnel)
                    viewModel.selectedTab = .expose
                }
            } label: {
                Label("Share", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(site.isLocalPilot)
            Button {
                if let siteLog = viewModel.discoveredLogFiles.first(where: { $0.sourceLabel == site.name }) {
                    viewModel.selectLogFile(siteLog.path)
                }
                viewModel.selectedTab = .logs
            } label: {
                Label("Logs", systemImage: "doc.text")
            }
            Button {
                viewModel.openInFinder(site.path)
            } label: {
                Label("Open in Finder", systemImage: "folder")
            }
            Button {
                viewModel.openInTerminal(site.path)
            } label: {
                Label("Open in Terminal", systemImage: "terminal")
            }
        } label: {
            Label("Site Actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Site Actions")
        .accessibilityLabel("Site Actions")
    }

    private func syncFields() {
        if loadedSiteID != site.id {
            loadedSiteID = site.id
            editedCommand = site.command ?? ""
            editedPort = site.port.map(String.init) ?? ""
            editedAPIPort = site.apiPort.map(String.init) ?? ""
            quickConfigStatus = nil
        }
    }

    private func previewQuickConfig() {
        viewModel.lastError = nil
        do {
            quickConfigPlan = try ViteQuickConfig.plan(projectPath: site.path)
            showQuickConfigConfirmation = true
        } catch {
            viewModel.lastError = error.localizedDescription
        }
    }

    private func applyQuickConfig(_ plan: ViteQuickConfig.Plan) {
        viewModel.lastError = nil
        do {
            try plan.apply()
            let running = viewModel.siteStates[site.id]?.isRunning == true
            quickConfigStatus = running
                ? "Quick Config applied. Restart the dev server to use it."
                : "Quick Config applied. Start the dev server to use it."
        } catch {
            viewModel.lastError = error.localizedDescription
        }
    }
}

struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .leading)
            Text(value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
            Spacer()
        }
    }
}

private func colorForRuntime(_ category: RuntimeCategory) -> Color {
    switch category {
    case .php: return .indigo
    case .javascript: return .yellow
    case .python: return .blue
    case .rust: return .orange
    case .staticSite: return .teal
    case .custom: return .purple
    }
}

private struct SiteHealthIndicator: View {
    let status: SiteHealthStatus

    private var color: Color {
        switch status {
        case .healthy: return .green
        case .unhealthy: return .red
        case .pending, .unavailable: return .orange
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .help(status.label)
            .accessibilityLabel(status.label)
    }
}

private struct SiteComposeQuickCard: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var docker: DockerViewModel
    let site: DetectedSite
    var body: some View {
        if let stack = docker.composeStack(for: site) {
            card(for: stack)
                .task(id: [docker.activeProfileName, site.id]) {
                    await docker.monitorSiteCompose(siteID: site.id)
                }
        }
    }

    private func card(for stack: DockerComposeStack) -> some View {
        GroupBox("Docker Compose") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        if docker.activeOperationTarget == .composeStack(stack.id) {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Circle()
                                .fill(stack.isRunning ? Color.green : Color.secondary.opacity(0.4))
                                .frame(width: 9, height: 9)
                        }
                    }
                    .frame(width: 14, height: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stack.primaryConfigFilenames.isEmpty ? "compose.yaml" : stack.primaryConfigFilenames)
                            .font(.callout.monospaced().weight(.medium))
                        Text(composeStatusText(stack))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if !docker.isActiveProfileRunning {
                        Button("Start Colima") {
                            docker.startActiveProfile()
                        }
                        .buttonStyle(.bordered)
                        .disabled(docker.isBusy)
                    } else if stack.isRunning {
                        Button("Down") {
                            docker.composeDown(for: site)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(docker.isBusy)
                    } else {
                        Button("Up") {
                            docker.composeUp(for: site)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(docker.isBusy)
                    }

                    Button("Open in Docker") {
                        viewModel.openDockerCompose(stackID: stack.id)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(6)
        }
    }

    private func composeStatusText(_ stack: DockerComposeStack) -> String {
        if !docker.isActiveProfileRunning {
            return "Colima VM '\(docker.activeProfileName)' is stopped"
        }
        if stack.activeServices != nil { return stack.displayStatus }
        if stack.totalCount > 0 {
            return "\(stack.runningCount)/\(stack.totalCount) containers running"
        }
        return stack.status.isEmpty ? "Not started" : stack.status
    }
}
