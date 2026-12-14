import HerdyCore
import SwiftUI

struct DBConnectionSheetView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var appViewModel: AppViewModel
    let existing: DatabaseConnectionConfig?
    let prefill: DatabaseConnectionConfig?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var engine: DatabaseEngine
    @State private var host: String
    @State private var portInput: String
    @State private var username: String
    @State private var password: String
    @State private var defaultDatabase: String
    @State private var redisDBInput: String

    @State private var isTesting = false
    @State private var testStatus: String?
    @State private var testSucceeded = false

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
        let initialEngine = source?.engine ?? .mysql
        _name = State(initialValue: source?.name ?? "")
        _engine = State(initialValue: initialEngine)
        _host = State(initialValue: source?.host ?? "127.0.0.1")
        _portInput = State(initialValue: String(source?.port ?? initialEngine.defaultPort))
        _username = State(initialValue: source?.username ?? (initialEngine == .mysql ? "root" : (initialEngine == .postgresql ? "postgres" : "")))
        _password = State(initialValue: source?.password ?? "")
        _defaultDatabase = State(initialValue: source?.defaultDatabase ?? "")
        _redisDBInput = State(initialValue: String(source?.redisDB ?? 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "New Database Connection" : "Edit Database Connection")
                .font(.title2.bold())

            Form {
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
                HStack {
                    TextField("Host", text: $host)
                    TextField("Port", text: $portInput)
                        .frame(width: 90)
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
            .formStyle(.grouped)

            if let testStatus {
                HStack(spacing: 8) {
                    Image(systemName: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(testSucceeded ? .green : .red)
                    Text(testStatus)
                        .font(.caption)
                        .lineLimit(2)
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
                .disabled(isTesting)

                Spacer()

                Button("Cancel") { dismiss() }
                Button(existing == nil ? "Save Connection" : "Update") {
                    let config = buildConfig()
                    appViewModel.saveDatabaseConnection(config)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 470, height: 430)
    }

    private func buildConfig() -> DatabaseConnectionConfig {
        let source = existing ?? prefill
        let sameEngine = (engine == source?.engine)
        return DatabaseConnectionConfig(
            id: existing?.id ?? UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            engine: engine,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : host,
            port: Int(portInput) ?? engine.defaultPort,
            username: username,
            password: password,
            defaultDatabase: defaultDatabase,
            redisDB: Int(redisDBInput) ?? 0,
            socketPath: sameEngine ? source?.socketPath : nil,
            clientBinDirectory: sameEngine ? source?.clientBinDirectory : nil
        )
    }

    private func testConnection() {
        isTesting = true
        testStatus = nil
        let cfg = buildConfig()
        Task {
            do {
                let ver = try await dbViewModel.dbManager.testConnection(cfg)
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
