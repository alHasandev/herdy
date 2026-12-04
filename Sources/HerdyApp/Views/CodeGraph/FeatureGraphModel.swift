import CryptoKit
import Foundation
import HerdyCore
import SwiftUI

@MainActor
final class FeatureGraphModel: ObservableObject {
    struct Review: Identifiable {
        let id = UUID()
        let path: [String]
        let context: [FeatureGraphContext]
        let provider: AssistantProvider
        let profile: AssistantProfile
        let endpoint: URL
        let worktree: URL
        let indexWarning: Bool
        let stackScan: SiteStackScan
        var includesTechnologyStack = true
        var evidence: [FeatureGraphEvidence]

        var technologyStack: [FeatureGraphTechnology] {
            FeatureGraphTechnology.select(from: stackScan, context: context, evidence: evidence)
        }
    }

    @Published private(set) var tree: FeatureGraphTree?
    @Published private(set) var path: [String] = []
    @Published private(set) var activity: String?
    @Published private(set) var needsIndex = false
    @Published private(set) var stale = false
    @Published private(set) var loadFailed = false
    @Published var review: Review?
    @Published var error: String?
    @Published var selectedNode: String?

    private let index: CodeGraphIndex
    private let assistant: AssistantViewModel
    private let site: URL
    private let file: URL
    private var loaded = false
    private var operation: Task<Void, Never>?

    var branch: FeatureGraphBranch? { tree?.branch(at: path) }
    var worktree: URL? { tree.map { URL(fileURLWithPath: $0.worktreePath, isDirectory: true) } }
    var context: [FeatureGraphContext] { context(for: path) }
    var replacesDescendants: Bool { tree?.hasDescendants(of: path) == true }
    var selected: FeatureGraphDiagram.Node? { branch?.diagram.nodes.first { $0.id == selectedNode } }

