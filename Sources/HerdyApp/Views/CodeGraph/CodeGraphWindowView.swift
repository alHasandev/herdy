import AppKit
import HerdyCore
import SwiftUI

@MainActor
struct CodeGraphWindowView: View {
    @StateObject private var model: CodeGraphWindowModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var windowState
    @State private var confirmsBuild = false
    @State private var exportError: String?
    private let exportFormats: [DiagramExportFormat] = [.png, .jpg, .webp, .markdown]

    init(site: DetectedSite, index: CodeGraphIndex) {
        _model = StateObject(wrappedValue: CodeGraphWindowModel(index: index, sitePath: site.path))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let error = model.refreshError ?? model.indexError, model.status?.isAvailable == true || model.graph != nil {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .lineLimit(2)
                        .help(error)
                    Spacer()
                }
                .font(.callout)
                .padding(10)
                Divider()
            }
            if model.status?.isAvailable == true || model.graph != nil {
                HStack(spacing: 0) {
                    searchPane
                        .frame(width: 220)
                    Divider()
                    graphPane
                        .frame(minWidth: 425, maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    inspector
                        .frame(width: 225)
                }
            } else if model.isLoadingIndex || model.isBuilding {
                ProgressView(model.isBuilding ? "Building Index…" : "Checking Index…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.refreshError ?? model.indexError {
                ContentUnavailableView {
                    Label("Code Graph Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    if model.status != nil {
                        Button("Try Build Again…") { confirmsBuild = true }
                    } else {
                        Button("Check Again") { Task { await model.loadIndex() } }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Build a Code Index", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("GitNexus indexes the entire Git worktree locally.")
                } actions: {
                    Button("Build Index…") { confirmsBuild = true }
                        .disabled(model.status == nil)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await model.loadIndex() }
        .onChange(of: windowState) { _, value in
            if value == .key, model.status != nil {
                Task { await model.loadIndex() }
            }
        }
        .task(id: model.searchRequest) {
            await model.search(model.searchRequest)
        }
        .confirmationDialog("Build Code Index?", isPresented: $confirmsBuild, titleVisibility: .visible) {
            Button("Build Index") { Task { await model.buildIndex() } }
        } message: {
            Text("GitNexus writes index data to \(model.status?.storage.path ?? ".gitnexus/") and updates its local registry. It may add an ignore rule to .git/info/exclude.")
        }
        .alert("Couldn’t Export Code Graph", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            if let root = model.root {
                Text(root.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(root.path)
                    .accessibilityLabel("Git worktree \(root.path)")
            }
            Spacer()
            if let status = model.status, status.isAvailable {
                VStack(alignment: .trailing, spacing: 3) {
                    if let date = status.indexedAt {
                        Text("Indexed \(date.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        if status.headDiffers {
                            Label("Index Commit Differs", systemImage: "clock.arrow.circlepath")
                                .foregroundStyle(.orange)
                        }
                        if status.hasLocalChanges == true {
                            Text("Local Changes")
                                .foregroundStyle(.secondary)
                                .help("The worktree has local edits. Refresh to index the current files.")
                        }
                    }
                }
                .font(.caption)
            }
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Indexing")
                .opacity(model.isBuilding ? 1 : 0)
                .accessibilityHidden(!model.isBuilding)
                .frame(width: 16, height: 16)
            if let status = model.status {
                Button {
                    if status.isAvailable {
                        Task { await model.buildIndex() }
                    } else {
                        confirmsBuild = true
                    }
                } label: {
                    Label(status.isAvailable ? "Refresh Index" : "Build Index…", systemImage: "arrow.clockwise")
                }
                .disabled(model.isBuilding || model.isLoadingIndex)
                .help("Run GitNexus indexing locally. The index, local registry, and Git ignore rules may be updated.")
                if let root = model.root {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([root])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show Worktree in Finder")
                    .accessibilityLabel("Show Worktree in Finder")
                }
            }
        }
        .padding(12)
    }

    private var searchPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search features or code", text: $model.searchTerm)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search by feature, symbol, or path")
                .help("Enter a feature description, symbol name, or file path.")
                .onSubmit {
                    if let first = model.results?.symbols.first {
                        model.focus(first)
                    }
                }
                .padding(10)
            Divider()
            if model.isSearching {
                ProgressView("Searching…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.searchError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("Try Again") { model.searchRevision += 1 }
                }
                .padding(12)
            } else if let results = model.results {
                if results.symbols.isEmpty {
                    Text(model.searchRequest.isBrowsing ? "No symbols in this index." : "No matching symbols.")
                        .foregroundStyle(.secondary)
                        .padding(12)
                    Spacer()
                } else {
                    List(results.symbols) { symbol in
                        Button {
                            model.focus(symbol)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: symbol.displayName).lineLimit(1)
                                Text(symbol.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(symbol.displayName), \(symbol.kind), \(symbol.path)")
                        .accessibilityAddTraits(model.graph?.focus.id == symbol.id ? .isSelected : [])
                        .help(symbol.path)
                    }
                    .listStyle(.sidebar)
                    if results.isTruncated {
                        Text(model.searchRequest.isBrowsing ? "Showing the first 50 symbols." : "Showing the first 50 matches.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(10)
                    }
                }
            } else {
                Spacer()
            }
        }
    }

    private var graphPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.navigateHistory(by: -1) } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!model.canGoBack)
                .help("Back")
                .accessibilityLabel("Back")
                Button { model.navigateHistory(by: 1) } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!model.canGoForward)
                .help("Forward")
                .accessibilityLabel("Forward")
                if let graph = model.graph {
                    Text(verbatim: graph.focus.displayName)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer()
                if model.isLoadingGraph {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading Call Graph")
                }
                if let graph = model.graph {
                    Menu {
                        ForEach(exportFormats) { format in
                            Button(format.title) { export(graph, as: format) }
                        }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .fixedSize()
                    .disabled(model.isLoadingGraph)
                }
            }
            .padding(8)
            Divider()
            if let error = model.graphError {
                HStack {
                    Text(error).lineLimit(2).help(error)
                    Spacer()
                }
                .font(.callout)
                .padding(8)
                Divider()
            }
            if let graph = model.graph {
                CodeGraphCanvas(graph: graph, selection: $model.selected, focus: model.focus)
                    .id(graph.focus.id)
                if graph.callers.isTruncated || graph.callees.isTruncated {
                    Text(truncationNotice(for: graph))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(8)
                } else if graph.callers.symbols.isEmpty && graph.callees.symbols.isEmpty && graph.tableReferences.isEmpty {
                    Text("No direct calls detected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
            } else if model.isSearching || model.isLoadingGraph {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    model.searchRequest.isBrowsing && model.results?.symbols.isEmpty == true
                        ? "No Callable Symbols" : "Select a Symbol",
                    systemImage: "point.3.connected.trianglepath.dotted"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func export(_ graph: CodeCallGraph, as format: DiagramExportFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "Code Graph.\(format.rawValue)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try CodeGraphCanvas.exportData(for: graph, as: format, colorScheme: colorScheme)
            try data.write(to: url, options: .atomic)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private var inspector: some View {
        ScrollView {
            symbolDetails
        }
    }

    private var symbolDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Symbol Details").font(.headline)
            if let symbol = model.selected, let root = model.root {
                Text(verbatim: symbol.displayName)
                    .font(.title3.weight(.medium))
                    .textSelection(.enabled)
                Text(symbol.kind)
                    .foregroundStyle(.secondary)
                Text(location(for: symbol))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Divider()
                if let source = CodeGraphIndex.sourceURL(for: symbol.path, in: root) {
                    Button("Open File") {
                        if let url = CodeGraphIndex.sourceURL(for: symbol.path, in: root) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .help(source.path)
                } else {
                    Text("Source file unavailable")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Copy Location") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(location(for: symbol), forType: .string)
                }
                if model.graph?.focus.id != symbol.id {
                    Button("Focus Symbol") { model.focus(symbol) }
                }
                if let graph = model.graph {
                    let tables = graph.tableReferences.filter { $0.symbolID == symbol.id }.map(\.table)
                    if !tables.isEmpty {
                        Divider()
                        Text("Detected Database Tables").font(.headline)
                        ForEach(tables) { table in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(table.name, systemImage: "tablecells")
                                    .textSelection(.enabled)
                                if let connection = table.connection {
                                    Text("Connection · \(connection)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(12)
    }

    private func location(for symbol: CodeGraphSymbol) -> String {
        symbol.line.map { "\(symbol.path):\($0)" } ?? symbol.path
    }

    private func truncationNotice(for graph: CodeCallGraph) -> String {
        if graph.callers.isTruncated && graph.callees.isTruncated { return "Showing the first 20 results in each direction." }
        return graph.callers.isTruncated ? "Showing the first 20 callers." : "Showing the first 20 callees."
    }
}

@MainActor
private final class CodeGraphWindowModel: ObservableObject {
    struct SearchRequest: Equatable {
        let term: String
        let revision: Int
        let available: Bool

        var isBrowsing: Bool { term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    @Published private(set) var root: URL?
    @Published private(set) var status: CodeGraphIndexStatus?
    @Published private(set) var isLoadingIndex = false
    @Published private(set) var isBuilding = false
    @Published private(set) var indexError: String?
    @Published private(set) var refreshError: String?
    @Published private(set) var graph: CodeCallGraph?
    @Published private(set) var graphError: String?
    @Published private(set) var isLoadingGraph = false
    @Published private(set) var results: CodeGraphResults?
    @Published private(set) var searchError: String?
    @Published private(set) var isSearching = false
    @Published var searchTerm = ""
    @Published var searchRevision = 0
    @Published var selected: CodeGraphSymbol?

    private let index: CodeGraphIndex
    private let sitePath: String
    private var graphTask: Task<Void, Never>?
    private var history: [CodeGraphSymbol] = []
    private var historyPosition = -1

    var searchRequest: SearchRequest {
        SearchRequest(term: searchTerm, revision: searchRevision, available: status?.isAvailable == true)
    }

    var canGoBack: Bool { historyPosition > 0 && !isLoadingGraph }
    var canGoForward: Bool { historyPosition + 1 < history.count && !isLoadingGraph }

    init(index: CodeGraphIndex, sitePath: String) {
        self.index = index
        self.sitePath = sitePath
    }

    func loadIndex() async {
        guard !isLoadingIndex, !isBuilding else { return }
        isLoadingIndex = true
        defer { isLoadingIndex = false }
        do {
            if root == nil { root = try await index.worktree(for: sitePath) }
            try await index.checkAvailability()
            if let root {
                let newStatus = try await index.status(in: root)
                if let status, status.indexedAt != newStatus.indexedAt {
                    reloadQueries()
                }
                status = newStatus
                indexError = nil
            }
        } catch is CancellationError {
            return
        } catch {
            indexError = error.localizedDescription
        }
    }

    func buildIndex() async {
        guard let root, !isBuilding, !isLoadingIndex else { return }
        isBuilding = true
        refreshError = nil
        defer { isBuilding = false }
        do {
            try await index.refresh(in: root)
            status = try await index.status(in: root)
            indexError = nil
            reloadQueries()
        } catch {
            refreshError = error.localizedDescription
        }
    }

    func search(_ request: SearchRequest) async {
        guard request == searchRequest, !Task.isCancelled else { return }
        results = nil
        searchError = nil
        isSearching = false
        guard let root, request.available else { return }
        isSearching = true
        defer {
            if request == searchRequest && !Task.isCancelled { isSearching = false }
        }
        do {
            let result: CodeGraphResults
            if request.isBrowsing {
                result = try await index.browseSymbols(in: root)
            } else {
                try await Task.sleep(for: .milliseconds(220))
                result = try await index.search(request.term, in: root)
            }
            guard request == searchRequest, !Task.isCancelled else { return }
            results = result
            if request.isBrowsing, graph == nil, !isLoadingGraph, let first = result.symbols.first {
                focus(first)
            }
        } catch is CancellationError {
            return
        } catch {
            if request == searchRequest && !Task.isCancelled { searchError = error.localizedDescription }
        }
    }

    func focus(_ symbol: CodeGraphSymbol) {
        if graph?.focus.id == symbol.id, !isLoadingGraph {
            selected = symbol
        } else {
            loadGraph(symbol, historyTarget: nil)
        }
    }

    func navigateHistory(by delta: Int) {
        let target = historyPosition + delta
        guard history.indices.contains(target) else { return }
        loadGraph(history[target], historyTarget: target)
    }

    private func reloadQueries() {
        searchRevision += 1
        if history.contains(where: \.hasIndexLocalID) || graph?.focus.hasIndexLocalID == true {
            // Internal node IDs can change when GitNexus rebuilds the index.
            graphTask?.cancel()
            history = []
            historyPosition = -1
            isLoadingGraph = false
            if let focus = graph?.focus, !focus.hasIndexLocalID {
                loadGraph(focus, historyTarget: nil)
            } else {
                graph = nil
                selected = nil
                graphError = nil
            }
            return
        }
        if let graph {
            loadGraph(graph.focus, historyTarget: historyPosition, preserveSelection: true)
        }
    }

    private func loadGraph(_ symbol: CodeGraphSymbol, historyTarget: Int?, preserveSelection: Bool = false) {
        guard let root else { return }
        graphTask?.cancel()
        graphError = nil
        isLoadingGraph = true
        graphTask = Task {
            defer {
                if !Task.isCancelled { isLoadingGraph = false }
            }
            do {
                let next = try await index.calls(for: symbol.id, in: root)
                try Task.checkCancellation()
                if let historyTarget {
                    historyPosition = historyTarget
                    history[historyTarget] = next.focus
                } else if historyPosition < 0 || history[historyPosition].id != next.focus.id {
                    history = Array(history.prefix(historyPosition + 1))
                    history.append(next.focus)
                    historyPosition = history.count - 1
                }
                graph = next
                let selectionID = preserveSelection ? selected?.id : nil
                selected = (next.callers.symbols + next.callees.symbols).first { $0.id == selectionID } ?? next.focus
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { graphError = error.localizedDescription }
            }
        }
    }
}
