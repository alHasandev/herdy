import AppKit
import HerdyCore
import SwiftUI

struct DBConnectionSheetView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var appViewModel: AppViewModel
    let existing: DatabaseConnectionConfig?
    let prefill: DatabaseConnectionConfig?
    @Environment(\.dismiss) private var dismiss

    private let connectionID: String

    @State private var name: String
    @State private var engine: DatabaseEngine
    @State private var host: String
    @State private var portInput: String
    @State private var username: String
    @State private var password: String
    @State private var defaultDatabase: String
    @State private var redisDBInput: String

    // SSH Tunnel
    @State private var sshEnabled: Bool
    @State private var sshHost: String
    @State private var sshPortInput: String
    @State private var sshUsername: String
    @State private var sshAuthMethod: SSHAuthMethod
    @State private var sshPrivateKeyPath: String
    @State private var sshJumpHost: String
    @State private var sshPasswordInput: String = ""
    @State private var sshPassphraseInput: String = ""
    @State private var hasSavedSSHPassword: Bool
    @State private var hasSavedSSHPassphrase: Bool
    @State private var clearSavedSSHPassword: Bool = false
    @State private var clearSavedSSHPassphrase: Bool = false

    @State private var isTesting = false
    @State private var testStatus: String?
    @State private var testSucceeded = false
    @State private var saveError: String?

    init(
        dbViewModel: HerdyDBViewModel,
        appViewModel: AppViewModel,
        existing: DatabaseConnectionConfig?,
        prefill: DatabaseConnectionConfig? = nil
    ) {
        self.dbViewModel = dbViewModel
        self.appViewModel = appViewModel
        self.existing = existing
        self.prefill = prefill

        let source = existing ?? prefill
        let resolvedID = existing?.id ?? UUID().uuidString
        self.connectionID = resolvedID

        let initialEngine = source?.engine ?? .mysql
        _name = State(initialValue: source?.name ?? "")
        _engine = State(initialValue: initialEngine)
        _host = State(initialValue: source?.host ?? "127.0.0.1")
        _portInput = State(initialValue: String(source?.port ?? initialEngine.defaultPort))
        _username = State(initialValue: source?.username ?? (initialEngine == .mysql ? "root" : (initialEngine == .postgresql ? "postgres" : "")))
        _password = State(initialValue: source?.password ?? "")
        _defaultDatabase = State(initialValue: source?.defaultDatabase ?? "")
        _redisDBInput = State(initialValue: String(source?.redisDB ?? 0))

        let ssh = source?.sshTunnel
        _sshEnabled = State(initialValue: ssh?.enabled ?? false)
        _sshHost = State(initialValue: ssh?.host ?? "")
        _sshPortInput = State(initialValue: ssh?.port.map(String.init) ?? "")
        _sshUsername = State(initialValue: ssh?.username ?? "")
        _sshAuthMethod = State(initialValue: ssh?.authMethod ?? .agent)
        _sshPrivateKeyPath = State(initialValue: ssh?.privateKeyPath ?? "")
        _sshJumpHost = State(initialValue: ssh?.jumpHost ?? "")

        if let existingID = existing?.id {
            _hasSavedSSHPassword = State(initialValue: dbViewModel.hasSSHSecret(for: existingID, kind: .password))
            _hasSavedSSHPassphrase = State(initialValue: dbViewModel.hasSSHSecret(for: existingID, kind: .passphrase))
        } else {
            _hasSavedSSHPassword = State(initialValue: false)
            _hasSavedSSHPassphrase = State(initialValue: false)
        }
    }

    private var canSave: Bool {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasName { return false }
        if sshEnabled && sshHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(existing == nil ? "New Database Connection" : "Edit Database Connection")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

            Divider()

            Form {
                Section("Database") {
                    Picker("Engine", selection: $engine) {
                        ForEach(DatabaseEngine.allCases) { eng in
                            Text(eng.displayName).tag(eng)
                        }
                    }
                    .onChange(of: engine) { _, newEngine in
                        if existing == nil {
                            portInput = String(newEngine.defaultPort)
                            username = newEngine == .mysql ? "root" : (newEngine == .postgresql ? "postgres" : "")
                        }
                    }

                    TextField("Connection Name", text: $name)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Host", text: $host)
                            TextField("Port", text: $portInput)
                                .frame(width: 90)
                        }
                        if sshEnabled {
                            Text("Host and port as seen from the SSH server (e.g. 127.0.0.1).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if engine != .redis {
                        TextField("Username", text: $username)
                    }
                    SecureField("Password", text: $password)

                    if engine == .redis {
                        TextField("Default DB (0-15)", text: $redisDBInput)
                    } else {
                        TextField("Default Database", text: $defaultDatabase)
                    }
                }

                Section("SSH Tunnel") {
                    Toggle("Connect over SSH Tunnel", isOn: $sshEnabled.animation(.easeInOut(duration: 0.15)))

                    if sshEnabled {
                        HStack {
                            TextField("SSH Host", text: $sshHost, prompt: Text("bastion.example.com or ~/.ssh/config alias"))
                            TextField("Port", text: $sshPortInput, prompt: Text("22"))
                                .frame(width: 80)
                        }

                        TextField("SSH Username", text: $sshUsername, prompt: Text("Optional (uses ~/.ssh/config)"))

                        Picker("Authentication", selection: $sshAuthMethod) {
                            ForEach(SSHAuthMethod.allCases) { method in
                                Text(method.displayName).tag(method)
                            }
                        }

                        if sshAuthMethod == .privateKey {
                            HStack {
                                TextField("Private Key", text: $sshPrivateKeyPath, prompt: Text("~/.ssh/id_ed25519"))
                                Button("Browse…") {
                                    browsePrivateKey()
                                }
                            }

                            HStack {
                                SecureField(
                                    "Key Passphrase",
                                    text: $sshPassphraseInput,
                                    prompt: Text(
                                        hasSavedSSHPassphrase && !clearSavedSSHPassphrase
                                            ? "Saved in Keychain (leave blank to keep)"
                                            : "Optional"
                                    )
                                )
                                if hasSavedSSHPassphrase && !clearSavedSSHPassphrase && sshPassphraseInput.isEmpty {
                                    Button("Clear") {
                                        clearSavedSSHPassphrase = true
                                    }
                                    .controlSize(.small)
                                }
                            }
                        } else if sshAuthMethod == .password {
                            HStack {
                                SecureField(
                                    "SSH Password",
                                    text: $sshPasswordInput,
                                    prompt: Text(
                                        hasSavedSSHPassword && !clearSavedSSHPassword
                                            ? "Saved in Keychain (leave blank to keep)"
                                            : "Required"
                                    )
                                )
                                if hasSavedSSHPassword && !clearSavedSSHPassword && sshPasswordInput.isEmpty {
                                    Button("Clear") {
                                        clearSavedSSHPassword = true
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }

                        TextField("Jump Host (ProxyJump)", text: $sshJumpHost, prompt: Text("Optional, e.g. user@jump-host:22"))
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                if let saveError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(saveError)
                            .font(.caption)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let testStatus {
                    HStack(spacing: 8) {
                        Image(systemName: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(testSucceeded ? .green : .red)
                        Text(testStatus)
                            .font(.caption)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack {
                    Button {
                        testConnection()
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Test Connection")
                        }
                    }
                    .disabled(isTesting || (sshEnabled && sshHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

                    Spacer()

                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(existing == nil ? "Save Connection" : "Update") {
                        saveAndDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 540, height: 540)
    }

    private func browsePrivateKey() {
        let panel = NSOpenPanel()
        panel.title = "Select SSH Private Key"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        if FileManager.default.fileExists(atPath: sshDir.path) {
            panel.directoryURL = sshDir
        }

        if panel.runModal() == .OK, let url = panel.url {
            sshPrivateKeyPath = url.path
        }
    }

    private func buildConfig() -> DatabaseConnectionConfig {
        let source = existing ?? prefill
        let sameEngine = (engine == source?.engine)

        let cleanSSHHost = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedSSHPort = Int(sshPortInput.trimmingCharacters(in: .whitespacesAndNewlines))
        let tunnelConfig: SSHTunnelConfig? = sshEnabled
            ? SSHTunnelConfig(
                enabled: true,
                host: cleanSSHHost,
                port: parsedSSHPort,
                username: sshUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                authMethod: sshAuthMethod,
                privateKeyPath: sshPrivateKeyPath.trimmingCharacters(in: .whitespacesAndNewlines),
                jumpHost: sshJumpHost.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            : nil

        return DatabaseConnectionConfig(
            id: connectionID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            engine: engine,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: Int(portInput) ?? engine.defaultPort,
            username: username,
            password: password,
            defaultDatabase: defaultDatabase,
            redisDB: Int(redisDBInput) ?? 0,
            socketPath: (sameEngine && !sshEnabled) ? source?.socketPath : nil,
            clientBinDirectory: sameEngine ? source?.clientBinDirectory : nil,
            sshTunnel: tunnelConfig
        )
    }

    private func buildRuntimeSecrets() -> SSHRuntimeSecrets? {
        guard sshEnabled else { return nil }
        let effectivePassword: String?
        if !sshPasswordInput.isEmpty {
            effectivePassword = sshPasswordInput
        } else if clearSavedSSHPassword {
            effectivePassword = ""
        } else {
            effectivePassword = nil
        }

        let effectivePassphrase: String?
        if !sshPassphraseInput.isEmpty {
            effectivePassphrase = sshPassphraseInput
        } else if clearSavedSSHPassphrase {
            effectivePassphrase = ""
        } else {
            effectivePassphrase = nil
        }

        return SSHRuntimeSecrets(password: effectivePassword, passphrase: effectivePassphrase)
    }

    private func saveAndDismiss() {
        saveError = nil
        let config = buildConfig()
        do {
            try dbViewModel.saveSSHSecrets(
                for: config,
                password: sshPasswordInput.isEmpty ? nil : sshPasswordInput,
                clearPassword: clearSavedSSHPassword && sshPasswordInput.isEmpty,
                passphrase: sshPassphraseInput.isEmpty ? nil : sshPassphraseInput,
                clearPassphrase: clearSavedSSHPassphrase && sshPassphraseInput.isEmpty
            )
            appViewModel.saveDatabaseConnection(config)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func testConnection() {
        isTesting = true
        saveError = nil
        testStatus = nil
        let cfg = buildConfig()
        let secrets = buildRuntimeSecrets()
        Task {
            do {
                let ver = try await dbViewModel.dbManager.testConnection(cfg, sshSecrets: secrets)
                testSucceeded = true
                testStatus = "Connected: \(ver)"
            } catch {
                testSucceeded = false
                testStatus = error.localizedDescription
            }
            isTesting = false
        }
    }
}
