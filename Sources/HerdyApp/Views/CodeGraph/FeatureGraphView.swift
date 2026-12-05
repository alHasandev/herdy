import AppKit
import HerdyCore
import SwiftUI

@MainActor
struct ProjectExplorerWindowView: View {
    let site: DetectedSite
    let index: CodeGraphIndex
    @StateObject private var featureGraph: FeatureGraphModel
    @State private var tab = Tab.stack

    private enum Tab { case stack, code, feature }

    init(site: DetectedSite, index: CodeGraphIndex, assistant: AssistantViewModel, paths: HerdyPaths) {
        self.site = site
        self.index = index
        _featureGraph = StateObject(wrappedValue: FeatureGraphModel(site: site, index: index, assistant: assistant, paths: paths))
    }

    var body: some View {
        VStack(spacing: 0) {
            Label {
                Text(verbatim: site.name)
                    .lineLimit(1)
            } icon: {
                Image(systemName: "folder")
            }
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .help(site.name)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)

            Divider()

            TabView(selection: $tab) {
                SiteStackView(path: site.path)
                    .tabItem { Label("Technology Stack", systemImage: "square.stack.3d.up") }
                    .tag(Tab.stack)
                CodeGraphWindowView(site: site, index: index)
                    .tabItem { Label("Code Graph", systemImage: "point.3.connected.trianglepath.dotted") }
                    .tag(Tab.code)
                FeatureGraphView(model: featureGraph) { tab = .code }
                    .tabItem { Label("Feature Graph", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                    .tag(Tab.feature)
            }
        }
        .onDisappear { featureGraph.cancel() }
    }
}

@MainActor
private struct FeatureGraphView: View {
    @ObservedObject var model: FeatureGraphModel
    let openCodeGraph: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var windowState
    @AppStorage("featureGraphLanguage") private var language = FeatureGraphLanguage.systemDefault
    @State private var confirmsRegeneration = false
    @State private var source: SourcePreview?

    private struct SourcePreview: Identifiable {
        let id = UUID()
        let reference: FeatureGraphReference
        let lines: [String]
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let error = model.error {
                notice(error, image: "exclamationmark.triangle")
            }
            if model.stale {
                notice(language == .indonesian
                       ? "Kode sumber berubah atau hilang. Periksa kembali rujukan diagram."
                       : "Source changed or is missing. Verify references before relying on this diagram.",
                       image: "clock.badge.exclamationmark")
            }
            graphContent
        }
        .task { model.load() }
        .onChange(of: windowState) { _, state in
            if state == .key { model.checkReferences() }
        }
        .sheet(item: $model.review) { item in
            FeatureEvidenceReview(model: model, initial: item, language: language)
        }
        .sheet(item: $source, content: sourcePreview)
        .alert("Regenerate This Diagram?", isPresented: $confirmsRegeneration) {
            Button("Cancel", role: .cancel) {}
            Button("Review Evidence") { model.prepareCurrent() }
        } message: {
            Text("A successful generation replaces this diagram and its saved descendants.")
        }
    }

    @ViewBuilder
    private var graphContent: some View {
        if let branch = model.branch {
            let limitation = branch.diagram.limitation.text(language)
            if !limitation.isEmpty {
                notice(limitation, image: "info.circle")
            }
            graphPane(branch)
        } else {
            emptyState
        }
    }

