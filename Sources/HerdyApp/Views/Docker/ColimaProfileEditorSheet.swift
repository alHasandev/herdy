import HerdyCore
import SwiftUI

struct ColimaProfileEditorSheet: View {
    @ObservedObject var docker: DockerViewModel
    let existingProfile: ColimaProfileStatus?
    @Environment(\.dismiss) private var dismiss

    @State private var profileName: String = ""
    @State private var cpu: Int = 2
    @State private var memoryGiB: Double = 4
    @State private var diskGiB: Int = 60
    @State private var arch: ColimaArch = .hostDefault
    @State private var vmType: ColimaVMType = .vz
    @State private var mountType: ColimaMountType = .virtiofs
    @State private var rosetta: Bool = false
    @State private var mountInotify: Bool = false
    @State private var networkAddress: Bool = false
    @State private var dnsText: String = ""
    @State private var activateContext: Bool = false

    @State private var validationError: String? = nil
    @State private var showRestartConfirm = false

    private var isEditing: Bool { existingProfile != nil }
    private var isEditingRunningVM: Bool { existingProfile?.status.isRunning == true }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isEditing ? "Configure Profile '\(existingProfile?.name ?? "")'" : "New Colima Profile")
                    .font(.title3.bold())
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    GroupBox("Identity & Resources") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Profile Name")
                                    .frame(width: 120, alignment: .leading)
                                if isEditing {
                                    Text(profileName)
                                        .font(.callout.monospaced().bold())
                                    Spacer()
                                } else {
                                    TextField("e.g. default, work, x86", text: $profileName)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }

                            Stepper("CPUs: \(cpu)", value: $cpu, in: 1...32)
                            Stepper("Memory: \(Int(memoryGiB)) GiB", value: $memoryGiB, in: 1...128, step: 1)
                            Stepper("Disk: \(diskGiB) GiB", value: $diskGiB, in: 10...1000, step: 10)
                        }
                        .padding(6)
                    }

                    GroupBox("Virtualization & Filesystem") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Architecture")
                                    .frame(width: 120, alignment: .leading)
                                Picker("", selection: $arch) {
                                    ForEach(ColimaArch.allCases) { a in
                                        Text(a.displayName).tag(a)
                                    }
                                }
                                .labelsHidden()
                            }

                            HStack {
                                Text("VM Type")
                                    .frame(width: 120, alignment: .leading)
                                Picker("", selection: $vmType) {
                                    ForEach(ColimaVMType.allCases) { v in
                                        Text(v.displayName).tag(v)
                                    }
                                }
                                .labelsHidden()
                            }

                            HStack {
                                Text("Mount Type")
                                    .frame(width: 120, alignment: .leading)
                                Picker("", selection: $mountType) {
                                    ForEach(ColimaMountType.allCases) { m in
                                        Text(m.displayName).tag(m)
                                    }
                                }
                                .labelsHidden()
                            }

                            Toggle("Enable Rosetta for amd64 emulation (Apple Silicon + vz)", isOn: $rosetta)
                                .disabled(!(vmType == .vz && arch == .aarch64))

                            Toggle("Propagate inotify file events (--mount-inotify)", isOn: $mountInotify)
                        }
                        .padding(6)
                    }

                    GroupBox("Networking & CLI Context") {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("Assign reachable VM IP address (--network-address)", isOn: $networkAddress)

                            HStack {
                                Text("DNS Servers")
                                    .frame(width: 120, alignment: .leading)
                                TextField("Comma-separated, e.g. 1.1.1.1, 8.8.8.8", text: $dnsText)
                                    .textFieldStyle(.roundedBorder)
                            }

                            Toggle("Activate as default Docker CLI context on start", isOn: $activateContext)
                        }
                        .padding(6)
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                if isEditingRunningVM {
                    Text("Saving changes will restart this running VM.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button(isEditingRunningVM ? "Save & Restart VM" : (isEditing ? "Save & Start VM" : "Create & Start VM")) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(docker.isBusy)
            }
            .padding(16)
        }
        .frame(width: 560, height: 540)
        .onAppear {
            loadInitialState()
        }
        .alert("Restart Running Colima VM?", isPresented: $showRestartConfirm) {
            Button("Restart & Apply", role: .destructive) {
                if let cfg = buildValidatedConfig() {
                    docker.restartProfile(config: cfg)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Profile '\(profileName)' is currently running. Colima requires a VM restart for new CPU, memory, mount, or network settings to take effect.")
        }
    }

    private func loadInitialState() {
        if let existingProfile {
            let cfg = docker.loadProfileConfig(existingProfile.name)
            profileName = existingProfile.name
            cpu = cfg.cpu
            memoryGiB = cfg.memoryGiB
            diskGiB = cfg.diskGiB
            arch = cfg.arch
            vmType = cfg.vmType
            mountType = cfg.mountType
            rosetta = cfg.rosetta
            mountInotify = cfg.mountInotify
            networkAddress = cfg.networkAddress
            dnsText = cfg.dnsServers.joined(separator: ", ")
            activateContext = cfg.activateContext
        } else {
            profileName = docker.profiles.contains(where: { $0.name == "default" }) ? "" : "default"
        }
    }

    private func buildValidatedConfig() -> ColimaProfileConfig? {
        guard let validName = ColimaConfigParser.validateProfileName(profileName) else {
            validationError = "Profile name must start with a letter/number and contain only a-z, 0-9, -, or _."
            return nil
        }
        let dnsServers = dnsText
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return ColimaProfileConfig(
            profileName: validName,
            cpu: cpu,
            memoryGiB: memoryGiB,
            diskGiB: diskGiB,
            arch: arch,
            vmType: vmType,
            mountType: mountType,
            rosetta: rosetta,
            mountInotify: mountInotify,
            networkAddress: networkAddress,
            dnsServers: dnsServers,
            activateContext: activateContext
        )
    }

    private func submit() {
        validationError = nil
        guard let cfg = buildValidatedConfig() else { return }
        if isEditingRunningVM {
            showRestartConfirm = true
        } else {
            docker.startProfile(config: cfg)
            dismiss()
        }
    }
}
