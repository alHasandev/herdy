extension CodeCallGraph {
    public func mermaidMarkdown() -> String {
        var lines = ["```mermaid", "flowchart LR"]
        var ids: [String: String] = [:]
        for symbol in callers.symbols + [focus] + callees.symbols where ids[symbol.id] == nil {
            let id = "symbol_\(ids.count + 1)"
            ids[symbol.id] = id
            let location = symbol.line.map { "\(symbol.path):\($0)" } ?? symbol.path
            let label = MermaidLabel.quoted(symbol.name + " · " + location)
            let style = symbol.id == focus.id ? ":::focus" : ""
            lines.append("    \(id)[\(label)]\(style)")
        }
        guard let focusID = ids[focus.id] else { return "" }
        lines.append("    classDef focus stroke-width:3px")

        var tableIDs: [CodeGraphTable: String] = [:]
        for table in diagramTables.prefix(Self.diagramTableLimit) {
            let id = "table_\(tableIDs.count + 1)"
            tableIDs[table] = id
            let label = MermaidLabel.quoted(table.connection.map { "\(table.name) · Connection: \($0)" } ?? table.name)
            lines.append("    \(id)[(\(label))]")
        }

        let calls = callers.symbols.compactMap { ids[$0.id].map { "\($0) --> \(focusID)" } }
            + callees.symbols.compactMap { ids[$0.id].map { "\(focusID) --> \($0)" } }
        let references = tableReferences.compactMap { reference -> String? in
            guard let source = ids[reference.symbolID], let target = tableIDs[reference.table] else { return nil }
            return "\(source) -.-> \(target)"
        }
        var seen: Set<String> = []
        lines += (calls + references).filter { seen.insert($0).inserted }.map { "    " + $0 }
        lines.append("```")
        return lines.joined(separator: "\n") + "\n"
    }
}