    private func graphPane(_ branch: FeatureGraphBranch) -> some View {
        HStack(spacing: 0) {
            FeatureGraphCanvas(branch: branch, language: language, selection: $model.selectedNode,
                               canDrillDown: branch.path.count < 3 && model.activity == nil) { id in
                drillDown(id)
            }
            .id(branch.path)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            inspector(branch).frame(width: 255)
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(verbatim: model.branch?.diagram.title.text(language) ?? "Feature Graph")
                    .font(.headline).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if model.branch?.diagram.isBilingual == true {
                    Picker(language == .indonesian ? "Bahasa diagram" : "Diagram language", selection: $language) {
                        ForEach(FeatureGraphLanguage.allCases) { option in
                            Text(verbatim: option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                if let activity = model.activity {
                    ProgressView().controlSize(.small)
                    Text(activity).foregroundStyle(.secondary)
                    Button("Cancel") { model.cancel() }
                } else if let branch = model.branch {
                    Button("Regenerate…") {
                        if model.replacesDescendants {
                            confirmsRegeneration = true
                        } else {
                            model.prepareCurrent()
                        }
                    }
                    Menu("Export") {
                        ForEach([DiagramExportFormat.markdown, .png, .pdf]) { format in
                            Button(format.title) { export(branch, as: format) }
                        }
                    }
                    .fixedSize()
                }
            }
            HStack(spacing: 6) {
                Button(language == .indonesian ? "Level 0 · Peta Site" : "Level 0 · Site Map") { model.navigate(to: []) }
                    .disabled(model.path.isEmpty)
                ForEach(Array(model.context.enumerated()), id: \.offset) { depth, crumb in
                    Image(systemName: "chevron.right")
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Button { model.navigate(to: Array(model.path.prefix(depth + 1))) } label: {
                        Text(verbatim: "Level \(depth + 1) · \(crumb.title.text(language))").lineLimit(1)
                    }
                    .disabled(model.path.count == depth + 1)
                    .help(crumb.title.text(language))
                }
            }
            .buttonStyle(.link)
            .disabled(model.activity != nil)
        }
        .padding(12)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Map This Site’s Features", systemImage: "point.3.connected.trianglepath.dotted")
        } description: {
            Text("Start with the site map, then explore a feature to see its flow and source references.")
        } actions: {
            if model.loadFailed {
                Button("Try Opening Again") { model.load() }
            } else if model.activity == nil {
                Button("Generate…") { model.prepareCurrent() }
                    .buttonStyle(.borderedProminent)
            }
            if model.needsIndex {
                Button("Open Code Graph", action: openCodeGraph)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func notice(_ message: String, image: String) -> some View {
        Label {
            Text(verbatim: message).textSelection(.enabled)
        } icon: {
            Image(systemName: image)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08))
    }

    private func drillDown(_ id: String) { model.navigate(to: model.path + [id]) }

    private func inspector(_ branch: FeatureGraphBranch) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if model.needsIndex {
                    Button("Open Code Graph", action: openCodeGraph)
                }
                if let node = model.selected {
                    Text(verbatim: node.title.text(language)).font(.headline).textSelection(.enabled)
                    if node.inferred { Label(language.inference, systemImage: "sparkle.magnifyingglass") }
                    let summary = node.summary.text(language)
                    if !summary.isEmpty {
                        Text(verbatim: summary).textSelection(.enabled)
                    }
                    if branch.path.count < 3 {
                        let action = language == .indonesian ? "Jelajahi" : "Explore"
                        Button("\(action) Level \(branch.path.count + 1)") { drillDown(node.id) }
                            .disabled(model.activity != nil)
                    }
                    ForEach(node.references, id: \.self) { id in
                        reference(id, in: branch)
                    }
                    connectionDetails(for: node, in: branch)
                } else {
                    Text(language == .indonesian ? "Pilih langkah untuk melihat detail dan rujukan kode."
                         : "Select a step to see its details and source references.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    private func connectionDetails(for node: FeatureGraphDiagram.Node, in branch: FeatureGraphBranch) -> some View {
        let edges = branch.diagram.edges.enumerated().filter { $0.element.from == node.id || $0.element.to == node.id }
        return VStack(alignment: .leading, spacing: 8) {
            if !edges.isEmpty {
                Divider()
                Text(language == .indonesian ? "Hubungan" : "Connections").font(.headline)
            }
            ForEach(edges, id: \.offset) { _, edge in
                let outgoing = edge.from == node.id
                let relatedID = outgoing ? edge.to : edge.from
                let relatedTitle = branch.diagram.nodes.first { $0.id == relatedID }?.title.text(language) ?? ""
                DisclosureGroup {
                    ForEach(edge.references, id: \.self) { id in
                        reference(id, in: branch)
                    }
                    if edge.references.isEmpty {
                        Text(language == .indonesian ? "Tanpa rujukan kode" : "No source reference").foregroundStyle(.secondary)
                    }
                } label: {
                    Text(verbatim: "\(outgoing ? "→" : "←") \(relatedTitle)")
                    let label = edge.displayLabel(in: language)
                    if !label.isEmpty {
                        Text(verbatim: label).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func reference(_ id: String, in branch: FeatureGraphBranch) -> some View {
        if let item = branch.references[id] {
            let location = "\(item.symbol.path):\(item.symbol.line ?? 1)–\(item.lastLine)"
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.symbol.name).font(.callout.weight(.medium))
                Text(verbatim: location).font(.caption.monospaced()).textSelection(.enabled)
                Button("View Lines") {
                    model.checkReferences()
                    if let lines = model.sourceLines(item) {
                        source = SourcePreview(reference: item, lines: lines)
                    } else {
                        model.error = "The referenced source lines are unavailable."
                    }
                }
                .buttonStyle(.link)
            }
        }
    }

    private func sourcePreview(_ preview: SourcePreview) -> some View {
        let symbol = preview.reference.symbol
        let firstLine = symbol.line ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: symbol.path).font(.headline).textSelection(.enabled)
            if model.stale {
                Label("Source changed. Verify this reference.", systemImage: "exclamationmark.triangle")
            }
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(preview.lines.enumerated()), id: \.offset) { offset, line in
                        HStack(alignment: .top) {
                            Text(verbatim: String(firstLine + offset))
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .trailing)
                                .accessibilityLabel("Line \(firstLine + offset)")
                            Text(verbatim: line).textSelection(.enabled)
                        }
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .fixedSize()
                .padding(.vertical, 6)
            }
            .background(Color(nsColor: .textBackgroundColor))
            HStack {
                Spacer()
                Button("Open File") {
                    if let url = model.openSource(preview.reference) { NSWorkspace.shared.open(url) }
                }
                Button("Done") { source = nil }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 700, height: 430)
    }

    private func export(_ branch: FeatureGraphBranch, as format: DiagramExportFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        let suffix = branch.diagram.isBilingual ? " - \(language.rawValue)" : ""
        panel.nameFieldStringValue = "Feature Graph - Level \(branch.path.count)\(suffix).\(format.rawValue)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.checkReferences()
        do {
            let data = try FeatureGraphCanvas.export(branch, language: language, format: format, colorScheme: colorScheme, stale: model.stale)
            try data.write(to: url, options: .atomic)
        } catch {
            model.error = error.localizedDescription
        }
    }
}

@MainActor
private struct FeatureEvidenceReview: View {
    @ObservedObject var model: FeatureGraphModel
    let initial: FeatureGraphModel.Review
    let language: FeatureGraphLanguage
    @State private var search = ""
    @State private var results: CodeGraphResults?
    @State private var searchError: String?
    @State private var additionError: String?

    private var review: FeatureGraphModel.Review { model.review ?? initial }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Evidence for Level \(review.path.count)")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: "\(review.profile.model) · \(review.endpoint.absoluteString)")
                .font(.callout.monospaced())
                .textSelection(.enabled)
            if review.indexWarning {
                Label("The index may be older than the working copy. Refresh it in Code Graph if results are missing.", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            if !review.context.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Branch Context").font(.headline)
                    ForEach(Array(review.context.enumerated()), id: \.offset) { _, context in
                        let title = context.title.text(language)
                        let summary = context.summary.text(language)
                        Text(verbatim: context.inferred ? "\(title) · \(language.inference)" : title).font(.callout.bold())
                        if !summary.isEmpty {
                            Text(verbatim: summary).font(.callout).textSelection(.enabled)
                        }
                    }
                }
            }
            Divider()
            HSplitView {
                snippets.frame(minWidth: 400, maxWidth: .infinity)
                symbolSearch.frame(minWidth: 235, idealWidth: 265)
            }
            Divider()
            HStack {
                Text("\(review.evidence.count) of \(FeatureGraphEvidence.maximumCount) snippets selected")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.review = nil }.keyboardShortcut(.cancelAction)
                Button("Send and Generate") { model.generate(reviewID: initial.id) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(review.evidence.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 840, height: 650)
    }

    private var snippets: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                let technologies = review.technologyStack
                if !technologies.isEmpty {
                    technologyContext(technologies)
                }
                if review.evidence.isEmpty {
                    Text("Search for an indexed symbol to add a source snippet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(review.evidence.enumerated()), id: \.element.id) { offset, item in
                    let symbol = item.reference.symbol
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(verbatim: "e\(offset + 1) · \(symbol.name)").font(.headline)
                            Spacer()
                            Button("Remove") { model.remove(item.id) }
                        }
                        Text(verbatim: "\(symbol.path):\(symbol.line ?? 1)–\(item.reference.lastLine)")
                            .font(.caption.monospaced())
                        ScrollView(.horizontal) {
                            Text(verbatim: item.excerpt)
                                .font(.system(.caption, design: .monospaced))
                                .fixedSize()
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(.trailing, 10)
        }
    }

    private func technologyContext(_ technologies: [FeatureGraphTechnology]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(language == .indonesian ? "Sertakan Technology Stack" : "Include Technology Stack",
                   isOn: Binding(
                       get: { review.includesTechnologyStack },
                       set: { model.review?.includesTechnologyStack = $0 }
                   ))
                .font(.headline)
            Text(language == .indonesian
                 ? "Teknologi yang terdeteksi dari file proyek."
                 : "Technologies detected from project files.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(technologies) { technology in
                Text(verbatim: "\(technology.name) · \(technology.category)")
                    .font(.callout)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private var symbolSearch: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find an indexed symbol", text: $search)
                .textFieldStyle(.roundedBorder)
            if let issue = additionError ?? searchError {
                Text(issue).font(.caption).foregroundStyle(.secondary)
            }
            if let results, results.symbols.isEmpty {
                Text("No matching symbols").foregroundStyle(.secondary)
            }
            if results?.isTruncated == true {
                Text("Refine the search to see more specific matches.").font(.caption)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(results?.symbols ?? []) { symbol in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: symbol.name).font(.callout.weight(.medium))
                                Text(verbatim: symbol.path).font(.caption.monospaced()).lineLimit(2)
                            }
                            Spacer()
                            Button {
                                additionError = model.add(symbol, reviewID: initial.id)
                            } label: {
                                Image(systemName: "plus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Add \(symbol.name)")
                            .disabled(review.evidence.count >= FeatureGraphEvidence.maximumCount ||
                                      review.evidence.contains { $0.id == symbol.id })
                        }
                    }
                }
            }
        }
        .padding(.leading, 10)
        .task(id: search) {
            results = nil
            searchError = nil
            additionError = nil
            let term = search
            do {
                try await Task.sleep(for: .milliseconds(250))
                let found = try await model.search(term, reviewID: initial.id)
                if !Task.isCancelled { results = found }
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
            }
        }
    }
}
