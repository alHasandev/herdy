import Foundation

public struct DatabaseRelationshipDiagram: Sendable {
    public struct Relationship: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case foreignKey
            case inferred
        }

        public struct ColumnPair: Equatable, Sendable {
            public let source: String
            public let target: String
        }

        public let name: String
        public let kind: Kind
        public let sourceTable: String
        public let targetTable: String
        public let targetScope: String
        public let isWithinScope: Bool
        public let columns: [ColumnPair]
    }

    public let tables: [TableStructure]
    public let relationships: [Relationship]

    public func hidingTables(_ hiddenTables: Set<String>) -> Self {
        guard !hiddenTables.isEmpty else { return self }
        return Self(
            tables: tables.filter { !hiddenTables.contains($0.tableName) },
            relationships: relationships.filter { relationship in
                !hiddenTables.contains(relationship.sourceTable)
                    && (!relationship.isWithinScope || !hiddenTables.contains(relationship.targetTable))
            }
        )
    }

    public func keepingRelatedTables(showsInferred: Bool) -> Self {
        keepingTables(hasRelationships: true, showsInferred: showsInferred)
    }

    public func keepingUnrelatedTables(showsInferred: Bool) -> Self {
        keepingTables(hasRelationships: false, showsInferred: showsInferred)
    }

    private func keepingTables(hasRelationships: Bool, showsInferred: Bool) -> Self {
        let visibleRelationships = relationships.filter { showsInferred || $0.kind == .foreignKey }
        var relatedTables = Set<String>()
        for relationship in visibleRelationships {
            relatedTables.insert(relationship.sourceTable)
            if relationship.isWithinScope {
                relatedTables.insert(relationship.targetTable)
            }
        }
        return Self(
            tables: tables.filter { relatedTables.contains($0.tableName) == hasRelationships },
            relationships: hasRelationships ? visibleRelationships : []
        )
    }

    public func directlyRelatedTableNames(to table: String, showsInferred: Bool) -> Set<String> {
        var neighbors = Set<String>()
        for relationship in relationships where relationship.isWithinScope && (showsInferred || relationship.kind == .foreignKey) {
            if relationship.sourceTable == table {
                neighbors.insert(relationship.targetTable)
            }
            if relationship.targetTable == table {
                neighbors.insert(relationship.sourceTable)
            }
        }
        return neighbors
    }

    private init(tables: [TableStructure], relationships: [Relationship]) {
        self.tables = tables
        self.relationships = relationships
    }

    public init(scope: String, tables: [TableStructure]) {
        self.tables = tables.sorted { $0.tableName < $1.tableName }
        let tablesByName = Dictionary(grouping: tables, by: \.tableName)

        relationships = self.tables.flatMap { table in
            let declared = table.foreignKeys.map { key in
                let targetScope = key.referencedSchema ?? scope
                return Relationship(
                    name: key.name,
                    kind: .foreignKey,
                    sourceTable: table.tableName,
                    targetTable: key.referencedTableName,
                    targetScope: targetScope,
                    isWithinScope: targetScope == scope,
                    columns: zip(key.columns, key.referencedColumns).map {
                        Relationship.ColumnPair(source: $0, target: $1)
                    }
                )
            }

            let constrainedColumns = Set(table.foreignKeys.flatMap(\.columns))
            let inferred = table.columns.compactMap { column -> Relationship? in
                guard column.name.hasSuffix("_id"), !constrainedColumns.contains(column.name) else {
                    return nil
                }

                let stem = String(column.name.dropLast(3))
                guard !stem.isEmpty else { return nil }

                let candidates = (tablesByName[stem] ?? []) + (tablesByName[stem + "s"] ?? [])
                guard candidates.count == 1, let target = candidates.first else { return nil }

                let primaryKey = target.columns.filter(\.isPrimaryKey)
                guard primaryKey.count == 1, let id = primaryKey.first, id.name == "id" else {
                    return nil
                }

                let sourceType = Self.normalizedType(column.dataType)
                guard !sourceType.isEmpty, sourceType == Self.normalizedType(id.dataType) else {
                    return nil
                }

                return Relationship(
                    name: column.name,
                    kind: .inferred,
                    sourceTable: table.tableName,
                    targetTable: target.tableName,
                    targetScope: scope,
                    isWithinScope: true,
                    columns: [Relationship.ColumnPair(source: column.name, target: id.name)]
                )
            }
            return declared + inferred
        }
    }

    private static func normalizedType(_ type: String) -> String {
        type.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
