import AppKit
import HerdyCore
import SwiftUI

struct DockerContainersView: View {
    @ObservedObject var docker: DockerViewModel

    @State private var showRunSheet = false
    @State private var deleteCandidate: DockerContainer? = nil

    var body: some View {
        VStack(spacing: 0) {
            toolbarRow
            Divider()

            if !docker.isActiveProfileRunning {
                ContentUnavailableView {
                    Label("Colima VM Is Stopped", systemImage: "cube.box")
                } description: {
                    Text("Start Colima profile '\(docker.activeProfileName)' to view and manage containers.")
                } actions: {
                    Button("Start Colima VM") {
                        docker.startActiveProfile()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(docker.isBusy)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if docker.filteredContainers.isEmpty {
                ContentUnavailableView {
                    Label(docker.containers.isEmpty ? "No Containers Found" : "No Matching Containers", systemImage: "cube.box")
                } description: {
                    Text(docker.containers.isEmpty
                         ? "Run a container or start a Docker Compose stack to see containers here."
                         : "Try clearing your search or status filter.")
                } actions: {
                    if docker.containers.isEmpty {
                        Button("Run Container...") {
                            showRunSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if docker.groupContainersByCompose {
                            let grouped = Dictionary(grouping: docker.filteredContainers) { $0.composeProject ?? "" }
                            let composeProjects = grouped.keys.filter { !$0.isEmpty }.sorted()

                            ForEach(composeProjects, id: \.self) { project in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "square.stack.3d.up")
                                            .foregroundStyle(.secondary)
                                        Text(project)
                                            .font(.subheadline.bold())
                                        Text("\(grouped[project]?.count ?? 0)")
                                            .font(.caption2.monospaced())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.secondary.opacity(0.12))
                                            .clipShape(Capsule())
                                    }
                                    ForEach(grouped[project] ?? []) { container in
                                        containerCard(container)
                                    }
                                }
                            }

                            if let standalone = grouped[""], !standalone.isEmpty {
                                if !composeProjects.isEmpty {
                                    Text("Standalone Containers")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.secondary)
                                        .padding(.top, 4)
                                }
                                ForEach(standalone) { container in
                                    containerCard(container)
                                }
                            }
                        } else {
                            ForEach(docker.filteredContainers) { container in
                                containerCard(container)
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .sheet(isPresented: $showRunSheet) {
            DockerRunContainerSheet(docker: docker)
        }
        .alert(
            "Remove Container?",
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            presenting: deleteCandidate
        ) { target in
            Button("Remove", role: .destructive) {
                docker.removeContainer(target, force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Container '\(target.name)' will be stopped (if running) and removed.")
        }
    }

    private var toolbarRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search containers...", text: $docker.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 260)

            Picker("Filter", selection: $docker.containerFilter) {
                ForEach(DockerContainerFilter.allCases) { f in
                    Text(f.title).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 210)

            Toggle("Group by Compose", isOn: $docker.groupContainersByCompose)
                .toggleStyle(.checkbox)

            Spacer()

            Button {
                showRunSheet = true
            } label: {
                Label("Run Container...", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!docker.isActiveProfileRunning || docker.isBusy)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func containerCard(_ container: DockerContainer) -> some View {
        let stats = docker.statsByContainerID[container.shortID] ?? docker.statsByContainerID[container.id]

        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ZStack {
                        if docker.activeOperationTarget == .container(container.id) {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Circle()
                                .fill(statusColor(container.state))
                                .frame(width: 9, height: 9)
                        }
                    }
                    .frame(width: 14, height: 14)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(container.name)
                                .font(.headline)
                            Text(container.shortID)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            if let service = container.composeService {
                                Text(service)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.indigo.opacity(0.14))
                                    .foregroundStyle(.indigo)
                                    .clipShape(Capsule())
                            }
                        }

                        Text("\(container.image) · \(container.status)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if let stats, container.state.isRunning {
                        HStack(spacing: 8) {
                            Text("CPU \(stats.cpuPercent)")
                            Text("RAM \(stats.memUsage)")
                        }
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }

                    actionButtons(for: container)
                }

                if !container.ports.isEmpty {
                    HStack(spacing: 6) {
                        Text("Ports:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(container.ports) { port in
                            if let url = port.browserURL {
                                Button {
                                    NSWorkspace.shared.open(url)
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(port.displayLabel)
                                        Image(systemName: "arrow.up.right.square")
                                    }
                                    .font(.caption2.monospaced())
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .help("Open \(url.absoluteString)")
                            } else {
                                Text(port.displayLabel)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private func actionButtons(for container: DockerContainer) -> some View {
        HStack(spacing: 6) {
            if container.state.isRunning {
                Button {
                    docker.stopContainer(container)
                } label: {
                    Image(systemName: "stop.fill")
                }
                .help("Stop")
                .tint(.red)

                Button {
                    docker.restartContainer(container)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Restart")

                Button {
                    docker.togglePauseContainer(container)
                } label: {
                    Image(systemName: "pause.fill")
                }
                .help("Pause")

                Button {
                    docker.openContainerInspector(container, tab: .terminal)
                } label: {
                    Label("Terminal", systemImage: "terminal")
                }
                .help("Open in-app Terminal")
            } else if container.state.isPaused {
                Button {
                    docker.togglePauseContainer(container)
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    docker.startContainer(container)
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            }

            Button {
                docker.openContainerInspector(container, tab: .logs)
            } label: {
                Image(systemName: "doc.text")
            }
            .help("View Logs")

            Button {
                docker.openContainerInspector(container, tab: .inspect)
            } label: {
                Image(systemName: "info.circle")
            }
            .help("Inspect Container")

            Button(role: .destructive) {
                deleteCandidate = container
            } label: {
                Image(systemName: "trash")
            }
            .help("Remove Container")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(docker.isBusy)
    }

    private func statusColor(_ state: DockerContainerState) -> Color {
        switch state {
        case .running: return .green
        case .paused: return .orange
        case .restarting: return .yellow
        case .exited, .created, .dead, .unknown: return .secondary.opacity(0.45)
        }
    }
}
