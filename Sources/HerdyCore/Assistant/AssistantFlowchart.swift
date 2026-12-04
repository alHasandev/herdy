import Foundation

public struct AssistantFlowchart: Codable, Equatable, Sendable {
    public struct Node: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let detail: String?
        public let kind: FlowchartNodeKind?
    }

    public struct Edge: Codable, Equatable, Sendable {
        public let from: String
        public let to: String
        public let label: String?
    }

    public let title: String
    public let nodes: [Node]
    public let edges: [Edge]

    public var resolvedNodeKinds: [String: FlowchartNodeKind] {
        let destinations = Dictionary(grouping: edges, by: \.from).mapValues { Set($0.map(\.to)) }
        let incoming = Set(edges.map(\.to))
        return Dictionary(uniqueKeysWithValues: nodes.map { node in
            if let kind = node.kind { return (node.id, kind) }
            let outgoing = destinations[node.id]?.count ?? 0
            return (node.id, .inferred(labels: [node.label], hasIncoming: incoming.contains(node.id),
                                      hasOutgoing: outgoing > 0, isDecision: outgoing > 1))
        })
    }

    static func decodeResponse(_ text: String) throws -> AssistantFlowchartResult {
        struct Response: Decodable {
            let diagram: AssistantFlowchart?
            let clarification: String?
        }

        var json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```json\n"), json.hasSuffix("\n```") {
            json = String(json.dropFirst(8).dropLast(4))
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(json.utf8)) else {
            throw AssistantError.invalidFlowchart
        }
        switch (response.diagram, response.clarification) {
        case (let diagram?, nil):
            try diagram.validate()
            return .diagram(diagram)
        case (nil, let clarification?) where Self.validText(clarification, limit: 500):
            return .clarification(clarification)
        default:
            throw AssistantError.invalidFlowchart
        }
    }

    private func validate() throws {
        let ids = Set(nodes.map(\.id))
        guard Self.validText(title, limit: 120), (1...16).contains(nodes.count),
              ids.count == nodes.count, edges.count <= 24,
              nodes.allSatisfy({ node in
                  !node.id.isEmpty && node.id.utf8.count <= 48 &&
                      node.id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                          (97...122).contains($0) || $0 == 45 || $0 == 95 } &&
                      Self.validText(node.label, limit: 100) && (node.detail?.utf8.count ?? 0) <= 360
              }),
              edges.allSatisfy({ ids.contains($0.from) && ids.contains($0.to) && ($0.label?.utf8.count ?? 0) <= 80 }) else {
            throw AssistantError.invalidFlowchart
        }
    }

    private static func validText(_ value: String, limit: Int) -> Bool {
        value.utf8.count <= limit && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public enum AssistantFlowchartResult: Sendable {
    case diagram(AssistantFlowchart)
    case clarification(String)
}
