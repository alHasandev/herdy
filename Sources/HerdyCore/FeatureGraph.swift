import CryptoKit
import Foundation

public enum FeatureGraphError: LocalizedError {
    case invalidDiagram, noEvidence, indexUnavailable, profileChanged

    public var errorDescription: String? {
        switch self {
        case .invalidDiagram: return "The model did not return a valid feature diagram."
        case .noEvidence: return "No readable source snippets were found. Add a symbol or refresh the code index."
        case .indexUnavailable: return "Build the site’s index in the Code Graph tab, then try again."
        case .profileChanged: return "The active AI profile changed. Review the evidence and destination again."
        }
    }
}

public struct FeatureGraphReference: Codable, Equatable, Sendable {
    public let symbol: CodeGraphSymbol
    public let lastLine: Int
    public let fingerprint: String

    public func sourceURL(in site: URL, worktree: URL) -> URL? {
        Self.sourceURL(for: symbol.path, in: site, worktree: worktree)
    }

    public func isCurrent(in site: URL, worktree: URL) -> Bool {
        guard let url = sourceURL(in: site, worktree: worktree), let data = Self.readSource(url) else { return false }
        return Self.hash(data) == fingerprint
    }

    public func sourceLines(in site: URL, worktree: URL) -> [String]? {
        guard let first = symbol.line, first > 0, lastLine >= first,
              let url = sourceURL(in: site, worktree: worktree), let data = Self.readSource(url),
              !data.contains(0), let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard first <= lines.count else { return nil }
        return lines[(first - 1)..<min(lastLine, lines.count, first + 25)].map(String.init)
    }

