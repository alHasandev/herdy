import XCTest
@testable import HerdyCore

final class DatabaseRelationshipDiagramTests: XCTestCase {
    func testDeclaredKeysPreserveCompositeOrderAndTargetScope() {
        let nodes = TableStructure(
            tableName: "nodes",
            columns: [.init(name: "id", dataType: "integer", isPrimaryKey: true)],
            foreignKeys: [
                .init(
                    name: "parent", columns: ["parent_id"],
                    referencedTable: "local.nodes", referencedColumns: ["id"],
                    referencedSchema: "local", referencedTableName: "nodes"
                ),
                .init(
                    name: "pair", columns: ["first_id", "second_id"],
                    referencedTable: "pairs", referencedColumns: ["b", "a"]
                ),
                .init(
                    name: "external", columns: ["remote_id"],
                    referencedTable: "nodes", referencedColumns: ["id"], referencedSchema: "remote"
                )
            ]
        )
        let diagram = DatabaseRelationshipDiagram(
            scope: "local",
            tables: [TableStructure(tableName: "pairs"), nodes, TableStructure(tableName: "isolated")]
        )

        XCTAssertEqual(diagram.tables.map(\.tableName), ["isolated", "nodes", "pairs"])
        XCTAssertEqual(diagram.relationships.map(\.kind), [.foreignKey, .foreignKey, .foreignKey])
        XCTAssertEqual(diagram.relationships.map(\.targetTable), ["nodes", "pairs", "nodes"])
        XCTAssertEqual(diagram.relationships.map(\.isWithinScope), [true, true, false])
        XCTAssertEqual(diagram.relationships.map(\.targetScope), ["local", "local", "remote"])
        XCTAssertEqual(diagram.relationships[1].columns.map(\.source), ["first_id", "second_id"])
        XCTAssertEqual(diagram.relationships[1].columns.map(\.target), ["b", "a"])
    }

    func testInferenceRequiresUniqueTargetCompatibleTypeAndSingleIDPrimaryKey() {
        let posts = TableStructure(
            tableName: "posts",
            columns: [
                .init(name: "user_id", dataType: " BIGINT   UNSIGNED "),
                .init(name: "org_id", dataType: "bigint unsigned"),
                .init(name: "team_id", dataType: "bigint"),
                .init(name: "role_id", dataType: "bigint unsigned"),
                .init(name: "group_id", dataType: "bigint unsigned"),
                .init(name: "missing_id", dataType: "bigint unsigned")
            ],
            foreignKeys: [
                .init(
                    name: "group_external", columns: ["group_id"],
                    referencedTable: "groups", referencedColumns: ["id"], referencedSchema: "external"
                )
            ]
        )
        let id = TableColumnSchema(name: "id", dataType: "bigint unsigned", isPrimaryKey: true)
        let diagram = DatabaseRelationshipDiagram(scope: "local", tables: [
            posts,
            TableStructure(tableName: "users", columns: [id]),
            TableStructure(tableName: "org", columns: [id]),
            TableStructure(tableName: "orgs", columns: [id]),
            TableStructure(tableName: "teams", columns: [id]),
            TableStructure(tableName: "roles", columns: [
                id, .init(name: "tenant_id", dataType: "bigint unsigned", isPrimaryKey: true)
            ]),
            TableStructure(tableName: "groups", columns: [id])
        ])

        let inferred = diagram.relationships.filter { $0.kind == .inferred }
        XCTAssertEqual(inferred.map(\.targetTable), ["users"])
        XCTAssertEqual(inferred.first?.columns.first?.source, "user_id")
        XCTAssertEqual(inferred.first?.columns.first?.target, "id")
    }

    func testMermaidExportPreservesExternalReferencesAndEscapesDiagramSyntax() {
        let id = TableColumnSchema(name: "id", dataType: "integer", isPrimaryKey: true)
        let diagram = DatabaseRelationshipDiagram(scope: "public", tables: [
            TableStructure(tableName: "isolated direction TB"),
            TableStructure(tableName: "users", columns: [id]),
            TableStructure(tableName: "posts", columns: [
                id,
                .init(name: "user_id", dataType: "integer"),
                .init(name: "archive id", dataType: "double precision", nullable: false)
            ], foreignKeys: [
                .init(
                    name: "archive \"users\"", columns: ["archive id"], referencedTable: "users",
                    referencedColumns: ["id"], referencedSchema: "archive"
                )
            ])
        ])

        let markdown = diagram.mermaidMarkdown()
        XCTAssertTrue(markdown.hasPrefix("```mermaid\nerDiagram\n"))
        XCTAssertTrue(markdown.hasSuffix("\n```\n"))
        XCTAssertTrue(markdown.contains("table_1[\"isolated direction#32;TB\"]"))
        XCTAssertTrue(markdown.contains("integer id PK"))
        XCTAssertTrue(markdown.contains("sql_type column_3 FK \"Column: archive id · SQL type: double precision\""))
        XCTAssertTrue(markdown.contains("external_1[\"archive.users\"]"))
        XCTAssertTrue(markdown.contains("external_1 ||..o{ table_2 : \"archive #34;users#34; (archive id → id)\""))
        XCTAssertTrue(markdown.contains("table_3 |o..o{ table_2 : \"Inferred: user_id (user_id → id)\""))

        let declaredOnly = diagram.mermaidMarkdown(showsInferred: false)
        XCTAssertFalse(declaredOnly.contains("Inferred:"))
        XCTAssertTrue(declaredOnly.contains("external_1 ||..o{ table_2"))
        XCTAssertTrue(declaredOnly.contains("integer user_id"))
    }
}
