import HerdyCore
import SwiftUI

struct ServicesView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var showDiagnostics = false
    @State private var selectedCategory: ManagedServiceCategory? = nil
    @State private var deleteCandidate: ManagedServiceInstance? = nil
    @State private var editingService: ManagedServiceInstance? = nil
    @State private var showConnectionSheet = false
    @State private var editingClientConnection: DatabaseConnectionConfig? = nil
    @State private var prefillClientConnection: DatabaseConnectionConfig? = nil
    @State private var deleteClientConnectionCandidate: DatabaseConnectionConfig? = nil

    private var allExternalDetectedDatabases: [DetectedLocalDatabaseService] {
        viewModel.detectedLocalDatabases.filter { !$0.isManagedByHerdy }
    }

    private var unsavedDetectedDatabases: [DetectedLocalDatabaseService] {
        allExternalDetectedDatabases.filter { svc in
            !svc.isSaved(in: viewModel.config.databaseConnections)
                && (selectedCategory == nil || svc.engine.serviceCategory == selectedCategory)
        }
    }

    private var filteredServices: [ManagedServiceInstance] {
        viewModel.managedServices.filter { svc in
            selectedCategory == nil || svc.type.category == selectedCategory
        }
    }

    private var filteredClientConnections: [DatabaseConnectionConfig] {
        viewModel.config.databaseConnections.filter { conn in
            selectedCategory == nil || conn.engine.serviceCategory == selectedCategory
        }
    }

    private var showsDetectedLocalDatabases: Bool {
        !unsavedDetectedDatabases.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Managed Services")
                        .font(.title2.bold())
                    Text("Local databases, Redis, Reverb/Centrifugo, search, and Local (MinIO/RustFS) or Online S3 storage.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showDiagnostics = true
                } label: {
                    let count = viewModel.serviceFindings.filter(\.review).count
                    Label(count == 0 ? "Diagnostics" : "Diagnostics (\(count))", systemImage: "stethoscope")
                }
                .help("Service Diagnostics & Cleanup")
                .sheet(isPresented: $showDiagnostics) {
                    ServiceDiagnosticsView(model: viewModel)
                }
                Button {
                    viewModel.refreshDetectedLocalDatabases()
                } label: {
                    Label("Scan Local DBs", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.bordered)
                Button {
                    viewModel.showAddServiceSheet = true
                } label: {
                    Label("Add Service", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let totalCount = viewModel.managedServices.count + viewModel.config.databaseConnections.count
                    CategoryPill(title: "All (\(totalCount))", selected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    ForEach(ManagedServiceCategory.allCases, id: \.self) { cat in
                        let managedCount = viewModel.managedServices.filter { $0.type.category == cat }.count
                        let clientCount = viewModel.config.databaseConnections.filter { $0.engine.serviceCategory == cat }.count
                        CategoryPill(title: "\(cat.displayName) (\(managedCount + clientCount))", selected: selectedCategory == cat) {
                            selectedCategory = cat
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            Divider()

            if filteredServices.isEmpty && filteredClientConnections.isEmpty && !showsDetectedLocalDatabases {
                VStack(spacing: 14) {
                    Image(systemName: "cylinder.split.1x2")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text((viewModel.managedServices.isEmpty && viewModel.config.databaseConnections.isEmpty) ? "No Managed Services Added" : "No Services in This Category")
                        .font(.headline)
                    Text("Click Add Service for 1-click local installation & setup of MySQL, PostgreSQL, Redis, Reverb, Centrifugo, Meilisearch, Typesense, MinIO, RustFS, or Online S3 (AWS, R2, Spaces, etc.).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    Button {
                        viewModel.showAddServiceSheet = true
                    } label: {
                        Label("Add Your First Service", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if showsDetectedLocalDatabases {
                            DetectedLocalDatabasesSection(
                                services: unsavedDetectedDatabases,
                                onRefresh: { viewModel.refreshDetectedLocalDatabases() },
                                onAddConnection: { svc in
                                    editingClientConnection = nil
                                    prefillClientConnection = svc.toConnectionConfig(id: UUID().uuidString)
                                    showConnectionSheet = true
                                }
                            )
                        }

                        ForEach(filteredClientConnections) { connection in
                            ClientOnlyDatabaseCard(
                                viewModel: viewModel,
                                dbViewModel: dbViewModel,
                                openWindow: openWindow,
                                connection: connection,
                                matchedDetected: allExternalDetectedDatabases.first(where: { $0.matchesSavedConnection(connection) }),
                                onEditRequested: {
                                    editingClientConnection = connection
                                    prefillClientConnection = nil
                                    showConnectionSheet = true
                                },
                                onDeleteRequested: {
                                    deleteClientConnectionCandidate = connection
                                }
                            )
                        }

                        ForEach(filteredServices) { instance in
                            ManagedServiceCard(
                                viewModel: viewModel,
                                dbViewModel: dbViewModel,
                                openWindow: openWindow,
                                instance: instance,
                                state: viewModel.serviceStates[instance.id] ?? .stopped,
                                conflictingLocalDB: instance.isRemote ? nil : allExternalDetectedDatabases.first(where: { $0.port == instance.port }),
                                onEditRequested: { editingService = instance },
                                onDeleteRequested: { deleteCandidate = instance }
                            )
                        }
                    }
                    .padding(20)
                }
            }
        }
        .sheet(isPresented: $viewModel.showAddServiceSheet) {
            AddServiceSheetView(
                viewModel: viewModel,
                initialCategory: selectedCategory
            )
        }
        .sheet(item: $editingService) { svc in
            AddServiceSheetView(viewModel: viewModel, editingInstance: svc)
        }
        .sheet(isPresented: $showConnectionSheet, onDismiss: {
            editingClientConnection = nil
            prefillClientConnection = nil
        }) {
            DBConnectionSheetView(
                dbViewModel: dbViewModel,
                appViewModel: viewModel,
                existing: editingClientConnection,
                prefill: prefillClientConnection
            )
        }
        .confirmationDialog(
            "Remove \(deleteClientConnectionCandidate?.name ?? "Connection")?",
            isPresented: Binding(
                get: { deleteClientConnectionCandidate != nil },
                set: { if !$0 { deleteClientConnectionCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let conn = deleteClientConnectionCandidate {
                Button("Remove Saved Connection", role: .destructive) {
                    dbViewModel.disconnect(conn.id)
                    dbViewModel.deleteSSHCredentials(for: conn.id)
                    viewModel.deleteDatabaseConnection(id: conn.id)
                    deleteClientConnectionCandidate = nil
                }
                Button("Cancel", role: .cancel) {
                    deleteClientConnectionCandidate = nil
                }
            }
        } message: {
            Text("Removing this Client Only connection only deletes the saved connection from Herdy. The external database server and its data are not affected.")
        }
        .confirmationDialog(
            "Remove \(deleteCandidate?.name ?? "Service")?",
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let svc = deleteCandidate {
                if svc.isRemote {
                    Button("Remove Remote Storage", role: .destructive) {
                        viewModel.removeManagedService(svc.id, purgeData: false)
                        deleteCandidate = nil
                    }
                } else if svc.usesCustomDataDirectory {
                    Button("Remove Service (Keep External Data)") {
                        viewModel.removeManagedService(svc.id, purgeData: false)
                        deleteCandidate = nil
                    }
                } else {
                    Button("Remove Service Only") {
                        viewModel.removeManagedService(svc.id, purgeData: false)
                        deleteCandidate = nil
                    }
                    Button("Remove & Delete Data Directory", role: .destructive) {
                        viewModel.removeManagedService(svc.id, purgeData: true)
                        deleteCandidate = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    deleteCandidate = nil
                }
            }
        } message: {
            if deleteCandidate?.isRemote == true {
                Text("Removing this online storage profile only deletes its saved configuration from Herdy. Your remote bucket and files are not affected.")
            } else if deleteCandidate?.usesCustomDataDirectory == true {
                Text("This service points to an external data directory. Removing it from Herdy will never delete your external data.")
            } else {
                Text("Choose whether to keep or erase the isolated data directory.")
            }
        }
    }
}

private struct DetectedLocalDatabasesSection: View {
    let services: [DetectedLocalDatabaseService]
    let onRefresh: () -> Void
    let onAddConnection: (DetectedLocalDatabaseService) -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.mint)
                    Text("Detected Active Local Databases")
                        .font(.headline)
                    Text("(\(services.count))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Re-scan active local databases")
                }

                Text("External database servers currently running on this Mac. Click + to configure and add as a Client Only connection without port conflicts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(services) { svc in
                    HStack(spacing: 10) {
                        Image(systemName: svc.engine.symbolName)
                            .foregroundStyle(.mint)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(svc.engine.displayName) · \(svc.source)")
                                    .font(.callout.weight(.semibold))
                                Text(verbatim: "\(svc.host):\(svc.port)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Text("PID \(svc.pid)")
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            if let dir = svc.dataDirectory {
                                Text("Data: \(dir)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        Button {
                            onAddConnection(svc)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help("Add as Client Only connection")
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(6)
        }
    }
}

private struct ClientOnlyDatabaseCard: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let openWindow: OpenWindowAction
    let connection: DatabaseConnectionConfig
    let matchedDetected: DetectedLocalDatabaseService?
    let onEditRequested: () -> Void
    let onDeleteRequested: () -> Void

    @State private var showEnvPreview = false
    @State private var isOpeningCLI = false

    private var activeTunnelPort: Int? {
        dbViewModel.activeSSHTunnelPorts[connection.id]
    }

    private var statusDotColor: Color {
        if connection.usesSSHTunnel {
            return activeTunnelPort != nil ? .green : .blue
        }
        if matchedDetected != nil {
            return .green
        }
        return DetectedLocalDatabaseService.isLocalHost(connection.host) ? .secondary.opacity(0.4) : .blue
    }

    private var statusLabel: String {
        if let ssh = connection.sshTunnel, ssh.isActive {
            if let localPort = activeTunnelPort {
                return "SSH Tunnel · :\(localPort)"
            }
            return "SSH · \(ssh.summaryLabel)"
        }
        if let det = matchedDetected {
            return "Running · \(det.source) (PID \(det.pid))"
        }
        return DetectedLocalDatabaseService.isLocalHost(connection.host) ? "Offline" : "External"
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: connection.engine.symbolName)
                        .font(.title3)
                        .foregroundStyle(.mint)
                        .frame(width: 26)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(connection.name)
                                .font(.headline)
                            Text(connection.engine.serviceCategory.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.14))
                                .clipShape(Capsule())
                            Text("Client Only")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.mint.opacity(0.16))
                                .foregroundStyle(.mint)
                                .clipShape(Capsule())
                            if connection.usesSSHTunnel {
                                Text("SSH")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.teal.opacity(0.16))
                                    .foregroundStyle(.teal)
                                    .clipShape(Capsule())
                            }
                            Text(connection.engine.displayName)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 12) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(statusDotColor)
                                    .frame(width: 8, height: 8)
                                Text(statusLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if let ssh = connection.sshTunnel, ssh.isActive {
                                Text(verbatim: "\(connection.host):\(connection.port) via \(ssh.summaryLabel)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(verbatim: "\(connection.host):\(connection.port)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }

                            if let dir = matchedDetected?.dataDirectory {
                                Text("Data: \(dir)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else if !connection.defaultDatabase.isEmpty {
                                Text("DB: \(connection.defaultDatabase)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else if connection.engine == .redis {
                                Text("DB \(connection.redisDB)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer()
                }

                Divider()

                HStack(spacing: 10) {
                    Button {
                        NSApp.activate(ignoringOtherApps: true)
                        openWindow(id: "herdy-db")
                        dbViewModel.openSavedConnection(connection)
                    } label: {
                        Label("Herdy DB", systemImage: "tablecells")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Open in Herdy DB viewer & editor")

                    Button {
                        if connection.usesSSHTunnel {
                            isOpeningCLI = true
                            Task {
                                defer { isOpeningCLI = false }
                                do {
                                    let resolved = try await dbViewModel.openTunnelForCLI(connection)
                                    viewModel.openDatabaseConnectionCLI(resolved)
                                } catch {
                                    viewModel.lastError = error.localizedDescription
                                }
                            }
                        } else {
                            viewModel.openDatabaseConnectionCLI(connection)
                        }
                    } label: {
                        if isOpeningCLI {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Open CLI", systemImage: "terminal")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isOpeningCLI)

                    CopyEnvButton {
                        viewModel.copyDatabaseConnectionEnv(connection, activeTunnelPort: activeTunnelPort)
                    }

                    Button(showEnvPreview ? "Hide .env" : "Preview .env") {
                        showEnvPreview.toggle()
                    }
                    .controlSize(.small)

                    Spacer()

                    Button {
                        onEditRequested()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .buttonStyle(.borderless)
                    .help("Edit connection configuration")

                    Button(role: .destructive) {
                        onDeleteRequested()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove saved connection")
                }

                if showEnvPreview {
                    Text(ServiceCatalog.envSnippet(for: connection, activeTunnelPort: activeTunnelPort))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(8)
        }
    }
}

private struct ManagedServiceCard: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let openWindow: OpenWindowAction
    let instance: ManagedServiceInstance
    let state: ProcessState
    let conflictingLocalDB: DetectedLocalDatabaseService?
    let onEditRequested: () -> Void
    let onDeleteRequested: () -> Void

    @State private var showEnvPreview = false

    private var supportsHerdyDB: Bool {
        instance.type == .mysql || instance.type == .postgresql || instance.type == .redis
    }

    private var supportsCustomDataDirBadge: Bool {
        instance.type == .mysql || instance.type == .postgresql || instance.type == .redis
    }

    private var isInstalled: Bool {
        if instance.type == .reverb && instance.reverbMode == "standalone" {
            return viewModel.standaloneReverbProvisioned
        }
        return viewModel.serviceAvailability[instance.type]?.installed == true
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: instance.type.symbolName)
                        .font(.title3)
                        .foregroundStyle(instance.isRemote ? Color.blue : Color.accentColor)
                        .frame(width: 26)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(instance.name)
                                .font(.headline)
                            Text(instance.type.category.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.14))
                                .clipShape(Capsule())
                            if instance.isRemote {
                                Text(instance.remoteStorageProvider.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.14))
                                    .foregroundStyle(.blue)
                                    .clipShape(Capsule())
                            }
                            if let ver = instance.version, !ver.isEmpty {
                                Text("v\(ver)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if instance.type == .reverb {
                                Text(instance.reverbMode == "project" ? "Project: \(instance.linkedSiteID ?? "-")" : "Standalone")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.blue)
                            }
                        }

                        if instance.isRemote {
                            let probe = viewModel.remoteProbeResults[instance.id]
                            let dotColor: Color = {
                                guard let probe else { return .blue }
                                if probe.reachable && probe.authenticated { return .green }
                                return probe.reachable ? .orange : .red
                            }()

                            HStack(spacing: 12) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 8, height: 8)
                                    Text("Cloud / Remote")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Text(instance.endpointDisplaySummary)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Text("Region: \(instance.remoteRegion)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }

                            if let probe {
                                Text(probe.summary)
                                    .font(.caption2)
                                    .foregroundStyle((probe.reachable && probe.authenticated) ? .green : (probe.reachable ? .orange : .red))
                                    .lineLimit(1)
                            }
                        } else {
                            HStack(spacing: 12) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(state.isRunning ? Color.green : Color.secondary.opacity(0.4))
                                        .frame(width: 8, height: 8)
                                    Text(state.label)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Text(verbatim: "127.0.0.1:\(instance.port)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)

                                if let cPort = instance.consolePort {
                                    Text("Console :\(String(cPort))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                if supportsCustomDataDirBadge {
                                    Text(instance.usesCustomDataDirectory
                                         ? "Custom Data: \(instance.customDataDirectory ?? "")"
                                         : "Isolated Data")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(instance.usesCustomDataDirectory ? .blue : .secondary)
                                        .lineLimit(1)
                                }
                            }

                            if !state.isRunning, let conflict = conflictingLocalDB {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                    Text("Port \(String(conflict.port)) in use by \(conflict.source) \(conflict.processName) (PID \(conflict.pid))")
                                        .font(.caption2)
                                }
                                .foregroundStyle(.orange)
                            }
                        }
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        if instance.isRemote {
                            let isTesting = viewModel.testingRemoteServiceIDs.contains(instance.id)
                            Button {
                                viewModel.testRemoteStorageConnection(instance)
                            } label: {
                                if isTesting {
                                    HStack(spacing: 4) {
                                        ProgressView().controlSize(.small)
                                        Text("Testing...")
                                    }
                                } else {
                                    Label("Test Connection", systemImage: "network")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isTesting)
                        } else if !isInstalled {
                            Button {
                                viewModel.installManagedServiceBinary(instance.type)
                            } label: {
                                Label("Install", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                            .disabled(viewModel.isMutatingService)
                        } else if state.isRunning {
                            Button("Restart") {
                                viewModel.restartManagedService(instance.id)
                            }
                            .controlSize(.small)
                            .disabled(viewModel.isMutatingService)

                            Button("Stop") {
                                viewModel.stopManagedService(instance.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)
                        } else {
                            Button("Start") {
                                viewModel.startManagedService(instance.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(viewModel.isMutatingService)
                        }
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    if ServiceCatalog.webUIURL(for: instance) != nil {
                        Button {
                            viewModel.openServiceWebUI(instance)
                        } label: {
                            Label(instance.isRemote ? "Dashboard" : "Web UI", systemImage: "safari")
                        }
                        .controlSize(.small)
                        .disabled(!instance.isRemote && !state.isRunning)
                    }

                    if supportsHerdyDB {
                        Button {
                            NSApp.activate(ignoringOtherApps: true)
                            openWindow(id: "herdy-db")
                            dbViewModel.openManagedService(instance)
                        } label: {
                            Label("Herdy DB", systemImage: "tablecells")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help("Open in Herdy DB viewer & editor")
                    }

                    if ServiceCatalog.cliCommand(for: instance) != nil {
                        Button {
                            viewModel.openServiceCLI(instance)
                        } label: {
                            Label("Open CLI", systemImage: "terminal")
                        }
                        .controlSize(.small)
                        .disabled(!state.isRunning)
                    }

                    CopyEnvButton {
                        viewModel.copyServiceEnv(instance)
                    }

                    Button(showEnvPreview ? "Hide .env" : "Preview .env") {
                        showEnvPreview.toggle()
                    }
                    .controlSize(.small)

                    Spacer()

                    if !instance.isRemote {
                        Toggle(
                            "Auto-start",
                            isOn: Binding(
                                get: { instance.autoStart },
                                set: { viewModel.toggleManagedServiceAutoStart(instance.id, enabled: $0) }
                            )
                        )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(viewModel.isMutatingService || !isInstalled)
                    }

                    Button {
                        onEditRequested()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!instance.isRemote && state.isRunning)
                    .help((!instance.isRemote && state.isRunning) ? "Stop service to edit port, data directory, or credentials" : "Edit service configuration")

                    Button(role: .destructive) {
                        onDeleteRequested()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove service")
                }

                if showEnvPreview {
                    Text(ServiceCatalog.envSnippet(for: instance))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(8)
        }
    }
}

private struct CopyEnvButton: View {
    let action: () -> Void

    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>? = nil

    var body: some View {
        Button {
            action()
            resetTask?.cancel()
            withAnimation(.easeInOut(duration: 0.15)) {
                didCopy = true
            }
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.8))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    didCopy = false
                }
            }
        } label: {
            if didCopy {
                Label("Copied", systemImage: "checkmark")
                    .foregroundStyle(.green)
            } else {
                Label("Copy .env", systemImage: "doc.on.doc")
            }
        }
        .controlSize(.small)
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }
}

private struct CategoryPill: View {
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