    static func sourceURL(for path: String, in site: URL, worktree: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let excluded: Set<String> = ["node_modules", "vendor", "dist", "build", "target", "coverage", "secrets", "credentials"]
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !excluded.contains($0.lowercased()) }),
              let source = CodeGraphIndex.sourceURL(for: path, in: worktree),
              source == worktree.appendingPathComponent(path).standardizedFileURL else { return nil }
        let resolvedSite = site.resolvingSymlinksInPath().standardizedFileURL
        guard source.pathComponents.starts(with: resolvedSite.pathComponents) else { return nil }
        return source
    }

    static func readSource(_ url: URL) -> Data? {
        let limit = 512 * 1024
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public struct FeatureGraphEvidence: Identifiable, Equatable, Sendable {
    public static let maximumCount = 12

    public var id: String { reference.symbol.id }
    public let reference: FeatureGraphReference
    public let excerpt: String

    public init?(symbol: CodeGraphSymbol, site: URL, worktree: URL) {
        guard let startLine = symbol.line, startLine > 0,
              let source = FeatureGraphReference.sourceURL(for: symbol.path, in: site, worktree: worktree),
              let data = FeatureGraphReference.readSource(source), !data.contains(0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard startLine <= lines.count else { return nil }
        var excerptLines: [String] = []
        var budget = 1_600
        for line in lines.dropFirst(startLine - 1).prefix(26) {
            let line = String(line)
            if line.utf8.count >= budget {
                var end = line.utf8.index(line.utf8.startIndex, offsetBy: budget)
                while end < line.utf8.endIndex, line.utf8[end] & 0xc0 == 0x80 {
                    end = line.utf8.index(before: end)
                }
                excerptLines.append(String(decoding: line.utf8[..<end], as: UTF8.self))
                break
            }
            excerptLines.append(line)
            budget -= line.utf8.count + 1
        }
        excerpt = excerptLines.joined(separator: "\n")
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        reference = FeatureGraphReference(
            symbol: symbol, lastLine: startLine + excerptLines.count - 1, fingerprint: FeatureGraphReference.hash(data)
        )
    }
}

public enum FeatureGraphLanguage: String, CaseIterable, Identifiable, Sendable {
    case english = "en"
    case indonesian = "id"

    public var id: String { rawValue }
    public var title: String { self == .indonesian ? "Indonesia" : "English" }
    public var inference: String { self == .indonesian ? "Dugaan" : "Inference" }

    public static var systemDefault: Self {
        let preferred = Locale.preferredLanguages.first ?? Locale.current.identifier
        return Locale(identifier: preferred).language.languageCode?.identifier == "id" ? .indonesian : .english
    }
}

public struct FeatureGraphText: Codable, Equatable, Sendable {
    private struct Translations: Codable, Equatable, Sendable {
        let en: String
        let id: String
    }

    private let original: String
    private let translations: Translations?

    public var isBilingual: Bool { translations != nil }

    public func text(_ language: FeatureGraphLanguage) -> String {
        guard let translations else { return original }
        return language == .indonesian ? translations.id : translations.en
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let legacy = try? value.decode(String.self) {
            original = legacy
            translations = nil
        } else {
            let localized = try value.decode(Translations.self)
            original = localized.en
            translations = localized
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        if let translations {
            try value.encode(translations)
        } else {
            try value.encode(original)
        }
    }
}

public struct FeatureGraphDiagram: Codable, Equatable, Sendable {
    public struct Node: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let title: FeatureGraphText
        public let summary: FeatureGraphText
        public let inferred: Bool
        public let references: [String]
        public let kind: FlowchartNodeKind?
    }

    public struct Edge: Codable, Equatable, Sendable {
        public let from: String
        public let to: String
        public let label: FeatureGraphText
        public let inferred: Bool
        public let references: [String]

        public func displayLabel(in language: FeatureGraphLanguage) -> String {
            [label.text(language), inferred ? language.inference : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    public let title: FeatureGraphText
    public let limitation: FeatureGraphText
    public let nodes: [Node]
    public let edges: [Edge]
    public var isBilingual: Bool { title.isBilingual }

    static func decodeModelResponse(_ text: String) throws -> Self {
        var json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```json\n"), json.hasSuffix("\n```") {
            json = String(json.dropFirst(8).dropLast(4))
        }
        guard let diagram = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)), diagram.isBilingual else {
            throw FeatureGraphError.invalidDiagram
        }
        return diagram
    }

    func validated(referenceIDs: Set<String>) throws -> Self {
        func fits(_ value: String, limit: Int, allowsEmpty: Bool = false) -> Bool {
            value.utf8.count <= limit && (allowsEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        func validText(_ value: FeatureGraphText, limit: Int, allowsEmpty: Bool = false) -> Bool {
            let english = value.text(.english)
            let indonesian = value.text(.indonesian)
            let englishEmpty = english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let indonesianEmpty = indonesian.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return value.isBilingual == isBilingual && englishEmpty == indonesianEmpty &&
                fits(english, limit: limit, allowsEmpty: allowsEmpty) &&
                fits(indonesian, limit: limit, allowsEmpty: allowsEmpty)
        }
        func validReferences(_ ids: [String], inferred: Bool) -> Bool {
            (inferred || !ids.isEmpty) && ids.count <= referenceIDs.count &&
                ids.allSatisfy(referenceIDs.contains) && Set(ids).count == ids.count
        }

        let ids = Set(nodes.map(\.id))
        guard validText(title, limit: 120), validText(limitation, limit: 500, allowsEmpty: true),
              (1...16).contains(nodes.count), ids.count == nodes.count, edges.count <= 24,
              nodes.allSatisfy({ node in
                  fits(node.id, limit: 48) && validText(node.title, limit: 100) &&
                      validText(node.summary, limit: 360, allowsEmpty: true) &&
                      validReferences(node.references, inferred: node.inferred)
              }),
              edges.allSatisfy({ edge in
                  ids.contains(edge.from) && ids.contains(edge.to) &&
                      validText(edge.label, limit: 80, allowsEmpty: true) &&
                      validReferences(edge.references, inferred: edge.inferred)
              }) else { throw FeatureGraphError.invalidDiagram }
        return self
    }

    public func mermaidMarkdown(language: FeatureGraphLanguage = .english) -> String {
        mermaidMarkdown(language: language, nodeKinds: [:])
    }

    fileprivate func mermaidMarkdown(language: FeatureGraphLanguage, nodeKinds: [String: FlowchartNodeKind]) -> String {
        var nodeIDs: [String: String] = [:]
        var lines = ["```mermaid", "flowchart LR"]
        for (offset, node) in nodes.enumerated() where nodeIDs[node.id] == nil {
            let id = "step_\(offset + 1)"
            nodeIDs[node.id] = id
            let title = node.title.text(language) + (node.inferred ? " [\(language.inference)]" : "")
            let label = MermaidLabel.quoted(title)
            let nodeDeclaration: String
            switch nodeKinds[node.id] {
            case .terminator: nodeDeclaration = "([\(label)])"
            case .decision: nodeDeclaration = "{\(label)}"
            case .inputOutput: nodeDeclaration = "[/\(label)/]"
            case .subprocess: nodeDeclaration = "[[\(label)]]"
            case .document: nodeDeclaration = "@{ shape: doc, label: \(label) }"
            case .database: nodeDeclaration = "[(\(label))]"
            case .connector: nodeDeclaration = "((\(label)))"
            case .process, nil: nodeDeclaration = "[\(label)]"
            }
            lines.append("    \(id)\(nodeDeclaration)")
        }
        for edge in edges {
            guard let from = nodeIDs[edge.from], let to = nodeIDs[edge.to] else { continue }
            let displayLabel = edge.displayLabel(in: language)
            let label = displayLabel.isEmpty ? "" : "|\(MermaidLabel.quoted(displayLabel))|"
            let arrow = edge.inferred ? "-.->" : "-->"
            lines.append("    \(from) \(arrow)\(label) \(to)")
        }
        return (lines + ["```", ""]).joined(separator: "\n")
    }
}

public struct FeatureGraphBranch: Codable, Equatable, Sendable {
    public let path: [String]
    public let diagram: FeatureGraphDiagram
    public let references: [String: FeatureGraphReference]

    public var flowchartNodeKinds: [String: FlowchartNodeKind] {
        guard !path.isEmpty else { return [:] }
        let outgoing = Dictionary(grouping: diagram.edges, by: \.from)
        let incoming = Set(diagram.edges.map(\.to))
        return Dictionary(uniqueKeysWithValues: diagram.nodes.map { node in
            if let kind = node.kind { return (node.id, kind) }
            let edges = outgoing[node.id] ?? []
            let titles = FeatureGraphLanguage.allCases.map { node.title.text($0) }
            let hasBranches = Set(edges.map(\.to)).count > 1
            let isQuestion = titles.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }
            let isDecision = hasBranches && (isQuestion || Self.hasDecisionOutcomes(edges))
            return (node.id, .inferred(labels: titles, hasIncoming: incoming.contains(node.id),
                                      hasOutgoing: !edges.isEmpty, isDecision: isDecision))
        })
    }

    public func mermaidMarkdown(language: FeatureGraphLanguage = .english) -> String {
        diagram.mermaidMarkdown(language: language, nodeKinds: flowchartNodeKinds)
    }

    private static func hasDecisionOutcomes(_ edges: [FeatureGraphDiagram.Edge]) -> Bool {
        let pairs: [Set<String>] = [
            ["yes", "no"], ["ya", "tidak"], ["true", "false"],
            ["success", "failure"], ["berhasil", "gagal"],
            ["approved", "rejected"], ["diterima", "ditolak"], ["valid", "invalid"]
        ]
        return FeatureGraphLanguage.allCases.contains { language in
            let labels = Set(edges.map { edge in
                edge.label.text(language).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            })
            return pairs.contains { $0.isSubset(of: labels) }
        }
    }

    public func validated() throws -> Self {
        guard path.count <= 3, path.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 48 }),
              !references.isEmpty, references.count <= FeatureGraphEvidence.maximumCount else {
            throw FeatureGraphError.invalidDiagram
        }
        _ = try diagram.validated(referenceIDs: Set(references.keys))
        return self
    }
}

public struct FeatureGraphTree: Codable, Equatable, Sendable {
    public let worktreePath: String
    public private(set) var branches: [FeatureGraphBranch] = []

    public init(worktreePath: String) { self.worktreePath = worktreePath }

    public func branch(at path: [String]) -> FeatureGraphBranch? {
        branches.first { $0.path == path }
    }

    public func hasDescendants(of path: [String]) -> Bool {
        branches.contains { $0.path.count > path.count && $0.path.starts(with: path) }
    }

    public mutating func replace(_ branch: FeatureGraphBranch) {
        branches.removeAll { $0.path.starts(with: branch.path) }
        branches.append(branch)
    }

    public func validated() throws -> Self {
        let paths = Set(branches.map(\.path))
        guard paths.count == branches.count, worktreePath.hasPrefix("/"),
              branches.allSatisfy({ branch in
                  guard let node = branch.path.last else { return true }
                  return self.branch(at: Array(branch.path.dropLast()))?.diagram.nodes.contains { $0.id == node } == true
              }) else { throw FeatureGraphError.invalidDiagram }
        for branch in branches { _ = try branch.validated() }
        return self
    }
}

public struct FeatureGraphContext: Equatable, Sendable {
    public let title: FeatureGraphText
    public let summary: FeatureGraphText
    public let inferred: Bool

    public init(node: FeatureGraphDiagram.Node) {
        title = node.title
        summary = node.summary
        inferred = node.inferred
    }
}

public struct FeatureGraphTechnology: Encodable, Equatable, Identifiable, Sendable {
    public let name: String
    public let category: String
    public var id: String { "\(category):\(name)" }

    public static func select(
        from scan: SiteStackScan, context: [FeatureGraphContext], evidence: [FeatureGraphEvidence]
    ) -> [Self] {
        let categories: [SiteTechnology.Category] = [.framework, .data, .language, .tooling, .styling]
        let runtimes: Set<String> = ["Node.js", "Bun", "Tokio"]
        let branch = context.suffix(1).flatMap {
            [$0.title.text(.english), $0.summary.text(.english), $0.title.text(.indonesian), $0.summary.text(.indonesian)]
        }
        let inspected = (branch + evidence.flatMap { [$0.reference.symbol.path, $0.excerpt] }).joined(separator: "\n")
        let aliases = ["Laravel": ["Illuminate"], "Inertia.js": ["Inertia"]]

        let candidates = categories.flatMap { category in
            scan.technologies.filter { $0.category == category }
        }
        let relevant = candidates.filter { technology in
            if context.isEmpty {
                switch technology.category {
                case .framework, .data, .language: return true
                case .tooling: return runtimes.contains(technology.name)
                case .styling: return false
                }
            }
            var terms = [technology.name] + (aliases[technology.name] ?? [])
            if technology.name.hasSuffix(" client") {
                terms.append(String(technology.name.dropLast(" client".count)))
            }
            return terms.contains { term in
                let escaped = NSRegularExpression.escapedPattern(for: term)
                return inspected.range(
                    of: "(?i)(?<![a-z0-9])\(escaped)(?![a-z0-9])", options: .regularExpression
                ) != nil
            }
        }
        return relevant.prefix(context.isEmpty ? 16 : 8).map {
            Self(name: $0.name, category: $0.category.rawValue)
        }
    }
}
