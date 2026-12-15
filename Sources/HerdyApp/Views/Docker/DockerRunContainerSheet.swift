import HerdyCore
import SwiftUI

private struct EditableEnvVar: Identifiable {
    let id = UUID()
    var key: String = ""
    var value: String = ""
}

struct DockerRunContainerSheet: View {
    @ObservedObject var docker: DockerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var image: String = ""
    @State private var name: String = ""
    @State private var restartPolicy: String = "no"
    @State private var ports: [DockerPortMappingInput] = [DockerPortMappingInput()]
    @State private var envVars: [EditableEnvVar] = []
    @State private var volumes: [DockerVolumeMountInput] = []

    private let restartPolicies = ["no", "unless-stopped", "always", "on-failure"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Run Container")
                    .font(.title3.bold())
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox("Container") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Image")
                                    .frame(width: 110, alignment: .leading)
                                TextField("e.g. nginx:alpine, redis:7, postgres:16", text: $image)
                                    .textFieldStyle(.roundedBorder)
                            }
                            HStack {
                                Text("Name (optional)")
                                    .frame(width: 110, alignment: .leading)
                                TextField("Auto-generated if empty", text: $name)
                                    .textFieldStyle(.roundedBorder)
                            }
                            HStack {
                                Text("Restart Policy")
                                    .frame(width: 110, alignment: .leading)
                                Picker("", selection: $restartPolicy) {
                                    ForEach(restartPolicies, id: \.self) { policy in
                                        Text(policy).tag(policy)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 180)
                                Spacer()
                            }
                        }
                        .padding(6)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Port Mappings")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    ports.append(DockerPortMappingInput())
                                } label: {
                                    Label("Add Port", systemImage: "plus")
                                }
                                .controlSize(.small)
                            }
                            ForEach($ports) { $port in
                                HStack(spacing: 8) {
                                    TextField("Host Port (8080)", text: $port.hostPort)
                                        .textFieldStyle(.roundedBorder)
                                    Text("→")
                                    TextField("Container Port (80)", text: $port.containerPort)
                                        .textFieldStyle(.roundedBorder)
                                    Picker("", selection: $port.protocolName) {
                                        Text("tcp").tag("tcp")
                                        Text("udp").tag("udp")
                                    }
                                    .labelsHidden()
                                    .frame(width: 75)
                                    Button(role: .destructive) {
                                        ports.removeAll { $0.id == port.id }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(6)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Environment Variables")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    envVars.append(EditableEnvVar())
                                } label: {
                                    Label("Add Env", systemImage: "plus")
                                }
                                .controlSize(.small)
                            }
                            if envVars.isEmpty {
                                Text("No environment variables configured.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach($envVars) { $item in
                                HStack(spacing: 8) {
                                    TextField("KEY", text: $item.key)
                                        .textFieldStyle(.roundedBorder)
                                    Text("=")
                                    TextField("VALUE", text: $item.value)
                                        .textFieldStyle(.roundedBorder)
                                    Button(role: .destructive) {
                                        envVars.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(6)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Volume Mounts")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    volumes.append(DockerVolumeMountInput())
                                } label: {
                                    Label("Add Volume", systemImage: "plus")
                                }
                                .controlSize(.small)
                            }
                            if volumes.isEmpty {
                                Text("No volume mounts configured.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach($volumes) { $vol in
                                HStack(spacing: 8) {
                                    TextField("Host Path or Volume", text: $vol.hostPath)
                                        .textFieldStyle(.roundedBorder)
                                    Text("→")
                                    TextField("Container Path (/data)", text: $vol.containerPath)
                                        .textFieldStyle(.roundedBorder)
                                    Toggle("RO", isOn: $vol.readOnly)
                                        .toggleStyle(.checkbox)
                                    Button(role: .destructive) {
                                        volumes.removeAll { $0.id == vol.id }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(6)
                    }

                    if docker.isBusy && !docker.operationLogs.isEmpty {
                        GroupBox("Output") {
                            ScrollView {
                                Text(docker.operationLogs.joined(separator: "\n"))
                                    .font(.caption.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 110)
                        }
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                Spacer()
                Button("Run Container") {
                    let request = DockerRunContainerRequest(
                        image: image,
                        name: name,
                        ports: ports,
                        env: envVars.map { DockerEnvVar(key: $0.key, value: $0.value) },
                        volumes: volumes,
                        restartPolicy: restartPolicy,
                        detach: true
                    )
                    docker.runContainer(request: request) { success in
                        if success {
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(image.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || docker.isBusy)
            }
            .padding(16)
        }
        .frame(width: 600, height: 560)
    }
}
