import Foundation

extension DatabaseRelationshipDiagram {
    public func mermaidMarkdown(showsInferred: Bool = true) -> String {
        var lines = ["```mermaid", "erDiagram"]
        let entities = Dictionary(uniqueKeysWithValues: tables.enumerated().map {
            ($0.element.tableName, "table_\($0.offset + 1)")
        })
        let tablesByName = Dictionary(uniqueKeysWithValues: tables.map { ($0.tableName, $0) })

        for table in tables {
            guard let entity = entities[table.tableName] else { continue }
            let declaration = "    \(entity)[\(Self.mermaidLabel(table.tableName))]"
            guard !table.columns.isEmpty else {
                lines.append(declaration)
                continue
            }

            lines.append(declaration + " {")
            let foreignKeys = Set(table.foreignKeys.flatMap(\.columns))
            var usedNames = Set(table.columns.map(\.name))
            for (index, column) in table.columns.enumerated() {
                let type = Self.mermaidAttribute(column.dataType) ? column.dataType : "sql_type"
                var name = column.name
                if !Self.mermaidAttribute(name) {
                    name = "column_\(index + 1)"
                    while !usedNames.insert(name).inserted { name += "_" }
                }

                let keys = [
                    column.isPrimaryKey ? "PK" : nil,
                    foreignKeys.contains(column.name) ? "FK" : nil
                ].compactMap { $0 }
                let details = [
                    name != column.name ? "Column: \(column.name)" : nil,
                    type != column.dataType ? "SQL type: \(column.dataType)" : nil
                ].compactMap { $0 }

                var attribute = "        \(type) \(name)"
                if !keys.isEmpty { attribute += " " + keys.joined(separator: ", ") }
                if !details.isEmpty { attribute += " " + Self.mermaidLabel(details.joined(separator: " · ")) }
                lines.append(attribute)
            }
            lines.append("    }")
        }

        var externalEntities: [[String]: String] = [:]
        for relationship in relationships where showsInferred || relationship.kind == .foreignKey {
            guard let source = entities[relationship.sourceTable], let sourceTable = tablesByName[relationship.sourceTable] else {
                continue
            }
            let target: String
            if relationship.isWithinScope, let local = entities[relationship.targetTable] {
                target = local
            } else {
                let key = [relationship.targetScope, relationship.targetTable]
                if let external = externalEntities[key] {
                    target = external
                } else {
                    target = "external_\(externalEntities.count + 1)"
                    externalEntities[key] = target
                    let label = Self.mermaidLabel(key.joined(separator: "."))
                    lines.append("    \(target)[\(label)]")
                }
            }

            let sourceColumns = Set(relationship.columns.map(\.source))
            let primaryKey = Set(sourceTable.primaryKeyColumns)
            let matches = sourceTable.columns.filter { sourceColumns.contains($0.name) }
            let requiresTarget = !sourceColumns.isEmpty && matches.count == sourceColumns.count
                && matches.allSatisfy { !$0.nullable || $0.isPrimaryKey }
            let targetCardinality = requiresTarget ? "||" : "|o"
            let sourceCardinality = !primaryKey.isEmpty && primaryKey.isSubset(of: sourceColumns) ? "o|" : "o{"
            let identifying = relationship.kind == .foreignKey && !sourceColumns.isEmpty && sourceColumns.isSubset(of: primaryKey)
            let connector = identifying ? "--" : ".."
            let pairs = relationship.columns.map { "\($0.source) → \($0.target)" }.joined(separator: ", ")
            let name = relationship.kind == .inferred ? "Inferred: \(relationship.name)" : relationship.name
            let label = Self.mermaidLabel(pairs.isEmpty ? name : "\(name) (\(pairs))")
            lines.append("    \(target) \(targetCardinality)\(connector)\(sourceCardinality) \(source) : \(label)")
        }

        lines.append("```")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func mermaidAttribute(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z_][A-Za-z0-9_\-\[\]().,]*\z"#, options: .regularExpression) != nil
            && value.range(of: #"\b(PK|FK|UK)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static func mermaidLabel(_ value: String) -> String {
        let escaped = value.unicodeScalars.map { scalar -> String in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                return " "
            }
            if "\"\\%`<>&#".unicodeScalars.contains(scalar) {
                return "#\(scalar.value);"
            }
            return String(scalar)
        }.joined()
        // Mermaid can recognize a direction directive inside a quoted label.
        let label = escaped.replacingOccurrences(
            of: #"(direction)\s+(TB|BT|RL|LR)"#,
            with: "$1#32;$2",
            options: [.regularExpression, .caseInsensitive]
        )
        return "\"\(label.isEmpty ? " " : label)\""
    }
}
