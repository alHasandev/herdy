import AppKit
import HerdyCore
import SwiftUI

struct AddServiceSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    var editingInstance: ManagedServiceInstance? = nil
    var initialCategory: ManagedServiceCategory? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var selectedType: ManagedServiceType
    @State private var customName: String = ""
    @State private var selectedVersion: String = ""
    @State private var selectedBinaryID: String = ""
    @State private var uninstallCandidate: ServiceUninstallPlan?
    @State private var portInput: String
    @State private var consolePortInput: String
    @State private var autoStart: Bool = false

    init(
        viewModel: AppViewModel,
        editingInstance: ManagedServiceInstance? = nil,
        initialCategory: ManagedServiceCategory? = nil
    ) {
        self.viewModel = viewModel
        self.editingInstance = editingInstance
        self.initialCategory = initialCategory
        let resolvedType = editingInstance?.type ?? ServiceCatalog.defaultServiceType(
            for: initialCategory,
            availability: viewModel.serviceAvailability
        )
        _selectedType = State(initialValue: resolvedType)
        _portInput = State(initialValue: String(resolvedType.defaultPort))
        _consolePortInput = State(initialValue: resolvedType.defaultConsolePort.map(String.init) ?? "")
    }

    // Data directory & DB credentials
    @State private var useCustomDataDir: Bool = false
    @State private var customDataDir: String = ""
    @State private var discoveredDataDirs: [DiscoveredDataDirectory] = []
    @State private var dbUser: String = "root"
    @State private var dbPassword: String = ""
    @State private var userEditedDBUser: Bool = false

    // Reverb options
    @State private var reverbMode: String = "project"
    @State private var linkedSiteID: String = ""

    // Remote S3 options
    @State private var remoteProvider: RemoteStorageProvider = .cloudflareR2
    @State private var remoteEndpoint: String = ""
    @State private var remoteRegion: String = RemoteStorageProvider.cloudflareR2.defaultRegion
    @State private var remoteBucket: String = ""
    @State private var remoteAccessKey: String = ""
    @State private var remoteSecretKey: String = ""
    @State private var remotePublicURL: String = ""
    @State private var remoteConsoleURL: String = ""
    @State private var remoteUsePathStyle: Bool = false
    @State private var isTestingRemoteConnection: Bool = false
    @State private var remoteProbeResult: RemoteStorageProbeResult? = nil
    @State private var isHydratingForm: Bool = false

    private var isEditing: Bool {
        editingInstance != nil
    }

    private var isRemoteSelected: Bool {
        selectedType.isRemote
    }

    private var supportsDataDirectoryAndAuth: Bool {
        selectedType == .mysql || selectedType == .postgresql
    }

    private var supportsCustomDataDirectory: Bool {
        selectedType == .mysql || selectedType == .postgresql || selectedType == .redis
    }

    private var laravelSites: [DetectedSite] {
        viewModel.sites.filter { $0.runtime == .laravel || $0.runtime.usesPHPFPM }
    }

    private var availability: ServiceAvailability? {
        viewModel.serviceAvailability[selectedType]
    }

    private var needsInstall: Bool {
        if selectedType.isRemote {
            return false
        }
        if selectedType == .reverb && reverbMode == "standalone" {
            return !viewModel.standaloneReverbProvisioned
        }
        return availability?.installed != true
    }

    private var selectedBinary: ServiceBinaryVersion? {
        let versions = availability?.versions ?? []
        return versions.first { $0.id == selectedBinaryID }
            ?? versions.first { $0.version == selectedVersion }
            ?? versions.first
    }

    private var uninstallPlan: ServiceUninstallPlan? {
        if selectedType == .reverb && reverbMode != "standalone" { return nil }
        return viewModel.managedServiceUninstallPlan(for: selectedType, binary: selectedBinary)
    }

    private var activePortConflict: DetectedLocalDatabaseService? {
        guard !selectedType.isRemote, let port = Int(portInput) else { return nil }
        return viewModel.detectedLocalDatabases.first { !$0.isManagedByHerdy && $0.port == port }
    }

    private var isFormInvalid: Bool {
        if selectedType == .remoteS3 {
            if remoteProvider.requiresCustomEndpoint && remoteEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            if remoteRegion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            return false
        }
        if selectedType == .reverb && reverbMode == "project" && laravelSites.isEmpty {
            return true
        }
        if supportsCustomDataDirectory && useCustomDataDir && customDataDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditing ? "Edit Managed Service" : "Add Managed Service")
                        .font(.title2.bold())
                    Text(isEditing
                         ? (isRemoteSelected
                            ? "Update remote S3 provider, endpoint, bucket, or credentials."
                            : "Adjust port, data directory, or credentials while the service is stopped.")
                         : "One-click local services or online S3-compatible storage (AWS S3, Cloudflare R2, Spaces, B2, etc.).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            HStack(alignment: .top, spacing: 16) {
                // Left: Service Catalog grouped by category
                ScrollViewReader { proxy in
                    List(selection: $selectedType) {
                        ForEach(ManagedServiceCategory.allCases, id: \.self) { category in
                            Section(category.displayName) {
                                ForEach(category.serviceTypes) { type in
                                    let installed = viewModel.serviceAvailability[type]?.installed == true
                                    HStack {
                                        Image(systemName: type.symbolName)
                                            .foregroundStyle(type.isRemote ? Color.blue : .secondary)
                                        Text(type.displayName)
                                        Spacer()
                                        Circle()
                                            .fill(type.isRemote ? Color.blue : (installed ? Color.green : Color.orange))
                                            .frame(width: 7, height: 7)
                                    }
                                    .tag(type)
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .frame(width: 210, height: 390)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .disabled(isEditing || viewModel.isMutatingService)
                    .opacity(isEditing ? 0.65 : 1.0)
                    .onAppear {
                        proxy.scrollTo(selectedType.id, anchor: .center)
                    }
                }

                // Right: Configuration form
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(selectedType.displayName)
                                .font(.title3.bold())
                            Spacer()
                            if selectedType.isRemote {
                                Text("Cloud / Remote")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.blue.opacity(0.15))
                                    .foregroundStyle(.blue)
                                    .clipShape(Capsule())
                            } else {
                                Text(needsInstall ? "Not Installed" : "Installed")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background((needsInstall ? Color.orange : Color.green).opacity(0.15))
                                    .foregroundStyle(needsInstall ? .orange : .green)
                                    .clipShape(Capsule())
                            }
                        }

                        Text(ServiceCatalog.description(for: selectedType))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if selectedType == .remoteS3 {
                            remoteStorageFormFields
                        } else {
                            if let avail = availability, avail.versions.count > 1 {
                                Picker("Version", selection: Binding(
                                    get: { selectedBinary?.id ?? "" },
                                    set: { id in
                                        selectedBinaryID = id
                                        selectedVersion = avail.versions.first { $0.id == id }?.version ?? ""
                                    }
                                )) {
                                    ForEach(avail.versions, id: \.id) { ver in
                                        Text("\(ver.version) (\(ver.source))").tag(ver.id)
                                    }
                                }
                            }

                            if selectedType != .reverb, let binary = selectedBinary {
                                Text(binary.executablePath)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }

                            if selectedType == .reverb {
                                Picker("Reverb Mode", selection: $reverbMode) {
                                    Text("Project-linked (`php artisan reverb:start`)").tag("project")
                                    Text("Standalone Shared Runtime").tag("standalone")
                                }
                                .pickerStyle(.radioGroup)

                                if reverbMode == "project" {
                                    if laravelSites.isEmpty {
                                        Text("No Laravel/PHP site found. Switch to Standalone Shared or park a Laravel project first.")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    } else {
                                        Picker("Laravel Site", selection: $linkedSiteID) {
                                            ForEach(laravelSites) { site in
                                                Text("\(site.name) (\(site.domain))").tag(site.id)
                                            }
                                        }
                                    }
                                }
                            }

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Display Name (optional)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    TextField(selectedType.displayName, text: $customName)
                                        .textFieldStyle(.roundedBorder)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Port")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    TextField("Port", text: $portInput)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.callout.monospaced())
                                        .frame(width: 90)
                                }

                                if selectedType.defaultConsolePort != nil {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Console Port")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        TextField("Console", text: $consolePortInput)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.callout.monospaced())
                                            .frame(width: 95)
                                    }
                                }
                            }

                            if let conflict = activePortConflict {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    Text("Port \(String(conflict.port)) is currently used by \(conflict.source) \(conflict.processName) (PID \(conflict.pid)). Choose another port or stop it before starting.")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }

                            if supportsCustomDataDirectory {
                                Divider().padding(.vertical, 2)

                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Data Directory")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)

                                    Picker("Data Directory Mode", selection: $useCustomDataDir) {
                                        Text("Isolated (Herdy Default)").tag(false)
                                        Text("Use Existing / Custom Directory").tag(true)
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)

                                    if useCustomDataDir {
                                        if !discoveredDataDirs.isEmpty {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("Detected local data directories:")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                ForEach(discoveredDataDirs) { dir in
                                                    Button {
                                                        selectDiscoveredDirectory(dir)
                                                    } label: {
                                                        HStack(spacing: 6) {
                                                            Image(systemName: customDataDir == dir.path ? "checkmark.circle.fill" : "folder.fill")
                                                                .foregroundStyle(customDataDir == dir.path ? Color.accentColor : .secondary)
                                                            VStack(alignment: .leading, spacing: 1) {
                                                                HStack(spacing: 6) {
                                                                    Text(dir.label)
                                                                        .font(.caption.weight(.medium))
                                                                    if let hint = dir.versionHint {
                                                                        Text("v\(hint)")
                                                                            .font(.caption2.monospaced())
                                                                            .foregroundStyle(.secondary)
                                                                    }
                                                                }
                                                                Text(dir.path)
                                                                    .font(.caption2.monospaced())
                                                                    .foregroundStyle(.secondary)
                                                                    .lineLimit(1)
                                                            }
                                                            Spacer()
                                                        }
                                                        .padding(.horizontal, 8)
                                                        .padding(.vertical, 5)
                                                        .background(customDataDir == dir.path ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
                                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }

                                        HStack(spacing: 8) {
                                            TextField("/opt/homebrew/var/mysql", text: $customDataDir)
                                                .textFieldStyle(.roundedBorder)
                                                .font(.caption.monospaced())
                                            Button("Browse…") {
                                                pickCustomDirectory()
                                            }
                                        }

                                        Text("External data directories are never re-initialized over or deleted when removing the service.")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            if supportsDataDirectoryAndAuth {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Database Username")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        TextField(selectedType == .mysql ? "root" : "postgres", text: $dbUser)
                                            .textFieldStyle(.roundedBorder)
                                            .onChange(of: dbUser) { _, _ in
                                                userEditedDBUser = true
                                            }
                                    }

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Password (optional)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        SecureField("Blank for no password", text: $dbPassword)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                            }

                            Toggle("Auto-start when Herdy starts", isOn: $autoStart)
                                .disabled(needsInstall)

                            if !viewModel.serviceInstallLogs.isEmpty {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 2) {
                                        ForEach(Array(viewModel.serviceInstallLogs.enumerated()), id: \.offset) { _, line in
                                            Text(line)
                                                .font(.caption2.monospaced())
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                }
                                .frame(height: 90)
                                .background(Color.black.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .disabled(viewModel.isMutatingService)
            }

            Divider()

            HStack {
                if viewModel.isMutatingService {
                    ProgressView().controlSize(.small)
                    Text(viewModel.isUninstallingService ? "Uninstalling..." : "Installing...")
                        .font(.callout)
                } else if needsInstall {
                    Button {
                        viewModel.installManagedServiceBinary(selectedType)
                    } label: {
                        Label("1-Click Install \(selectedType.displayName)", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isMutatingService)
                }

                if let plan = uninstallPlan, !viewModel.isMutatingService {
                    Button(role: .destructive) {
                        uninstallCandidate = plan
                    } label: {
                        Label("Uninstall", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                } else if !needsInstall && !isRemoteSelected && selectedType != .reverb && !viewModel.isMutatingService {
                    Text("Uninstall using the original installer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(viewModel.isMutatingService)

                Button(isEditing ? "Save Changes" : "Add Service") {
                    saveAction()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isFormInvalid || viewModel.isMutatingService)
            }
        }
        .padding(20)
        .frame(width: 720, height: 530)
        .interactiveDismissDisabled(viewModel.isMutatingService)
        .alert("Uninstall \(uninstallCandidate?.label ?? selectedType.displayName)?", isPresented: Binding(
            get: { uninstallCandidate != nil },
            set: { if !$0 { uninstallCandidate = nil } }
        )) {
            if let plan = uninstallCandidate {
                Button("Uninstall", role: .destructive) {
                    autoStart = false
                    viewModel.uninstallManagedServiceBinary(plan: plan)
                    uninstallCandidate = nil
                }
            }
            Button("Cancel", role: .cancel) { uninstallCandidate = nil }
        } message: {
            if let plan = uninstallCandidate {
                Text(uninstallMessage(for: plan))
            }
        }
        .onAppear {
            if let editing = editingInstance {
                loadEditingInstance(editing)
            } else {
                syncDefaults(for: selectedType)
            }
        }
        .onChange(of: selectedType) { _, newType in
            selectedBinaryID = ""
            if !isEditing {
                syncDefaults(for: newType)
            }
        }
        .onChange(of: availability?.versions ?? []) { _, _ in
            selectedVersion = selectedBinary?.version ?? ""
            selectedBinaryID = selectedBinary?.id ?? ""
        }
    }

    private func uninstallMessage(for plan: ServiceUninstallPlan) -> String {
        let scope = plan.type == .reverb
            ? "Standalone Reverb instances will be stopped and auto-start disabled. Project-linked Reverb and PHP will be kept."
            : "All \(plan.type.displayName) instances in Herdy will be stopped and auto-start disabled."
        let shared = if case .homebrew = plan.method {
            "\n\nThis Homebrew installation may also be used by apps outside Herdy."
        } else { "" }
        return "\(scope) Service data and instance configuration will be kept.\(shared)\n\n\(plan.commandPreview)"
    }

    @ViewBuilder
    private var remoteStorageFormFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Provider", selection: $remoteProvider) {
                ForEach(RemoteStorageProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .onChange(of: remoteProvider) { oldProvider, newProvider in
                guard !isHydratingForm else { return }
                remoteRegion = newProvider.defaultRegion
                remoteUsePathStyle = newProvider.defaultUsePathStyle
                let trimmedEndpoint = remoteEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedEndpoint.isEmpty || trimmedEndpoint == oldProvider.defaultEndpoint {
                    remoteEndpoint = newProvider.defaultEndpoint
                }
                remoteProbeResult = nil
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Display Name (optional)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(remoteProvider.displayName, text: $customName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(remoteProvider.requiresCustomEndpoint ? "Endpoint URL" : "Endpoint URL (optional for AWS S3)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(remoteProvider.endpointPlaceholder, text: $remoteEndpoint)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Region")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(remoteProvider.defaultRegion, text: $remoteRegion)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Bucket Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("my-app-bucket", text: $remoteBucket)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Access Key ID")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("AWS_ACCESS_KEY_ID", text: $remoteAccessKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Secret Access Key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("AWS_SECRET_ACCESS_KEY", text: $remoteSecretKey)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Public URL / CDN (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://cdn.example.com", text: $remotePublicURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Dashboard URL (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(remoteProvider.defaultConsoleURL ?? "https://console.example.com", text: $remoteConsoleURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                }
            }

            Toggle("Use path-style endpoint (AWS_USE_PATH_STYLE_ENDPOINT)", isOn: $remoteUsePathStyle)
                .font(.caption)

            HStack(spacing: 10) {
                Button {
                    testRemoteConnectionInSheet()
                } label: {
                    if isTestingRemoteConnection {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Testing...")
                        }
                    } else {
                        Label("Test Connection", systemImage: "network")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTestingRemoteConnection || isFormInvalid)

                if let result = remoteProbeResult {
                    let tint: Color = (result.reachable && result.authenticated)
                        ? .green
                        : (result.reachable ? .orange : .red)
                    HStack(spacing: 6) {
                        Image(systemName: result.reachable && result.authenticated
                              ? "checkmark.circle.fill"
                              : (result.reachable ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                        Text(result.summary)
                            .font(.caption2)
                            .lineLimit(2)
                    }
                    .foregroundStyle(tint)
                }
            }
            .padding(.top, 2)
        }
    }

    private func testRemoteConnectionInSheet() {
        isTestingRemoteConnection = true
        remoteProbeResult = nil
        let preview = ManagedServiceInstance(
            id: "preview-remote",
            type: .remoteS3,
            name: customName.isEmpty ? remoteProvider.displayName : customName,
            port: 0,
            settings: buildRemoteSettingsMap()
        )
        Task {
            let result = await RemoteStorageClient.testConnection(for: preview)
            await MainActor.run {
                isTestingRemoteConnection = false
                remoteProbeResult = result
            }
        }
    }

    private func buildRemoteSettingsMap() -> [String: String] {
        [
            "provider": remoteProvider.rawValue,
            "endpoint": RemoteStorageClient.normalizeEndpoint(remoteEndpoint),
            "region": remoteRegion.trimmingCharacters(in: .whitespacesAndNewlines),
            "bucket": remoteBucket.trimmingCharacters(in: .whitespacesAndNewlines),
            "accessKey": remoteAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            "secretKey": remoteSecretKey.trimmingCharacters(in: .whitespacesAndNewlines),
            "publicURL": remotePublicURL.trimmingCharacters(in: .whitespacesAndNewlines),
            "consoleURL": remoteConsoleURL.trimmingCharacters(in: .whitespacesAndNewlines),
            "usePathStyle": remoteUsePathStyle ? "true" : "false"
        ]
    }

    private func loadEditingInstance(_ instance: ManagedServiceInstance) {
        isHydratingForm = true
        selectedType = instance.type
        customName = instance.name
        selectedVersion = instance.version ?? viewModel.serviceAvailability[instance.type]?.versions.first?.version ?? ""
        portInput = String(instance.port)
        consolePortInput = instance.consolePort.map(String.init) ?? ""
        autoStart = instance.autoStart
        reverbMode = instance.reverbMode ?? "project"
        linkedSiteID = instance.linkedSiteID ?? laravelSites.first?.id ?? ""
        customDataDir = instance.customDataDirectory ?? ""
        useCustomDataDir = instance.usesCustomDataDirectory
        dbUser = instance.settings["dbUser"] ?? (instance.type == .mysql ? "root" : "postgres")
        dbPassword = instance.settings["dbPassword"] ?? ""
        userEditedDBUser = true
        discoveredDataDirs = ServiceCatalog.discoverExistingDataDirectories(for: instance.type)

        if instance.isRemote {
            remoteProvider = instance.remoteStorageProvider
            remoteEndpoint = instance.remoteEndpoint
            remoteRegion = instance.remoteRegion
            remoteBucket = instance.remoteBucket
            remoteAccessKey = instance.settings["accessKey"] ?? ""
            remoteSecretKey = instance.settings["secretKey"] ?? ""
            remotePublicURL = instance.remotePublicURL
            remoteConsoleURL = instance.settings["consoleURL"] ?? ""
            remoteUsePathStyle = instance.usesPathStyleEndpoint
            remoteProbeResult = viewModel.remoteProbeResults[instance.id]
        }
        Task { @MainActor in
            isHydratingForm = false
        }
    }

    private func syncDefaults(for type: ManagedServiceType) {
        let preview = ServiceCatalog.makeInstance(type: type, existingInstances: viewModel.managedServices)
        portInput = String(preview.port)
        consolePortInput = preview.consolePort.map(String.init) ?? ""
        selectedVersion = viewModel.serviceAvailability[type]?.versions.first?.version ?? ""
        useCustomDataDir = false
        customDataDir = ""
        discoveredDataDirs = ServiceCatalog.discoverExistingDataDirectories(for: type)
        dbUser = type == .mysql ? "root" : (type == .postgresql ? "postgres" : "")
        dbPassword = ""
        userEditedDBUser = false
        if linkedSiteID.isEmpty {
            linkedSiteID = laravelSites.first?.id ?? ""
        }
        remoteProvider = .cloudflareR2
        remoteEndpoint = RemoteStorageProvider.cloudflareR2.defaultEndpoint
        remoteRegion = RemoteStorageProvider.cloudflareR2.defaultRegion
        remoteBucket = ""
        remoteAccessKey = ""
        remoteSecretKey = ""
        remotePublicURL = ""
        remoteConsoleURL = ""
        remoteUsePathStyle = RemoteStorageProvider.cloudflareR2.defaultUsePathStyle
        remoteProbeResult = nil
    }

    private func selectDiscoveredDirectory(_ dir: DiscoveredDataDirectory) {
        customDataDir = dir.path
        if selectedType == .postgresql,
           !userEditedDBUser,
           (dir.source == "Homebrew" || dir.source == "Postgres.app") {
            dbUser = NSUserName()
        }
        if let hint = dir.versionHint,
           let matched = availability?.versions.first(where: { $0.version == hint || $0.version.hasPrefix(hint) }) {
            selectedVersion = matched.version
        }
    }

    private func pickCustomDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Data Directory"
        if !customDataDir.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: customDataDir)
        }
        if panel.runModal() == .OK, let url = panel.url {
            customDataDir = url.path
        }
    }

    private func saveAction() {
        if selectedType == .remoteS3 {
            let settingsOverrides = buildRemoteSettingsMap()
            if var updated = editingInstance {
                let cleanName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanName.isEmpty {
                    updated.name = cleanName
                }
                updated.port = 0
                updated.consolePort = nil
                updated.autoStart = false
                for (k, v) in settingsOverrides {
                    updated.settings[k] = v
                }
                viewModel.updateManagedService(updated)
            } else {
                viewModel.addManagedService(
                    type: .remoteS3,
                    name: customName.isEmpty ? nil : customName,
                    version: nil,
                    port: 0,
                    consolePort: nil,
                    autoStart: false,
                    linkedSiteID: nil,
                    reverbMode: nil,
                    customDataDirectory: nil,
                    settingsOverrides: settingsOverrides
                )
            }
            return
        }

        let trimmedDir = customDataDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCustomDir = (supportsCustomDataDirectory && useCustomDataDir && !trimmedDir.isEmpty) ? trimmedDir : nil

        var settingsOverrides: [String: String] = [:]
        if supportsDataDirectoryAndAuth {
            let trimmedUser = dbUser.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUser.isEmpty {
                settingsOverrides["dbUser"] = trimmedUser
            }
            settingsOverrides["dbPassword"] = dbPassword
        }

        if var updated = editingInstance {
            let cleanName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanName.isEmpty {
                updated.name = cleanName
            }
            updated.version = selectedVersion.isEmpty ? updated.version : selectedVersion
            if let p = Int(portInput) {
                updated.port = p
            }
            if selectedType.defaultConsolePort != nil {
                updated.consolePort = Int(consolePortInput)
            }
            updated.autoStart = autoStart
            updated.customDataDirectory = resolvedCustomDir
            if selectedType == .reverb {
                updated.reverbMode = reverbMode
                updated.linkedSiteID = reverbMode == "project" ? (linkedSiteID.isEmpty ? laravelSites.first?.id : linkedSiteID) : nil
            }
            for (k, v) in settingsOverrides {
                updated.settings[k] = v
            }
            viewModel.updateManagedService(updated)
        } else {
            viewModel.addManagedService(
                type: selectedType,
                name: customName.isEmpty ? nil : customName,
                version: selectedVersion.isEmpty ? availability?.versions.first?.version : selectedVersion,
                port: Int(portInput),
                consolePort: Int(consolePortInput),
                autoStart: autoStart,
                linkedSiteID: (selectedType == .reverb && reverbMode == "project") ? (linkedSiteID.isEmpty ? laravelSites.first?.id : linkedSiteID) : nil,
                reverbMode: selectedType == .reverb ? reverbMode : nil,
                customDataDirectory: resolvedCustomDir,
                settingsOverrides: settingsOverrides
            )
        }
    }
}
