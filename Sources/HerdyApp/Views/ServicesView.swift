import HerdyCore
import SwiftUI

struct ServicesView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var selectedCategory: ManagedServiceCategory? = nil
    @State private var deleteCandidate: ManagedServiceInstance? = nil

    private var filteredServices: [ManagedServiceInstance] {
        viewModel.managedServices.filter { svc in
            selectedCategory == nil || svc.type.category == selectedCategory
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Managed Services")
                        .font(.title2.bold())
                    Text("Isolated databases, Redis, Reverb/Centrifugo, Meilisearch/Typesense, and MinIO/RustFS S3.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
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
                    CategoryPill(title: "All (\(viewModel.managedServices.count))", selected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    ForEach(ManagedServiceCategory.allCases, id: \.self) { cat in
                        let count = viewModel.managedServices.filter { $0.type.category == cat }.count
                        CategoryPill(title: "\(cat.displayName) (\(count))", selected: selectedCategory == cat) {
                            selectedCategory = cat
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            Divider()

            if filteredServices.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "cylinder.split.1x2")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text(viewModel.managedServices.isEmpty ? "No Managed Services Added" : "No Services in This Category")
                        .font(.headline)
                    Text("Click Add Service for 1-click installation & setup of MySQL, PostgreSQL, Redis, Reverb, Centrifugo, Meilisearch, Typesense, MinIO, or RustFS.")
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
                        ForEach(filteredServices) { instance in
                            ManagedServiceCard(
                                viewModel: viewModel,
                                dbViewModel: dbViewModel,
                                openWindow: openWindow,
                                instance: instance,
                                state: viewModel.serviceStates[instance.id] ?? .stopped,
                                onDeleteRequested: { deleteCandidate = instance }
                            )
                        }
                    }
                    .padding(20)
                }
            }
        }
        .sheet(isPresented: $viewModel.showAddServiceSheet) {
            AddServiceSheetView(viewModel: viewModel)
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
                Button("Remove Service Only") {
                    viewModel.removeManagedService(svc.id, purgeData: false)
                    deleteCandidate = nil
                }
                Button("Remove & Delete Data Directory", role: .destructive) {
                    viewModel.removeManagedService(svc.id, purgeData: true)
                    deleteCandidate = nil
                }
                Button("Cancel", role: .cancel) {
                    deleteCandidate = nil
                }
            }
        } message: {
            Text("Choose whether to keep or erase the isolated data directory.")
        }
    }
}

private struct ManagedServiceCard: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let openWindow: OpenWindowAction
    let instance: ManagedServiceInstance
    let state: ProcessState
    let onDeleteRequested: () -> Void

    @State private var showEnvPreview = false

    private var supportsHerdyDB: Bool {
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
                        .foregroundStyle(Color.accentColor)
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

                        HStack(spacing: 12) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(state.isRunning ? Color.green : Color.secondary.opacity(0.4))
                                    .frame(width: 8, height: 8)
                                Text(state.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Text("127.0.0.1:\(instance.port)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)

                            if let cPort = instance.consolePort {
                                Text("Console :\(cPort)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        if !isInstalled {
                            Button {
                                viewModel.installManagedServiceBinary(instance.type)
                            } label: {
                                Label("Install", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                            .disabled(viewModel.isInstallingService)
                        } else if state.isRunning {
                            Button("Restart") {
                                viewModel.restartManagedService(instance.id)
                            }
                            .controlSize(.small)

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
                        }
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    if ServiceCatalog.webUIURL(for: instance) != nil {
                        Button {
                            viewModel.openServiceWebUI(instance)
                        } label: {
                            Label("Web UI", systemImage: "safari")
                        }
                        .controlSize(.small)
                        .disabled(!state.isRunning)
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

                    Button {
                        viewModel.copyServiceEnv(instance)
                    } label: {
                        Label("Copy .env", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)

                    Button(showEnvPreview ? "Hide .env" : "Preview .env") {
                        showEnvPreview.toggle()
                    }
                    .controlSize(.small)

                    Spacer()

                    Toggle(
                        "Auto-start",
                        isOn: Binding(
                            get: { instance.autoStart },
                            set: { viewModel.toggleManagedServiceAutoStart(instance.id, enabled: $0) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)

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
