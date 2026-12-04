import Foundation

enum AssistantFlowchartIntent: String {
    case chat, create, revise, clarify, ambiguous

    static func classify(_ text: String, hasDiagram: Bool) -> Self {
        let flowchart = #"\b(flow\s?chart|diagram alir|bagan alir)\b"#
        let diagram = #"\b(flow\s?chart|diagram|bagan|canvas|graf|graph|visualisasi)\b"#
        let create = #"^\s*(?:(?:tolong|please|can you|could you)\s+)?(?:buat(?:kan)?|bikin(?:kan)?|gambar(?:kan)?|tampilkan|create|make|draw|generate|render|show)\b"#
        let revise = #"^\s*(?:(?:tolong|please|can you|could you)\s+)?(?:revisi|ubah|tambahkan|tambah|hapus|ganti|update|revise|change|add|remove|replace)\b"#

        if matches(revise, in: text) {
            let refersToDiagram = matches(diagram, in: text)
            if refersToDiagram || (hasDiagram && matches(#"\b(cabang|branch|node|langkah|step|panah|edge|loop)\b"#, in: text)) {
                return hasDiagram ? .revise : .clarify
            }
            if hasDiagram { return .ambiguous }
        }
        if matches(#"^\s*"# + flowchart + #"\s*:"#, in: text) ||
            (matches(create, in: text) && matches(flowchart, in: text)) {
            return .create
        }
        if matches(diagram, in: text) ||
            matches(#"\b(gambarkan|draw|visualize|visualisasikan)\b"#, in: text) {
            return .ambiguous
        }
        return .chat
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
