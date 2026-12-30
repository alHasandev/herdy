import HerdyCore
import SwiftUI

struct AssistantView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var assistant: AssistantViewModel
    @Environment(\.openWindow) private var openWindow

    @State private var draft = ""
    @State private var attachedLogs: String?
    @State private var showContext = false
    @State private var showLogReview = false
    @State private var showsConfirmation = false
    @FocusState private var isDraftFocused: Bool

    private let chatWidth: CGFloat = 720

    private var selectedSite: DetectedSite? {
        viewModel.sites.first { AssistantSite($0) == assistant.site }
    }

    private var context: String? { selectedSite.map { viewModel.assistantContext(for: $0) } }

    var body: some View {
        GeometryReader { geometry in
            let showsSidebar = geometry.size.width >= (assistant.openCanvasID == nil ? 780 : 1080)

            HStack(spacing: 0) {
                if showsSidebar {
                    contextSidebar
                    Divider()
                }
                HSplitView {
                    VStack(spacing: 0) {
                        header(showsSidebar: showsSidebar)
                        Divider()
                        if assistant.turns.isEmpty {
                            welcome
                        } else {
                            transcript
                        }
                        composer
                    }
                    .frame(minWidth: assistant.openCanvasID == nil ? 0 : 350, maxWidth: .infinity)
                    if let id = assistant.openCanvasID, let diagram = assistant.openFlowchart {
                        AssistantCanvasPanel(diagram: diagram, close: assistant.closeCanvas)
                            .id(id)
                            .frame(minWidth: min(440, max(265, geometry.size.width * 0.43)))
                    }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

    private var newChatButton: some View {
        Button {
            assistant.newChat()
            clearDraft()
            isDraftFocused = true
        } label: {
            Label("New Chat", systemImage: "square.and.pencil")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(assistant.turns.isEmpty)
    }

    private var contextSidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            newChatButton
                .controlSize(.large)

            VStack(alignment: .leading, spacing: 6) {
                Text("Chat context")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .accessibilityAddTraits(.isHeader)

                ScrollView {
                    LazyVStack(spacing: 2) {
                        contextRow("General", icon: "bubble.left", site: nil)
                        ForEach(viewModel.sites) { site in
                            contextRow(site.name, icon: "globe", site: AssistantSite(site))
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 184)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.45))
    }

    private func contextRow(_ title: String, icon: String, site: AssistantSite?) -> some View {
        let isSelected = assistant.site == site
        return Button {
            assistant.selectSite(site)
        } label: {
            Label {
                Text(verbatim: title)
                    .lineLimit(1)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.13))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(title)
    }

    private func header(showsSidebar: Bool) -> some View {
        HStack(spacing: 12) {
            Label("AI Assistant", systemImage: "bubble.left.and.text.bubble.right")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if showsSidebar {
                Text(verbatim: selectedSite?.name ?? "General")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(selectedSite?.name ?? "General")
            } else {
                Picker("Chat context", selection: Binding(get: { assistant.site }, set: { assistant.selectSite($0) })) {
                    Text("General").tag(nil as AssistantSite?)
                    ForEach(viewModel.sites) { site in
                        Text(verbatim: site.name).tag(Optional(AssistantSite(site)))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
                newChatButton.fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: selectedSite == nil ? "bubble.left.and.text.bubble.right" : "globe")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)

                Text(selectedSite.map { "Ask about \($0.name)" } ?? "What are you working on?")
                    .font(.largeTitle.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(selectedSite == nil ? "Get help with your local development setup." : "Check the site's runtime, health, or process logs.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8)], spacing: 8) {
                    ForEach(suggestions, id: \.title) { suggestion in
                        Button {
                            draft = suggestion.prompt
                            isDraftFocused = true
                        } label: {
                            Label(suggestion.title, systemImage: suggestion.icon)
                                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .help(suggestion.prompt)
                    }
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 20)
            .padding(.vertical, 42)
            .frame(maxWidth: .infinity)
        }
    }

    private var suggestions: [(title: String, icon: String, prompt: String)] {
        if selectedSite == nil {
            return [
                ("Local HTTPS", "lock", "How do I set up HTTPS for a local site in Herdy?"),
                ("Choose a runtime", "cpu", "How do I choose a runtime for a local project in Herdy?"),
                ("Site won't load", "exclamationmark.circle", "What should I check when a local site won't load?")
            ]
        }
        return [
            ("Environment", "checklist", "Use diagnose_site to explain the last Varlock check and how to fix any environment issues without showing values."),
            ("Runtime status", "cpu", "What does this site's runtime and process status tell me?"),
            ("Site health", "heart.text.square", "What does the current site health indicate, and what should I check next?"),
            ("Diagnose logs", "doc.text.magnifyingglass", "Help me diagnose this site from the process logs I review and attach.")
        ]
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(assistant.turns) { turn in
                        transcriptTurn(turn)
                    }
                    if assistant.isWorking {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                            Text("Assistant is responding…")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    Color.clear.frame(height: 1).id("transcript-end").accessibilityHidden(true)
                }
                .frame(maxWidth: chatWidth)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: assistant.turns.last?.id) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.answer) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.outcome?.message) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.diagnosis?.result) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.summary) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.turns.last?.error) { proxy.scrollTo("transcript-end", anchor: .bottom) }
            .onChange(of: assistant.isWorking) { proxy.scrollTo("transcript-end", anchor: .bottom) }
        }
    }

    private func transcriptTurn(_ turn: AssistantViewModel.Turn) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !turn.user.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("You").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(verbatim: turn.user).textSelection(.enabled)
                    if turn.usedLogs {
                        Label("Turn included logs and stays out of future requests.", systemImage: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if !turn.answer.isEmpty || turn.outcome != nil || turn.diagnosis != nil || turn.flowchart != nil ||
                !turn.summary.isEmpty || turn.error != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Assistant", systemImage: "bubble.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !turn.answer.isEmpty {
                        AssistantMarkdown(source: turn.answer)
                    }
                    if let outcome = turn.outcome {
                        Label {
                            Text(verbatim: outcome.message)
                        } icon: {
                            Image(systemName: outcome.isError ? "exclamationmark.circle" : "checkmark.circle")
                                .foregroundStyle(outcome.isError ? Color.red : Color.green)
                        }
                        .font(.callout)
                        .padding(8)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .textSelection(.enabled)
                    }
                    if let diagnosis = turn.diagnosis {
                        AssistantDiagnosisView(diagnosis: diagnosis.result) {
                            viewModel.openAssistantDiagnosis(diagnosis.target)
                        }
                    }
                    if let diagram = turn.flowchart {
                        AssistantFlowchartView(
                            diagram: diagram,
                            openCanvas: { assistant.showCanvas(for: turn.id) },
                            openFullscreen: { openWindow(id: AssistantCanvasWindow.sceneID, value: turn.id) }
                        )
                    }
                    if !turn.summary.isEmpty {
                        AssistantMarkdown(source: turn.summary)
                    }
                    if let error = turn.error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let endpoint = try? AssistantEndpoint(assistant.profile.baseURL)
                Text([assistant.settings.activeProvider.title, endpoint?.host, configuredModel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(configuredModel == nil ? "Configure Provider…" : "AI Settings") { viewModel.selectedTab = .settings }
                    .buttonStyle(.link)
            }
            if let context {
                HStack(spacing: 8) {
                    Button {
                        assistant.diagnoseSelectedSite(using: viewModel.diagnoseAssistantSite)
                    } label: {
                        Label("Diagnose", systemImage: "stethoscope")
                    }
                    .disabled(assistant.isWorking || assistant.confirmation != nil)
                    .help("Check site health and run local validation if Varlock is enabled. Site tools may share failing variable names and issue types with the provider.")
                    Button {
                        showContext.toggle()
                    } label: {
                        Label("Site Context", systemImage: "info.circle")
                    }
                    .popover(isPresented: $showContext) {
                        ScrollView {
                            Text(verbatim: context)
                                .font(.callout.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(12)
                        }
                        .frame(width: 320, height: 180)
                    }

                    Button {
                        showLogReview = true
                    } label: {
                        Label(attachedLogs == nil ? "Review Process Logs…" : "Review Attached Logs…", systemImage: "paperclip")
                    }
                    .disabled(!hasProcessLogs && attachedLogs == nil)
                    if attachedLogs != nil {
                        Button("Remove Logs") { attachedLogs = nil }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if let error = assistant.sendError ?? assistant.settingsError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack(alignment: .bottom) {
                TextField("Message Assistant", text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.plain)
                    .focused($isDraftFocused)
                    // The numeric keypad's Enter produces U+0003 instead of Return.
                    .onKeyPress(keys: [.return, "\u{3}"], phases: [.down, .repeat], action: handleDraftReturn)
                    .padding(.vertical, 4)
                if assistant.isWorking {
                    Button {
                        assistant.stop()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        send()
                    } label: {
                        Label("Send", systemImage: "arrow.up")
                    }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .buttonStyle(.borderedProminent)
                    .disabled(assistant.confirmation != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(12)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isDraftFocused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: chatWidth)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) { Divider() }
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

    private func handleDraftReturn(_ press: KeyPress) -> KeyPress.Result {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
              !editor.hasMarkedText() else { return .ignored }

        switch press.modifiers.subtracting(.numericPad) {
        case []:
            if press.phase == .down { send() }
        case .shift:
            // Insert through the field editor to preserve the caret and undo behavior.
            editor.insertText("\n", replacementRange: editor.selectedRange())
        default:
            return .ignored
        }
        return .handled
    }

    private func send() {
        if assistant.send(draft, context: context, siteName: selectedSite?.name, logs: attachedLogs,
                          readSite: viewModel.readAssistantSite) {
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
