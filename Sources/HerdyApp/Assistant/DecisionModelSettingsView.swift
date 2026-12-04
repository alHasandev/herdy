import HerdyCore
import SwiftUI

struct DecisionModelSettingsView: View {
    @ObservedObject var assistant: AssistantViewModel

    @State private var draft = DecisionModelProfile()
    @State private var key = ""
    @State private var hasSavedKey = false
    @State private var status: String?
    @State private var error: String?
    @State private var test: Task<Void, Never>?
    @State private var testResult: Result<Void, Error>?
    @State private var confirmRemoval = false
    @State private var saveTask: Task<Void, Never>?

    private var isSeparateEndpoint: Bool {
        switch draft.connection {
        case .jev, .clef, .custom: return true
        case .off, .chatGateway: return false
        }
    }

    private var connection: Binding<DecisionModelConnection> {
        Binding(get: { draft.connection }, set: { connection in
            guard connection != draft.connection else { return }
            resetFeedback()
            draft.connection = connection
            draft.model = connection.defaultModel
            key = ""
            refreshKeyStatus()
        })
    }

    var body: some View {
        GroupBox("Decision Model") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Connection", selection: connection) {
                    ForEach(DecisionModelConnection.allCases) { Text($0.title).tag($0) }
                }
                if draft.connection != .off {
                    modelFields
                }
                HStack {
                    Button("Save Decision Model", action: saveProfile)
                    .buttonStyle(.borderedProminent)
                    .disabled(test != nil)

                    if draft.connection != .off {
                        Button("Test Decision Connection", action: testConnection)
                            .disabled(test != nil || draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("Send a synthetic choice question using the current fields.")
                    }
                    if isSeparateEndpoint, hasSavedKey {
                        Button("Remove Decision Key…") { confirmRemoval = true }
                    }
                }
                if test != nil {
                    ProgressView("Testing decision connection…").controlSize(.small)
                } else if let testResult {
                    switch testResult {
                    case .success:
                        Label("Decision connection successful.", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case .failure(let error):
                        Text(error.localizedDescription).font(.caption).foregroundStyle(.red)
                    }
                } else if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .disabled(saveTask != nil)
        }
        .onAppear {
            draft = assistant.settings.decision ?? DecisionModelProfile()
            refreshKeyStatus()
        }
        .onChange(of: draft.baseURL) { refreshKeyStatus() }
        .onChange(of: draft.cloudflareAccountID) { refreshKeyStatus() }
        .onChange(of: draft) { cancelTest() }
        .onChange(of: key) { cancelTest() }
        .onChange(of: assistant.profile) {
            if draft.connection == .chatGateway { resetFeedback() }
        }
        .onChange(of: assistant.settings.activeProvider) {
            if draft.connection == .chatGateway { resetFeedback() }
        }
        .onDisappear {
            cancelTest()
            saveTask?.cancel()
        }
        .alert("Remove this decision model key?", isPresented: $confirmRemoval) {
            Button("Remove Key", role: .destructive) {
                perform {
                    try assistant.removeDecisionKey(draft)
                    key = ""
                    refreshKeyStatus()
                    status = "Decision model key removed."
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var modelFields: some View {
        switch draft.connection {
        case .chatGateway:
            if let endpoint = try? AssistantEndpoint(assistant.profile.baseURL) {
                LabeledContent("Active chat endpoint", value: endpoint.baseURL.absoluteString)
            }
        case .custom:
            TextField("Base URL", text: $draft.baseURL, prompt: Text("https://gateway.example/v1"))
        case .clef:
            TextField("Cloudflare Account ID", text: $draft.cloudflareAccountID)
        case .off, .jev:
            EmptyView()
        }

        HStack {
            TextField("Decision Model ID", text: $draft.model)
            if draft.connection == .chatGateway || draft.connection == .custom {
                Menu("9Router Models") {
                    Button("Jev 1.14") { draft.model = "openrouter/typesafe/jev-1.14" }
                    Button("Clef Flash") { draft.model = "cf/@cf/cloudflare/clef-flash" }
                }
                .fixedSize()
            }
        }
        if isSeparateEndpoint {
            let label = draft.connection == .clef ? "API token" : "API key"
            SecureField(hasSavedKey ? "Replacement \(label)" : label, text: $key)
            if hasSavedKey {
                Text("Credential saved in macOS Keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func saveProfile() {
        resetFeedback()
        saveTask = Task { [profile = draft, credential = key] in
            defer { saveTask = nil }
            do {
                try await assistant.saveDecisionProfile(profile, key: credential)
                draft = assistant.settings.decision ?? DecisionModelProfile()
                key = ""
                status = draft.connection == .off ? "Decision model disabled." : "Decision model settings saved."
                refreshKeyStatus()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func testConnection() {
        resetFeedback()
        test = Task { [draft, key] in
            do {
                try await assistant.testDecisionConnection(draft, key: key)
                guard !Task.isCancelled else { return }
                testResult = .success(())
            } catch {
                guard !Task.isCancelled else { return }
                testResult = .failure(error)
            }
            test = nil
        }
    }

    private func refreshKeyStatus() {
        hasSavedKey = false
        if draft.connection == .custom, (try? AssistantEndpoint(draft.baseURL)) == nil { return }
        do {
            hasSavedKey = try assistant.hasDecisionKey(draft)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func cancelTest() {
        test?.cancel()
        test = nil
        testResult = nil
    }

    private func resetFeedback() {
        cancelTest()
        status = nil
        error = nil
    }

    private func perform(_ operation: () throws -> Void) {
        resetFeedback()
        do { try operation() }
        catch { self.error = error.localizedDescription }
    }
}
