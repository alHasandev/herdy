import AppKit
import HerdyCore
import SwiftUI

struct DockerComposeView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var docker: DockerViewModel

    @State private var expandedStackIDs: Set<String> = []
    @State private var downConfirmStack: DockerComposeStack? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search compose stacks...", text: $docker.searchText)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: 260)

                Spacer()

                Button {
                    pickCustomComposeFolder()
                } label: {
                    Label("Add Compose Folder...", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            if docker.filteredComposeStacks.isEmpty {
                ContentUnavailableView {
                    Label("No Compose Stacks Found", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Projects in Herdy Sites containing compose.yaml / docker-compose.yml appear here automatically, or add a folder manually.")
                } actions: {
                    Button("Add Compose Folder...") {
                        pickCustomComposeFolder()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(docker.filteredComposeStacks) { stack in
                            composeStackCard(stack)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .alert(
            "Compose Down '\(downConfirmStack?.name ?? "")'?",
            isPresented: Binding(
                get: { downConfirmStack != nil },
                set: { if !$0 { downConfirmStack = nil } }
            ),
            presenting: downConfirmStack
        ) { stack in
            Button("Down (Keep Volumes)", role: .destructive) {
                docker.composeDown(stack, removeVolumes: false)
            }
            Button("Down + Remove Volumes", role: .destructive) {
                docker.composeDown(stack, removeVolumes: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { stack in
            Text("Stops and removes containers and networks created by '\(stack.name)'.")
        }
    }

    private func composeStackCard(_ stack: DockerComposeStack) -> some View {
        let isExpanded = expandedStackIDs.contains(stack.id)

        return GroupBox {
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

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(stack.name)
                                .font(.headline)

                            Text(stack.source.badgeLabel)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(badgeColor(stack.source).opacity(0.14))
                                .foregroundStyle(badgeColor(stack.source))
                                .clipShape(Capsule())

                            if !stack.primaryConfigFilenames.isEmpty {
                                Text(stack.primaryConfigFilenames)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text("\(stack.workingDir.isEmpty ? "Managed by Docker" : stack.workingDir) · \(stack.displayStatus)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    composeActionButtons(for: stack)
                }

                if !stack.serviceContainers.isEmpty {
                    DisclosureGroup(isExpanded: Binding(
                        get: { isExpanded },
                        set: { expanded in
                            if expanded {
                                expandedStackIDs.insert(stack.id)
                            } else {
                                expandedStackIDs.remove(stack.id)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(stack.serviceContainers) { container in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(container.state.isRunning ? Color.green : Color.secondary.opacity(0.4))
                                        .frame(width: 7, height: 7)
                                    Text(container.composeService ?? container.name)
                                        .font(.callout.weight(.medium))
                                    Text(container.image)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(container.status)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if container.state.isRunning {
                                        Button("Terminal") {
                                            docker.openContainerInspector(container, tab: .terminal)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                    Button("Logs") {
                                        docker.openContainerInspector(container, tab: .logs)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text(stack.activeServices == nil ? "\(stack.runningCount)/\(stack.totalCount) containers running" : "Service containers")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(6)
        }
    }

    private func composeActionButtons(for stack: DockerComposeStack) -> some View {
        HStack(spacing: 6) {
            if !docker.isActiveProfileRunning {
                Button("Start VM") {
                    docker.startActiveProfile()
                }
                .buttonStyle(.bordered)
            } else {
                Button("Up") {
                    docker.composeUp(stack, build: false)
                }
                .buttonStyle(.borderedProminent)

                if stack.isRunning {
                    Button("Stop") {
                        docker.composeStop(stack)
                    }
                    Button("Restart") {
                        docker.composeRestart(stack)
                    }
                }

                Button("Down") {
                    downConfirmStack = stack
                }
                .tint(.red)

                Menu {
                    Button("Up --build") {
                        docker.composeUp(stack, build: true)
                    }
                    Button("Pull Images") {
                        docker.composePull(stack)
                    }
                    Button("Stream Stack Logs") {
                        docker.openComposeLogs(stack)
                    }
                    if !stack.workingDir.isEmpty {
                        Button("Open in Finder") {
                            viewModel.openInFinder(stack.workingDir)
                        }
                    }
                    if case .customFolder = stack.source {
                        Divider()
                        Button("Remove Custom Folder", role: .destructive) {
                            docker.removeCustomComposeDir(stack.workingDir)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(docker.isBusy)
    }

    private func badgeColor(_ source: DockerComposeSource) -> Color {
        switch source {
        case .herdySite: return .blue
        case .dockerDaemon: return .green
        case .customFolder: return .orange
        }
    }

    private func pickCustomComposeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Compose Folder"
        if panel.runModal() == .OK, let url = panel.url {
            docker.addCustomComposeDir(url.path)
        }
    }
}

struct DockerComposeLogsSheet: View {
    @ObservedObject var docker: DockerViewModel
    let stack: DockerComposeStack
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""

    private var filteredLines: [String] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return docker.activeLogLines }
        return docker.activeLogLines.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compose Logs · \(stack.name)")
                        .font(.title3.bold())
                    Text(stack.workingDir)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            HStack(spacing: 8) {
                TextField("Filter logs...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                Button(docker.isLogPaused ? "Resume" : "Pause") {
                    docker.toggleLogPause()
                }
                Button("Clear") {
                    docker.clearActiveLogs()
                }
                Button("Reconnect") {
                    docker.startComposeLogStream(for: stack)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(filteredLines.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: filteredLines.count) { _, newCount in
                    if !docker.isLogPaused, newCount > 0 {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
        }
        .frame(minWidth: 820, minHeight: 520)
    }
}
