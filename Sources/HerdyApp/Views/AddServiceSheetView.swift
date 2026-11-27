import HerdyCore
import SwiftUI

struct AddServiceSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedType: ManagedServiceType = .mysql
    @State private var customName: String = ""
    @State private var selectedVersion: String = ""
    @State private var portInput: String = "3306"
    @State private var consolePortInput: String = ""
    @State private var autoStart: Bool = false

    // Reverb options
    @State private var reverbMode: String = "project"
    @State private var linkedSiteID: String = ""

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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Managed Service")
                        .font(.title2.bold())
                    Text("One-click setup for databases, cache, broadcasting, search, and S3 storage.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            HStack(alignment: .top, spacing: 16) {
                // Left: Service Catalog grouped by category
                List(selection: $selectedType) {
                    ForEach(ManagedServiceCategory.allCases, id: \.self) { category in
                        Section(category.displayName) {
                            ForEach(ManagedServiceType.allCases.filter { $0.category == category }) { type in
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
                .frame(width: 220, height: 340)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                // Right: Configuration form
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

                    Spacer()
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

                Button("Add Service") {
                    viewModel.addManagedService(
                        type: selectedType,
                        name: customName.isEmpty ? nil : customName,
                        version: selectedVersion.isEmpty ? availability?.versions.first?.version : selectedVersion,
                        port: Int(portInput),
                        consolePort: Int(consolePortInput),
                        autoStart: autoStart,
                        linkedSiteID: (selectedType == .reverb && reverbMode == "project") ? (linkedSiteID.isEmpty ? laravelSites.first?.id : linkedSiteID) : nil,
                        reverbMode: selectedType == .reverb ? reverbMode : nil
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedType == .reverb && reverbMode == "project" && laravelSites.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 680, height: 480)
        .onAppear { syncDefaults(for: selectedType) }
        .onChange(of: selectedType) { _, newType in syncDefaults(for: newType) }
    }

    private func syncDefaults(for type: ManagedServiceType) {
        let preview = ServiceCatalog.makeInstance(type: type, existingInstances: viewModel.managedServices)
        portInput = String(preview.port)
        consolePortInput = preview.consolePort.map(String.init) ?? ""
        selectedVersion = viewModel.serviceAvailability[type]?.versions.first?.version ?? ""
        if linkedSiteID.isEmpty {
            linkedSiteID = laravelSites.first?.id ?? ""
        }
    }
}
