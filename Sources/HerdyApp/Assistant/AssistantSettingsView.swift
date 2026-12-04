import HerdyCore
import SwiftUI

struct AssistantSettingsView: View {
    @ObservedObject var assistant: AssistantViewModel

    @State private var provider = AssistantProvider.openAI
    @State private var profile = AssistantProfile(provider: .openAI)
    @State private var key = ""
    @State private var hasSavedKey = false
    @State private var message: String?
    @State private var error: String?
    @State private var confirmRemoval = false
    @State private var saveTask: Task<Void, Never>?
    @State private var connectionTest: Task<Void, Never>?
    @State private var connectionResult: Result<Void, Error>?

    var body: some View {
        GroupBox("AI Assistant") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Edit profile", selection: $provider) {
                    ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
                }
                TextField("Base URL", text: $profile.baseURL, prompt: Text(provider.defaultBaseURL))
                TextField("Model ID", text: $profile.model)
                SecureField(hasSavedKey ? "Replacement API key" : "API key", text: $key)
                if hasSavedKey {
                    Text("API key saved in macOS Keychain.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let endpoint = try? AssistantEndpoint(profile.baseURL), endpoint.isLoopback {
                    Text("API key is optional for this loopback endpoint.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Stream responses", isOn: $profile.streaming)
                Toggle("Allow site tools and action proposals", isOn: $profile.siteActions)
                HStack {
                    Button("Save Profile", action: saveProfile)
                    .buttonStyle(.borderedProminent)
                    Button("Test Connection", action: testConnection)
                        .disabled(connectionTest != nil)
                        .help("Send a short test prompt using the current fields.")
                    if hasSavedKey {
                        Button("Remove API Key…") { confirmRemoval = true }
                    }
                    Spacer()
                    if assistant.settings.activeProvider == provider {
                        Text("Active profile").foregroundStyle(.secondary)
                    } else {
                        Button("Use Saved Profile") {
                            run {
                                try assistant.useProvider(provider)
                                message = "\(provider.title) is active."
                            }
                        }
                    }
                }
                if connectionTest != nil {
                    ProgressView("Testing connection…").controlSize(.small)
                } else if let connectionResult {
                    switch connectionResult {
                    case .success:
                        Label("Connection successful.", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case .failure(let error):
                        Text(error.localizedDescription).font(.caption).foregroundStyle(.red)
                    }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if let error = error ?? assistant.settingsError { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .padding(8)
            .disabled(saveTask != nil)
        }
        .onAppear {
            provider = assistant.settings.activeProvider
            loadProfile()
        }
        .onChange(of: provider) { loadProfile() }
        .onChange(of: profile.baseURL) { refreshKeyStatus() }
        .onChange(of: profile) { resetConnectionTest() }
        .onChange(of: key) { resetConnectionTest() }
        .onDisappear {
            resetConnectionTest()
            saveTask?.cancel()
        }
        .alert("Remove this API key?", isPresented: $confirmRemoval) {
            Button("Remove API Key", role: .destructive) {
                run {
                    try assistant.removeKey(for: provider, baseURL: profile.baseURL)
                    resetConnectionTest()
                    refreshKeyStatus()
                    message = "API key removed."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove the stored key for \(provider.title) at \((try? AssistantEndpoint(profile.baseURL).host) ?? "this endpoint").")
        }
    }

    private func loadProfile() {
        resetConnectionTest()
        profile = assistant.settings[provider]
        key = ""
        message = nil
        error = nil
        refreshKeyStatus()
    }

    private func testConnection() {
        guard connectionTest == nil else { return }
        connectionResult = nil
        connectionTest = Task { [profile, provider, key] in
            let result: Result<Void, Error>
            do {
                try await assistant.testConnection(profile, for: provider, key: key)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            connectionResult = result
            connectionTest = nil
        }
    }

    private func saveProfile() {
        error = nil
        message = nil
        saveTask = Task { [profile, provider, key] in
            defer { saveTask = nil }
            do {
                try await assistant.save(profile, for: provider, key: key)
                loadProfile()
                message = "Profile saved."
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func resetConnectionTest() {
        connectionTest?.cancel()
        connectionTest = nil
        connectionResult = nil
    }

    private func refreshKeyStatus() {
        hasSavedKey = false
        guard (try? AssistantEndpoint(profile.baseURL)) != nil else { return }
        do {
            hasSavedKey = try assistant.hasKey(for: provider, baseURL: profile.baseURL)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func run(_ operation: () throws -> Void) {
        error = nil
        message = nil
        do { try operation() }
        catch { self.error = error.localizedDescription }
    }
}