    init(site: DetectedSite, index: CodeGraphIndex, assistant: AssistantViewModel, paths: HerdyPaths) {
        self.site = URL(fileURLWithPath: site.path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        self.index = index
        self.assistant = assistant
        let key = SHA256.hash(data: Data("\(site.id)\u{0}\(self.site.path)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        file = paths.rootDir.appendingPathComponent("feature-graphs", isDirectory: true).appendingPathComponent("\(key).json")
    }

    func load() {
        guard !loaded else { return }
        do {
            do {
                let data = try Data(contentsOf: file)
                tree = try JSONDecoder().decode(FeatureGraphTree.self, from: data).validated()
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                tree = nil
            }
            loaded = true
            loadFailed = false
            error = nil
            checkReferences()
        } catch {
            loadFailed = true
            self.error = "Could not open the saved Feature Graph. \(error.localizedDescription)"
        }
    }

    func navigate(to path: [String]) {
        guard activity == nil, review == nil, path.count <= 3 else { return }
        if tree?.branch(at: path) != nil || path.isEmpty {
            show(path)
        } else {
            prepare(path: path)
        }
    }

    func prepareCurrent() { prepare(path: path) }

    private func prepare(path target: [String]) {
        guard loaded, !loadFailed, review == nil else { return }
        run("Collecting evidence…") {
            let root: URL
            let status: CodeGraphIndexStatus
            do {
                root = try await self.index.worktree(for: self.site.path)
                try await self.index.checkAvailability()
                status = try await self.index.status(in: root)
                guard status.isAvailable else { throw FeatureGraphError.indexUnavailable }
                self.needsIndex = false
            } catch {
                if !Task.isCancelled { self.needsIndex = true }
                throw error
            }
            let ancestors = self.context(for: target)
            guard ancestors.count == target.count else { throw FeatureGraphError.invalidDiagram }
            if !target.isEmpty, self.worktree?.path != root.path {
                throw FeatureGraphError.indexUnavailable
            }
            _ = try self.assistant.configuredClient()
            let provider = self.assistant.settings.activeProvider
            let profile = self.assistant.profile
            let endpoint = try AssistantEndpoint(profile.baseURL).requestURL(for: provider)
            let previous = self.parentReferences(for: target)
            var candidates = previous
            if !previous.isEmpty {
                let related = try await self.index.featureSymbols(in: root, site: self.site, relatedTo: previous.map(\.id))
                candidates += related.symbols
            } else if let focus = ancestors.last {
                let matches = try await self.index.featureSymbols(in: root, site: self.site, search: focus.title.text(.english))
                candidates += matches.symbols
                let summary = focus.summary.text(.english)
                if candidates.isEmpty, !summary.isEmpty {
                    let matches = try await self.index.featureSymbols(in: root, site: self.site, search: summary)
                    candidates += matches.symbols
                }
            } else {
                candidates = try await self.index.featureSymbols(in: root, site: self.site).symbols
            }
            let evidence = await Self.collect(candidates: candidates, preferred: previous, site: self.site, worktree: root)
            let sitePath = self.site.path
            let scanner = Task.detached(priority: .utility) { SiteStackDetector.scan(path: sitePath) }
            let stackScan = await withTaskCancellationHandler {
                await scanner.value
            } onCancel: {
                scanner.cancel()
            }
            try Task.checkCancellation()
            self.review = Review(path: target, context: ancestors, provider: provider, profile: profile,
                                 endpoint: endpoint, worktree: root,
                                 indexWarning: status.headDiffers || status.hasLocalChanges == true,
                                 stackScan: stackScan, evidence: evidence)
        }
    }

    func search(_ text: String, reviewID: UUID) async throws -> CodeGraphResults? {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let review, review.id == reviewID, !term.isEmpty else { return nil }
        return try await index.featureSymbols(in: review.worktree, site: site, search: term)
    }

    func add(_ symbol: CodeGraphSymbol, reviewID: UUID) -> String? {
        guard let review, review.id == reviewID, review.evidence.count < FeatureGraphEvidence.maximumCount,
              !review.evidence.contains(where: { $0.id == symbol.id }) else { return nil }
        guard let item = FeatureGraphEvidence(symbol: symbol, site: site, worktree: review.worktree) else {
            return "No readable source snippet is available for this symbol."
        }
        self.review?.evidence.append(item)
        return nil
    }

    func remove(_ id: String) {
        review?.evidence.removeAll { $0.id == id }
    }

    func generate(reviewID: UUID) {
        guard let package = review, package.id == reviewID, !package.evidence.isEmpty else { return }
        review = nil
        run("Generating Level \(package.path.count)…") {
            guard self.assistant.settings.activeProvider == package.provider, self.assistant.profile == package.profile else {
                throw FeatureGraphError.profileChanged
            }
            let client = try self.assistant.configuredClient()
            let result = try await client.featureGraph(
                path: package.path, context: package.context, evidence: package.evidence,
                technologyStack: package.includesTechnologyStack ? package.technologyStack : []
            )
            try Task.checkCancellation()
            var updated = self.tree ?? FeatureGraphTree(worktreePath: package.worktree.path)
            if updated.worktreePath != package.worktree.path {
                guard package.path.isEmpty else { throw FeatureGraphError.invalidDiagram }
                updated = FeatureGraphTree(worktreePath: package.worktree.path)
            }
            updated.replace(result)
            try FileManager.default.createDirectory(at: self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: self.file, options: .atomic)
            self.tree = updated
            self.show(package.path)
        }
    }

    func cancel() {
        operation?.cancel()
        operation = nil
        activity = nil
    }

    func openSource(_ reference: FeatureGraphReference) -> URL? {
        guard let worktree else { return nil }
        return reference.sourceURL(in: site, worktree: worktree)
    }

    func sourceLines(_ reference: FeatureGraphReference) -> [String]? {
        guard let worktree else { return nil }
        return reference.sourceLines(in: site, worktree: worktree)
    }

    func checkReferences() {
        guard let branch, let worktree else {
            stale = false
            return
        }
        let inputs = Dictionary(grouping: branch.references.values, by: { $0.symbol.path })
        stale = inputs.values.contains { references in
            guard let first = references.first else { return false }
            return !first.isCurrent(in: site, worktree: worktree) ||
                references.contains { $0.fingerprint != first.fingerprint }
        }
    }

    private func show(_ target: [String]) {
        path = target
        selectedNode = nil
        checkReferences()
    }

    private func context(for path: [String]) -> [FeatureGraphContext] {
        path.indices.compactMap { depth in
            tree?.branch(at: Array(path.prefix(depth)))?.diagram.nodes.first { $0.id == path[depth] }
                .map(FeatureGraphContext.init(node:))
        }
    }

    private func parentReferences(for path: [String]) -> [CodeGraphSymbol] {
        guard let id = path.last,
              let parent = tree?.branch(at: Array(path.dropLast())),
              let node = parent.diagram.nodes.first(where: { $0.id == id }) else { return [] }
        return node.references.compactMap { parent.references[$0]?.symbol }
    }

    private func run(_ label: String, perform: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        activity = label
        error = nil
        operation = Task {
            defer {
                if !Task.isCancelled {
                    self.operation = nil
                    self.activity = nil
                }
            }
            do {
                try await perform()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private nonisolated static func collect(
        candidates: [CodeGraphSymbol], preferred: [CodeGraphSymbol], site: URL, worktree: URL
    ) async -> [FeatureGraphEvidence] {
        let preferredIDs = Set(preferred.map(\.id))
        var seenIDs: Set<String> = []
        var seenFiles: Set<String> = []
        var selected: [FeatureGraphEvidence] = []
        var repeatedFiles: [CodeGraphSymbol] = []
        for symbol in candidates where seenIDs.insert(symbol.id).inserted {
            guard !Task.isCancelled, selected.count < FeatureGraphEvidence.maximumCount else { return selected }
            if seenFiles.contains(symbol.path), !preferredIDs.contains(symbol.id) {
                repeatedFiles.append(symbol)
            } else if let item = FeatureGraphEvidence(symbol: symbol, site: site, worktree: worktree) {
                selected.append(item)
                seenFiles.insert(symbol.path)
            }
        }
        for symbol in repeatedFiles {
            guard !Task.isCancelled, selected.count < FeatureGraphEvidence.maximumCount else { break }
            if let item = FeatureGraphEvidence(symbol: symbol, site: site, worktree: worktree) {
                selected.append(item)
            }
        }
        return selected
    }
}
