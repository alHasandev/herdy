public enum FlowchartNodeKind: String, Codable, Sendable {
    case terminator, process, decision
    case inputOutput = "input_output"
    case subprocess, document, database, connector

    static let modelGuide = """
    Use "terminator" for start or end. Use "process" for ordinary steps and parallel work.
    Use "decision" for a condition whose outcome determines the next step. Label outgoing decision edges by outcome.
    Use "input_output" for data entering or leaving the flow and "subprocess" for a named process defined elsewhere.
    Use "document" for a document used or produced and "database" for a persistent store.
    Use "connector" for an on-page continuation with a short label.
    """

    static func inferred(labels: [String], hasIncoming: Bool, hasOutgoing: Bool, isDecision: Bool) -> Self {
        if isDecision { return .decision }
        for label in labels {
            let first = label.lowercased().split(whereSeparator: { !$0.isLetter }).first ?? ""
            if !hasIncoming, ["start", "begin", "mulai"].contains(first) { return .terminator }
            if !hasOutgoing, ["end", "finish", "done", "selesai", "akhir"].contains(first) { return .terminator }
        }
        return .process
    }
}
