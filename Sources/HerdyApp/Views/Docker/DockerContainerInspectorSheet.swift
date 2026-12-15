import AppKit
import HerdyCore
import SwiftUI

struct DockerContainerInspectorSheet: View {
    @ObservedObject var docker: DockerViewModel
    let container: DockerContainer
    let initialTab: DockerInspectorTab

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: DockerInspectorTab = .logs
    @State private var logSearchText: String = ""
    @State private var showRawJSON: Bool = false

    private var currentContainer: DockerContainer {
        docker.containers.first(where: { $0.id == container.id }) ?? container
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(currentContainer.name)
                            .font(.title3.bold())
                        Text(currentContainer.shortID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Text("\(currentContainer.image) · \(currentContainer.status)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("Tab", selection: $selectedTab) {
                    ForEach(DockerInspectorTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 280)

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            Group {
                switch selectedTab {
                case .terminal:
                    DockerTerminalTabView(docker: docker, container: currentContainer)
                case .logs:
                    logsTab
                case .inspect:
                    inspectTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 860, minHeight: 580)
        .onAppear {
            selectedTab = initialTab
        }
    }

    // MARK: - Live Logs Tab

    private var filteredLogLines: [String] {
        let q = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return docker.activeLogLines }
        return docker.activeLogLines.filter { $0.lowercased().contains(q) }
    }

    private var logsTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter logs...", text: $logSearchText)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .frame(maxWidth: 240)

                Spacer()

                Button {
                    docker.toggleLogPause()
                } label: {
                    Label(docker.isLogPaused ? "Resume" : "Pause", systemImage: docker.isLogPaused ? "play.fill" : "pause.fill")
                }

                Button {
                    docker.clearActiveLogs()
                } label: {
                    Label("Clear", systemImage: "trash")
                }

                Button {
                    let text = filteredLogLines.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }

                Button {
                    docker.startContainerLogStream(for: currentContainer)
                } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if filteredLogLines.isEmpty {
                            Text("Waiting for container logs...")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(filteredLogLines.enumerated()), id: \.offset) { idx, line in
                                Text(line)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(idx)
                            }
                        }
                    }
                    .padding(12)
                }
                .background(Color.black.opacity(0.04))
                .onChange(of: filteredLogLines.count) { _, newCount in
                    if !docker.isLogPaused, newCount > 0 {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - Inspect Tab

    private var inspectTab: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle("Raw JSON", isOn: $showRawJSON)
                    .toggleStyle(.checkbox)
                Spacer()
                if let details = docker.inspectedDetails {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(details.rawJSON, forType: .string)
                    } label: {
                        Label("Copy JSON", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                }
                Button {
                    docker.loadInspect(for: currentContainer)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if docker.isLoadingInspect && docker.inspectedDetails == nil {
                ProgressView("Inspecting container...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let details = docker.inspectedDetails {
                if showRawJSON {
                    ScrollView {
                        Text(details.rawJSON)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            GroupBox("Summary") {
                                VStack(alignment: .leading, spacing: 6) {
                                    InspectKeyValueRow(label: "ID", value: details.id)
                                    InspectKeyValueRow(label: "Image", value: details.image)
                                    InspectKeyValueRow(label: "Status", value: details.status)
                                    InspectKeyValueRow(label: "Restart Policy", value: details.restartPolicy)
                                    if !details.workingDir.isEmpty {
                                        InspectKeyValueRow(label: "Working Dir", value: details.workingDir)
                                    }
                                    if !details.command.isEmpty {
                                        InspectKeyValueRow(label: "Command", value: details.command.joined(separator: " "))
                                    }
                                }
                                .padding(6)
                            }

                            if !details.ports.isEmpty {
                                GroupBox("Ports") {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(details.ports) { p in
                                            Text("\(p.hostIP ?? "127.0.0.1"):\(p.hostPort.map(String.init) ?? "-") -> \(p.containerPort)/\(p.protocolName)")
                                                .font(.caption.monospaced())
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                }
                            }

                            if !details.mounts.isEmpty {
                                GroupBox("Mounts (\(details.mounts.count))") {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(details.mounts) { m in
                                            Text("[\(m.type)] \(m.source) -> \(m.destination) (\(m.readWrite ? "rw" : "ro"))")
                                                .font(.caption.monospaced())
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                }
                            }

                            if !details.networks.isEmpty {
                                GroupBox("Networks (\(details.networks.count))") {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(details.networks) { n in
                                            Text("\(n.name) · IP: \(n.ipAddress.isEmpty ? "-" : n.ipAddress) · Gateway: \(n.gateway.isEmpty ? "-" : n.gateway)")
                                                .font(.caption.monospaced())
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                }
                            }

                            if !details.env.isEmpty {
                                GroupBox("Environment Variables (\(details.env.count))") {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(details.env) { item in
                                            HStack(alignment: .top, spacing: 8) {
                                                Text(item.key)
                                                    .font(.caption.monospaced().bold())
                                                    .frame(width: 210, alignment: .leading)
                                                Text(item.value)
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(.secondary)
                                                    .textSelection(.enabled)
                                                Spacer()
                                            }
                                        }
                                    }
                                    .padding(6)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            } else {
                ContentUnavailableView("No Inspect Data", systemImage: "info.circle")
            }
        }
    }
}

private struct InspectKeyValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            Spacer()
        }
    }
}
