import HerdyCore
import SwiftUI

// MARK: - Images View

struct DockerImagesView: View {
    @ObservedObject var docker: DockerViewModel

    @State private var showPullSheet = false
    @State private var pullReference = ""
    @State private var deleteCandidate: DockerImage? = nil
    @State private var showPruneConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                resourceSearchField(text: $docker.searchText, placeholder: "Search images...")
                Spacer()
                Button("Prune Unused...") {
                    showPruneConfirm = true
                }
                .buttonStyle(.bordered)
                .disabled(!docker.isActiveProfileRunning || docker.isBusy)

                Button {
                    pullReference = ""
                    showPullSheet = true
                } label: {
                    Label("Pull Image...", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!docker.isActiveProfileRunning || docker.isBusy)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            if !docker.isActiveProfileRunning {
                vmStoppedPlaceholder(docker: docker, resourceName: "images")
            } else if docker.filteredImages.isEmpty {
                ContentUnavailableView("No Images Found", systemImage: "opticaldisc")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(docker.filteredImages) { image in
                            GroupBox {
                                HStack(spacing: 12) {
                                    Image(systemName: "opticaldisc")
                                        .foregroundStyle(image.isDangling ? .orange : .accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(image.fullReference)
                                                .font(.headline)
                                            if image.isDangling {
                                                Text("dangling")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.orange.opacity(0.15))
                                                    .foregroundStyle(.orange)
                                                    .clipShape(Capsule())
                                            }
                                        }
                                        Text("ID: \(image.id) · Size: \(image.size) · Created: \(image.createdSince)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        deleteCandidate = image
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(docker.isBusy)
                                }
                                .padding(6)
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .sheet(isPresented: $showPullSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Pull Docker Image")
                    .font(.title3.bold())
                TextField("e.g. nginx:alpine, postgres:16, redis:7", text: $pullReference)
                    .textFieldStyle(.roundedBorder)
                if docker.isBusy && !docker.operationLogs.isEmpty {
                    ScrollView {
                        Text(docker.operationLogs.joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 140)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showPullSheet = false }
                    Button("Pull") {
                        docker.pullImage(pullReference) { ok in
                            if ok { showPullSheet = false }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pullReference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || docker.isBusy)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
        .alert("Prune Unused Images?", isPresented: $showPruneConfirm) {
            Button("Prune Dangling", role: .destructive) {
                docker.pruneImages(all: false)
            }
            Button("Prune All Unused", role: .destructive) {
                docker.pruneImages(all: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes unused Docker images to reclaim Colima disk space.")
        }
        .alert(
            "Remove Image?",
            isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
            presenting: deleteCandidate
        ) { img in
            Button("Remove", role: .destructive) {
                docker.removeImage(img, force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { img in
            Text("Remove image '\(img.fullReference)'?")
        }
    }
}

// MARK: - Volumes View

struct DockerVolumesView: View {
    @ObservedObject var docker: DockerViewModel

    @State private var deleteCandidate: DockerVolume? = nil
    @State private var showPruneConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                resourceSearchField(text: $docker.searchText, placeholder: "Search volumes...")
                Spacer()
                Button("Prune Unused...") {
                    showPruneConfirm = true
                }
                .buttonStyle(.bordered)
                .disabled(!docker.isActiveProfileRunning || docker.isBusy)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            if !docker.isActiveProfileRunning {
                vmStoppedPlaceholder(docker: docker, resourceName: "volumes")
            } else if docker.filteredVolumes.isEmpty {
                ContentUnavailableView("No Volumes Found", systemImage: "internaldrive")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(docker.filteredVolumes) { volume in
                            GroupBox {
                                HStack(spacing: 12) {
                                    Image(systemName: "internaldrive")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(volume.name)
                                            .font(.headline)
                                        Text("Driver: \(volume.driver) · Scope: \(volume.scope) · \(volume.mountpoint)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        deleteCandidate = volume
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(docker.isBusy)
                                }
                                .padding(6)
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .alert("Prune Unused Volumes?", isPresented: $showPruneConfirm) {
            Button("Prune", role: .destructive) {
                docker.pruneVolumes()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Permanently removes all local volumes not used by at least one container.")
        }
        .alert(
            "Remove Volume?",
            isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
            presenting: deleteCandidate
        ) { vol in
            Button("Remove", role: .destructive) {
                docker.removeVolume(vol)
            }
            Button("Cancel", role: .cancel) {}
        } message: { vol in
            Text("Permanently delete volume '\(vol.name)'?")
        }
    }
}

// MARK: - Networks View

struct DockerNetworksView: View {
    @ObservedObject var docker: DockerViewModel

    @State private var deleteCandidate: DockerNetwork? = nil
    @State private var showPruneConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                resourceSearchField(text: $docker.searchText, placeholder: "Search networks...")
                Spacer()
                Button("Prune Unused...") {
                    showPruneConfirm = true
                }
                .buttonStyle(.bordered)
                .disabled(!docker.isActiveProfileRunning || docker.isBusy)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            if !docker.isActiveProfileRunning {
                vmStoppedPlaceholder(docker: docker, resourceName: "networks")
            } else if docker.filteredNetworks.isEmpty {
                ContentUnavailableView("No Networks Found", systemImage: "network")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(docker.filteredNetworks) { network in
                            GroupBox {
                                HStack(spacing: 12) {
                                    Image(systemName: "network")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(network.name)
                                                .font(.headline)
                                            if network.isBuiltIn {
                                                Text("built-in")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.secondary.opacity(0.14))
                                                    .foregroundStyle(.secondary)
                                                    .clipShape(Capsule())
                                            }
                                        }
                                        Text("ID: \(String(network.id.prefix(12))) · Driver: \(network.driver) · Scope: \(network.scope)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if !network.isBuiltIn {
                                        Button(role: .destructive) {
                                            deleteCandidate = network
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(docker.isBusy)
                                    }
                                }
                                .padding(6)
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .alert("Prune Unused Networks?", isPresented: $showPruneConfirm) {
            Button("Prune", role: .destructive) {
                docker.pruneNetworks()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes all custom Docker networks not used by any container.")
        }
        .alert(
            "Remove Network?",
            isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
            presenting: deleteCandidate
        ) { net in
            Button("Remove", role: .destructive) {
                docker.removeNetwork(net)
            }
            Button("Cancel", role: .cancel) {}
        } message: { net in
            Text("Delete network '\(net.name)'?")
        }
    }
}

// MARK: - Shared Helpers

private func resourceSearchField(text: Binding<String>, placeholder: String) -> some View {
    HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
            .foregroundStyle(.secondary)
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Color.secondary.opacity(0.08))
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .frame(maxWidth: 260)
}

@MainActor
private func vmStoppedPlaceholder(docker: DockerViewModel, resourceName: String) -> some View {
    ContentUnavailableView {
        Label("Colima VM Is Stopped", systemImage: "desktopcomputer")
    } description: {
        Text("Start Colima profile '\(docker.activeProfileName)' to inspect \(resourceName).")
    } actions: {
        Button("Start Colima VM") {
            docker.startActiveProfile()
        }
        .buttonStyle(.borderedProminent)
        .disabled(docker.isBusy)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
}
