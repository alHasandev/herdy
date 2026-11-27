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

    private var isEditing: Bool {
        editingInstance != nil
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
        if selectedType == .reverb && reverbMode == "standalone" {
            return !viewModel.standaloneReverbProvisioned
        }
        return availability?.installed != true
    }

    private var activePortConflict: DetectedLocalDatabaseService? {
        guard let port = Int(portInput) else { return nil }
        return viewModel.detectedLocalDatabases.first { !$0.isManagedByHerdy && $0.port == port }
    }

    private var isFormInvalid: Bool {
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
                         ? "Adjust port, data directory, or credentials while the service is stopped."
                         : "One-click setup for databases, cache, broadcasting, search, and S3 storage.")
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
                                            .foregroundStyle(.secondary)
                                        Text(type.displayName)
                                        Spacer()
                                        Circle()
                                            .fill(installed ? Color.green : Color.orange)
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
                    .disabled(isEditing)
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
                            Text(needsInstall ? "Not Installed" : "Installed")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background((needsInstall ? Color.orange : Color.green).opacity(0.15))
                                .foregroundStyle(needsInstall ? .orange : .green)
                                .clipShape(Capsule())
                        }

                        Text(ServiceCatalog.description(for: selectedType))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let avail = availability, avail.versions.count > 1 {
                            Picker("Version", selection: $selectedVersion) {
                                ForEach(avail.versions, id: \.id) { ver in
                                    Text("\(ver.version) (\(ver.source))").tag(ver.version)
                                }
                            }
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
                                Text("Port \(conflict.port) is currently used by \(conflict.source) \(conflict.processName) (PID \(conflict.pid)). Choose another port or stop it before starting.")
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
                    .padding(.trailing, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            Divider()

            HStack {
                if needsInstall {
                    Button {
                        viewModel.installManagedServiceBinary(selectedType)
                    } label: {
                        if viewModel.isInstallingService {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Installing \(selectedType.displayName)...")
                            }
                        } else {
                            Label("1-Click Install \(selectedType.displayName)", systemImage: "arrow.down.circle.fill")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isInstallingService)
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(isEditing ? "Save Changes" : "Add Service") {
                    saveAction()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isFormInvalid)
            }
        }
        .padding(20)
        .frame(width: 720, height: 530)
        .onAppear {
            if let editing = editingInstance {
                loadEditingInstance(editing)
            } else {
                syncDefaults(for: selectedType)
            }
        }
        .onChange(of: selectedType) { _, newType in
            if !isEditing {
                syncDefaults(for: newType)
            }
        }
    }

    private func loadEditingInstance(_ instance: ManagedServiceInstance) {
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
