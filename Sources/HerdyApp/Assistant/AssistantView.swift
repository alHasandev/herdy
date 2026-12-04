import HerdyCore
import SwiftUI

struct AssistantView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var assistant: AssistantViewModel

    @State private var draft = ""
    @State private var attachedLogs: String?
    @State private var showContext = false
    @State private var showLogReview = false
    @State private var showsConfirmation = false

    private var selectedSite: DetectedSite? {
        viewModel.sites.first { AssistantSite($0) == assistant.site }
    }

    private var context: String? { selectedSite.map { viewModel.assistantContext(for: $0) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .onAppear {
            validateSite()
            showsConfirmation = assistant.confirmation != nil
        }
        .onDisappear { assistant.stop() }
        .onChange(of: viewModel.sites) { validateSite() }
        .onChange(of: assistant.session) { clearDraft() }
        .onChange(of: assistant.confirmation?.id) { showsConfirmation = assistant.confirmation != nil }
        .alert("Confirm Site Action", isPresented: $showsConfirmation, presenting: assistant.confirmation) { request in
            Button(request.proposal.action.title, role: request.proposal.action == .stop ? .destructive : nil) {
                resolve(request, approved: true)
            }
            Button("Decline", role: .cancel) { resolve(request, approved: false) }
        } message: { request in
            Text("\(request.proposal.action.title) for \(request.siteName)?")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Assistant").font(.title2.bold())
            Spacer()
            Picker("Site", selection: Binding(get: { assistant.site }, set: { assistant.selectSite($0) })) {
                Text("General").tag(nil as AssistantSite?)
                ForEach(viewModel.sites) { site in
                    Text(verbatim: site.name).tag(Optional(AssistantSite(site)))
                }
            }
            .fixedSize()
            Button("New Chat") {
                assistant.newChat()
                clearDraft()
            }
            .disabled(assistant.turns.isEmpty)
        }
        .padding(16)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if assistant.turns.isEmpty {
                        Text(selectedSite == nil ? "Ask about local development." : "Ask about this site's runtime, health, or logs.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(assistant.turns) { turn in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("You").font(.caption.bold()).foregroundStyle(.secondary)
                            Text(verbatim: turn.user).textSelection(.enabled)
                            if turn.usedLogs {
                                Text("Turn included logs and stays out of future requests.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !turn.answer.isEmpty {
                                Text("Assistant").font(.caption.bold()).foregroundStyle(.secondary)
                                Text(verbatim: turn.answer).textSelection(.enabled)
                            }
                            if let outcome = turn.outcome {
                                Label {
                                    Text(verbatim: outcome.message)
                                } icon: {
                                    Image(systemName: outcome.isError ? "exclamationmark.circle" : "checkmark.circle")
                                }
                                .font(.callout)
                                .padding(8)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                .textSelection(.enabled)
                            }
                            if !turn.summary.isEmpty {
                                Text(verbatim: turn.summary).textSelection(.enabled)
                            }
                            if let error = turn.error {
                                Text(error).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if assistant.isWorking {
                        ProgressView().controlSize(.small).accessibilityLabel("Waiting for Assistant")
                    }
                    Color.clear.frame(height: 1).id("transcript-end").accessibilityHidden(true)
                }
                .padding(16)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: assistant.turns.last?.id) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.answer) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.summary) { proxy.scrollTo("transcript-end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let endpoint = try? AssistantEndpoint(assistant.profile.baseURL)
                Text([assistant.settings.activeProvider.title, endpoint?.host, configuredModel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(configuredModel == nil ? "Configure Provider…" : "AI Settings") { viewModel.selectedTab = .settings }
                    .buttonStyle(.link)
            }
            if let context {
                DisclosureGroup("Site context", isExpanded: $showContext) {
                    Text(verbatim: context)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                }
                HStack {
                    Button(attachedLogs == nil ? "Review Process Logs…" : "Review Attached Logs…") {
                        showLogReview = true
                    }
                    .disabled(!hasProcessLogs && attachedLogs == nil)
                    if attachedLogs != nil {
                        Button("Remove Logs") { attachedLogs = nil }
                    }
                }
            }
            if let error = assistant.sendError ?? assistant.settingsError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack(alignment: .bottom) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.roundedBorder)
                if assistant.isWorking {
                    Button("Stop") { assistant.stop() }
                } else {
                    Button("Send") { send() }
                        .keyboardShortcut(.return, modifiers: [.command])
                        .buttonStyle(.borderedProminent)
                        .disabled(assistant.confirmation != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(16)
        .sheet(isPresented: $showLogReview) {
            if let site = selectedSite {
                AssistantLogReview(
                    excerpt: attachedLogs ?? AssistantLogExcerpt.make(from: viewModel.logs, siteID: site.id),
                    destination: (try? AssistantEndpoint(assistant.profile.baseURL).host) ?? "the configured endpoint"
                ) { attachedLogs = $0 }
                .id(assistant.session)
            }
        }
    }

    private var configuredModel: String? { assistant.profile.model.isEmpty ? nil : assistant.profile.model }

    private var hasProcessLogs: Bool {
        guard let site = selectedSite else { return false }
        return viewModel.logs.contains { $0.source == site.id }
    }

    private func send() {
        if assistant.send(draft, context: context, siteName: selectedSite?.name, logs: attachedLogs) {
            draft = ""
            attachedLogs = nil
        }
    }

    private func resolve(_ request: AssistantViewModel.Confirmation, approved: Bool) {
        assistant.resolve(request, approved: approved) { action, site in
            await viewModel.performAssistantAction(action, on: site)
        }
    }

    private func validateSite() {
        if assistant.site != nil, selectedSite == nil { assistant.selectSite(nil) }
    }

    private func clearDraft() {
        draft = ""
        attachedLogs = nil
        showLogReview = false
        showContext = false
    }
}

private struct AssistantLogReview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var excerpt: String
    let destination: String
    let attach: (String) -> Void

    init(excerpt: String, destination: String, attach: @escaping (String) -> Void) {
        _excerpt = State(initialValue: excerpt)
        self.destination = destination
        self.attach = attach
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Process Logs").font(.headline)
            Text("Edit the excerpt before sending it to \(destination) with your next message.")
                .foregroundStyle(.secondary)
            TextEditor(text: $excerpt)
                .font(.body.monospaced())
                .border(.quaternary)
                .accessibilityLabel("Log excerpt")
            if !AssistantLogExcerpt.fits(excerpt) {
                Text("Keep the excerpt within 40 lines and 8 KiB.").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Attach Logs") {
                    attach(excerpt)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !AssistantLogExcerpt.fits(excerpt))
            }
        }
        .padding(18)
        .frame(minWidth: 520, minHeight: 340)
    }
}
