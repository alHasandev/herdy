import Foundation

public struct PostgreSQLClient: Sendable {
    public let paths: HerdyPaths
    private let sshTunnels: SSHTunnelManager?
    private static let nullSentinel = "__HERDY_SQL_NULL__"

    public init(paths: HerdyPaths = HerdyPaths(), sshTunnels: SSHTunnelManager? = nil) {
        self.paths = paths
        self.sshTunnels = sshTunnels
    }

    private func resolveConfig(_ config: DatabaseConnectionConfig) async throws -> DatabaseConnectionConfig {
        guard config.usesSSHTunnel, let sshTunnels else { return config }
        return try await sshTunnels.resolveConnection(config)
    }

    public func testConnection(_ config: DatabaseConnectionConfig) async throws -> String {
        let db = config.defaultDatabase.isEmpty ? "postgres" : config.defaultDatabase
        do {
            let res = try await runSingleQuery(config: config, database: db, sql: "SELECT version();")
            return res.rows.first?.first?.rawText ?? "PostgreSQL"
        } catch let DatabaseClientError.queryFailed(msg) where db != "postgres" && msg.lowercased().contains("does not exist") {
            let res = try await runSingleQuery(config: config, database: "postgres", sql: "SELECT version();")
            return res.rows.first?.first?.rawText ?? "PostgreSQL"
        }
    }

    public func listDatabases(_ config: DatabaseConnectionConfig) async throws -> [String] {
        let db = config.defaultDatabase.isEmpty ? "postgres" : config.defaultDatabase
        let sql = "SELECT datname FROM pg_database WHERE datistemplate = false ORDER BY datname ASC;"
        do {
            let res = try await runSingleQuery(config: config, database: db, sql: sql)
            return res.rows.compactMap { $0.first?.rawText }
        } catch let DatabaseClientError.queryFailed(msg) where db != "postgres" && msg.lowercased().contains("does not exist") {
            let res = try await runSingleQuery(config: config, database: "postgres", sql: sql)
            return res.rows.compactMap { $0.first?.rawText }
        }
    }

    public func createDatabase(_ config: DatabaseConnectionConfig, name: String) async throws {
        let db = config.defaultDatabase.isEmpty ? "postgres" : config.defaultDatabase
        let q = SQLDialectHelper.quoteIdentifier(name, engine: .postgresql)
        _ = try await runSingleQuery(config: config, database: db, sql: "CREATE DATABASE \(q);")
    }

    public func dropDatabase(_ config: DatabaseConnectionConfig, name: String) async throws {
        let db = config.defaultDatabase.isEmpty ? "postgres" : config.defaultDatabase
        let q = SQLDialectHelper.quoteIdentifier(name, engine: .postgresql)
        _ = try await runSingleQuery(config: config, database: db, sql: "DROP DATABASE \(q);")
    }

    public func listSchemas(
        _ config: DatabaseConnectionConfig,
        database: String,
        includeSystem: Bool = false
    ) async throws -> [String] {
        let filter = includeSystem
            ? ""
            : "WHERE schema_name NOT LIKE 'pg_%' AND schema_name <> 'information_schema'"
        let sql = """
        SELECT schema_name
        FROM information_schema.schemata
        \(filter)
        ORDER BY CASE WHEN schema_name = 'public' THEN 0 ELSE 1 END, schema_name ASC;
        """
        let res = try await runSingleQuery(config: config, database: database, sql: sql)
        return res.rows.compactMap { $0.first?.rawText }
    }

    public func listObjects(
        _ config: DatabaseConnectionConfig,
        database: String,
        schema: String
    ) async throws -> [DatabaseObjectSummary] {
        let schemaLit = SQLDialectHelper.sqlLiteral(.text(schema))
        let sql = """
        SELECT
            c.relname AS object_name,
            c.relkind::text AS relkind,
            COALESCE(s.n_live_tup, GREATEST(c.reltuples::bigint, 0)) AS row_estimate,
            pg_total_relation_size(c.oid) AS total_bytes,
            COALESCE(obj_description(c.oid, 'pg_class'), '') AS comment
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        LEFT JOIN pg_stat_user_tables s ON s.relid = c.oid
        WHERE n.nspname = \(schemaLit)
          AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
        ORDER BY
          CASE c.relkind WHEN 'r' THEN 0 WHEN 'p' THEN 0 WHEN 'v' THEN 1 WHEN 'm' THEN 1 ELSE 2 END,
          c.relname ASC;
        """
        let res = try await runSingleQuery(config: config, database: database, sql: sql)
        return res.rows.compactMap { row in
            guard row.count >= 5, let name = row[0].rawText else { return nil }
            let relkind = row[1].rawText ?? "r"
            let kind: DatabaseObjectKind
            switch relkind {
            case "v", "m": kind = .view
            case "S": kind = .sequence
            default: kind = .table
            }
            let rowsEst = row[2].rawText.flatMap { Int64($0) }
            let bytes = row[3].rawText.flatMap { Int64($0) }
            let comment = row[4].rawText
            return DatabaseObjectSummary(
                name: name,
                schema: schema,
                kind: kind,
                rowCount: kind == .table ? rowsEst : nil,
                dataBytes: bytes,
                engine: relkind == "m" ? "Materialized View" : nil,
                comment: (comment?.isEmpty == false) ? comment : nil
            )
        }
    }

    public func inspectTableStructure(
        _ config: DatabaseConnectionConfig,
        database: String,
        schema: String,
        table: String
    ) async throws -> TableStructure {
        let schemaLit = SQLDialectHelper.sqlLiteral(.text(schema))
        let tableLit = SQLDialectHelper.sqlLiteral(.text(table))

        let colsSQL = """
        SELECT
            a.attname AS column_name,
            pg_catalog.format_type(a.atttypid, a.atttypmod) AS data_type,
            NOT a.attnotnull AS is_nullable,
            EXISTS (
                SELECT 1 FROM pg_constraint pk
                WHERE pk.conrelid = a.attrelid AND pk.contype = 'p' AND a.attnum = ANY(pk.conkey)
            ) AS is_primary,
            pg_get_expr(d.adbin, d.adrelid) AS default_value,
            COALESCE(col_description(a.attrelid, a.attnum), '') AS comment
        FROM pg_attribute a
        JOIN pg_class c ON c.oid = a.attrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
        WHERE n.nspname = \(schemaLit)
          AND c.relname = \(tableLit)
          AND a.attnum > 0
          AND NOT a.attisdropped
        ORDER BY a.attnum ASC;
        """

        let idxSQL = """
        SELECT
            i.relname AS index_name,
            ix.indisunique AS is_unique,
            ix.indisprimary AS is_primary,
            am.amname AS index_type,
            array_to_string(ARRAY(
                SELECT a.attname
                FROM unnest(ix.indkey) WITH ORDINALITY AS k(attnum, ord)
                JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = k.attnum
                ORDER BY k.ord
            ), ',') AS columns
        FROM pg_class t
        JOIN pg_namespace n ON n.oid = t.relnamespace
        JOIN pg_index ix ON ix.indrelid = t.oid
        JOIN pg_class i ON i.oid = ix.indexrelid
        JOIN pg_am am ON am.oid = i.relam
        WHERE n.nspname = \(schemaLit) AND t.relname = \(tableLit)
        ORDER BY ix.indisprimary DESC, i.relname ASC;
        """

        let fkSQL = """
        SELECT
            con.conname AS constraint_name,
            array_to_json(ARRAY(
                SELECT a.attname FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, ord)
                JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum
                ORDER BY k.ord
            ))::text AS cols,
            ref_ns.nspname AS ref_schema,
            ref_cls.relname AS ref_table,
            array_to_json(ARRAY(
                SELECT a.attname FROM unnest(con.confkey) WITH ORDINALITY AS k(attnum, ord)
                JOIN pg_attribute a ON a.attrelid = con.confrelid AND a.attnum = k.attnum
                ORDER BY k.ord
            ))::text AS ref_cols,
            con.confdeltype::text AS del_type,
            con.confupdtype::text AS upd_type
        FROM pg_constraint con
        JOIN pg_class cls ON cls.oid = con.conrelid
        JOIN pg_namespace ns ON ns.oid = cls.relnamespace
        JOIN pg_class ref_cls ON ref_cls.oid = con.confrelid
        JOIN pg_namespace ref_ns ON ref_ns.oid = ref_cls.relnamespace
        WHERE ns.nspname = \(schemaLit) AND cls.relname = \(tableLit) AND con.contype = 'f'
        ORDER BY con.conname ASC;
        """

        let colRes = try await runSingleQuery(config: config, database: database, sql: colsSQL)
        let idxRes = try await runSingleQuery(config: config, database: database, sql: idxSQL)
        let fkRes = try await runSingleQuery(config: config, database: database, sql: fkSQL)

        let columns: [TableColumnSchema] = colRes.rows.compactMap { row in
            guard row.count >= 6, let name = row[0].rawText else { return nil }
            let dataType = row[1].rawText ?? ""
            let nullable = (row[2].rawText ?? "t").lowercased() == "t" || (row[2].rawText ?? "").lowercased() == "true"
            let isPK = (row[3].rawText ?? "f").lowercased() == "t" || (row[3].rawText ?? "").lowercased() == "true"
            let defVal = row[4].rawText
            let comment = row[5].rawText
            let isAuto = (defVal ?? "").contains("nextval(")
            return TableColumnSchema(
                name: name,
                dataType: dataType,
                nullable: nullable,
                isPrimaryKey: isPK,
                isAutoIncrement: isAuto,
                defaultValue: defVal,
                extra: isAuto ? "auto_increment/serial" : nil,
                comment: (comment?.isEmpty == false) ? comment : nil
            )
        }

        let indexes: [TableIndexSchema] = idxRes.rows.compactMap { row in
            guard row.count >= 5, let name = row[0].rawText else { return nil }
            let isUnique = (row[1].rawText ?? "f").lowercased() == "t" || (row[1].rawText ?? "").lowercased() == "true"
            let isPrimary = (row[2].rawText ?? "f").lowercased() == "t" || (row[2].rawText ?? "").lowercased() == "true"
            let indexType = row[3].rawText
            let cols = (row[4].rawText ?? "").split(separator: ",").map(String.init)
            return TableIndexSchema(
                name: name,
                columns: cols,
                isUnique: isUnique,
                isPrimary: isPrimary,
                indexType: indexType
            )
        }

        func decodeFKAction(_ code: String?) -> String? {
            switch code {
            case "a": return "NO ACTION"
            case "r": return "RESTRICT"
            case "c": return "CASCADE"
            case "n": return "SET NULL"
            case "d": return "SET DEFAULT"
            default: return nil
            }
        }

        let foreignKeys: [TableForeignKeySchema] = fkRes.rows.compactMap { row in
            guard row.count >= 7,
                  let name = row[0].rawText,
                  let columnsJSON = row[1].rawText,
                  let refSchema = row[2].rawText,
                  let refTable = row[3].rawText,
                  let refColumnsJSON = row[4].rawText,
                  let cols = try? JSONDecoder().decode([String].self, from: Data(columnsJSON.utf8)),
                  let refCols = try? JSONDecoder().decode([String].self, from: Data(refColumnsJSON.utf8))
            else { return nil }
            return TableForeignKeySchema(
                name: name,
                columns: cols,
                referencedTable: "\(refSchema).\(refTable)",
                referencedColumns: refCols,
                onDelete: decodeFKAction(row[5].rawText),
                onUpdate: decodeFKAction(row[6].rawText),
                referencedSchema: refSchema,
                referencedTableName: refTable
            )
        }

        let ddl = reconstructDDL(schema: schema, table: table, columns: columns, foreignKeys: foreignKeys)
        return TableStructure(
            tableName: table,
            schema: schema,
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            createDDL: ddl
        )
    }

    public func fetchTablePage(
        _ config: DatabaseConnectionConfig,
        database: String,
        schema: String,
        table: String,
        filters: [QueryFilterRule] = [],
        sorts: [QuerySortRule] = [],
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> TableDataPage {
        let structure = try await inspectTableStructure(config, database: database, schema: schema, table: table)
        let dataSQL = SQLDialectHelper.buildSelectQuery(
            table: table,
            schema: schema,
            engine: .postgresql,
            filters: filters,
            sorts: sorts,
            limit: limit,
            offset: offset
        )
        let countSQL = SQLDialectHelper.buildCountQuery(
            table: table,
            schema: schema,
            engine: .postgresql,
            filters: filters
        )

        let dataRes = try await runSingleQuery(config: config, database: database, sql: dataSQL)
        let countRes = try await runSingleQuery(config: config, database: database, sql: countSQL)
        let total = countRes.rows.first?.first?.rawText.flatMap { Int64($0) } ?? Int64(dataRes.rows.count)
        let cols = dataRes.columns.isEmpty ? structure.columns.map(\.name) : dataRes.columns

        return TableDataPage(
            columns: cols,
            columnSchemas: structure.columns,
            rows: dataRes.rows,
            totalCount: total,
            limit: limit,
            offset: offset,
            executedSQL: dataSQL,
            durationMs: dataRes.durationMs
        )
    }

    public func applyMutations(
        _ config: DatabaseConnectionConfig,
        database: String,
        schema: String,
        table: String,
        mutations: [TableRowMutation]
    ) async throws -> Int {
        guard !mutations.isEmpty else { return 0 }
        var statements = ["BEGIN;"]
        for mutation in mutations {
            switch mutation {
            case .insert(let values):
                statements.append(SQLDialectHelper.buildInsertStatement(table: table, schema: schema, engine: .postgresql, values: values))
            case .update(let whereCols, let setValues):
                statements.append(SQLDialectHelper.buildUpdateStatement(table: table, schema: schema, engine: .postgresql, whereColumns: whereCols, setValues: setValues))
            case .delete(let whereCols):
                statements.append(SQLDialectHelper.buildDeleteStatement(table: table, schema: schema, engine: .postgresql, whereColumns: whereCols))
            }
        }
        statements.append("COMMIT;")
        _ = try await executeSQL(config, database: database, sql: statements.joined(separator: "\n"))
        return mutations.count
    }

    public func truncateTable(_ config: DatabaseConnectionConfig, database: String, schema: String, table: String) async throws {
        let q = SQLDialectHelper.qualifiedTableName(table: table, schema: schema, engine: .postgresql)
        _ = try await executeSQL(config, database: database, sql: "TRUNCATE TABLE \(q) RESTART IDENTITY;")
    }

    public func emptyTable(_ config: DatabaseConnectionConfig, database: String, schema: String, table: String) async throws {
        let q = SQLDialectHelper.qualifiedTableName(table: table, schema: schema, engine: .postgresql)
        _ = try await executeSQL(config, database: database, sql: "DELETE FROM \(q);")
    }

    public func dropTable(_ config: DatabaseConnectionConfig, database: String, schema: String, table: String, isView: Bool = false) async throws {
        let q = SQLDialectHelper.qualifiedTableName(table: table, schema: schema, engine: .postgresql)
        let keyword = isView ? "DROP VIEW" : "DROP TABLE"
        _ = try await executeSQL(config, database: database, sql: "\(keyword) \(q);")
    }

    public func explainSQL(_ config: DatabaseConnectionConfig, database: String?, sql: String) async throws -> QueryExecutionResult {
        let statements = SQLDialectHelper.splitSQLStatements(sql)
        guard let first = statements.first else {
            throw DatabaseClientError.queryFailed("No SQL statement to explain.")
        }
        let explainQuery = first.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("EXPLAIN")
            ? first
            : "EXPLAIN \(first)"
        return try await runSingleQuery(config: config, database: database, sql: explainQuery)
    }

    public func executeSQL(
        _ config: DatabaseConnectionConfig,
        database: String?,
        sql: String
    ) async throws -> [QueryExecutionResult] {
        let statements = SQLDialectHelper.splitSQLStatements(sql)
        guard !statements.isEmpty else { return [] }

        var results: [QueryExecutionResult] = []
        for stmt in statements {
            let res = try await runSingleQuery(config: config, database: database, sql: stmt)
            results.append(res)
        }
        return results
    }

    private func runSingleQuery(
        config: DatabaseConnectionConfig,
        database: String?,
        sql: String
    ) async throws -> QueryExecutionResult {
        let config = try await resolveConfig(config)
        guard let psqlPath = DatabaseClientLocator.findPsqlBinary(
            preferredBinDirectory: config.clientBinDirectory,
            paths: paths
        ) else {
            throw DatabaseClientError.binaryNotFound(.postgresql, "Install PostgreSQL via Herdy Services or `brew install libpq`.")
        }

        let targetDB = (database?.isEmpty == false) ? database! : (config.defaultDatabase.isEmpty ? "postgres" : config.defaultDatabase)
        let user = config.username.isEmpty ? "postgres" : config.username
        let args = [
            "-X",
            "--no-psqlrc",
            "-v", "ON_ERROR_STOP=1",
            "--csv",
            "-P", "null=\(Self.nullSentinel)",
            "-h", config.host,
            "-p", String(config.port),
            "-U", user,
            "-d", targetDB
        ]

        var env: [String: String] = ["PGCONNECT_TIMEOUT": "6"]
        if !config.password.isEmpty {
            env["PGPASSWORD"] = config.password
        }

        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullSQL = trimmed.hasSuffix(";") ? trimmed : "\(trimmed);"
        let output = try await DatabaseClientLocator.runProcessAsync(
            executable: psqlPath,
            arguments: args,
            extraEnvironment: env,
            stdinData: Data(fullSQL.utf8)
        )

        if output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "psql exited with status \(output.exitCode)"
            throw DatabaseClientError.queryFailed(errText)
        }

        let outText = String(data: output.stdout, encoding: .utf8) ?? ""
        let trimmedOut = outText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedOut.isEmpty {
            return QueryExecutionResult(
                columns: [],
                rows: [],
                affectedRows: nil,
                durationMs: output.durationMs,
                executedSQL: sql,
                message: "Statement executed successfully."
            )
        }

        if let tagInfo = parseCommandTagIfAny(trimmedOut) {
            return QueryExecutionResult(
                columns: [],
                rows: [],
                affectedRows: tagInfo.affectedRows,
                durationMs: output.durationMs,
                executedSQL: sql,
                message: tagInfo.message
            )
        }

        let parsed = SQLDialectHelper.parsePostgreSQLCSV(outText, nullSentinel: Self.nullSentinel)
        return QueryExecutionResult(
            columns: parsed.columns,
            rows: parsed.rows,
            affectedRows: nil,
            durationMs: output.durationMs,
            executedSQL: sql,
            message: "\(parsed.rows.count) row(s) returned."
        )
    }

    private func parseCommandTagIfAny(_ text: String) -> (affectedRows: Int?, message: String)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.count == 1 else { return nil }
        let line = lines[0].trimmingCharacters(in: .whitespacesAndNewlines)

        let singleWordTags = [
            "BEGIN", "COMMIT", "ROLLBACK", "START TRANSACTION",
            "CREATE DATABASE", "DROP DATABASE", "CREATE SCHEMA", "DROP SCHEMA",
            "CREATE TABLE", "ALTER TABLE", "DROP TABLE", "TRUNCATE TABLE",
            "CREATE VIEW", "DROP VIEW", "CREATE INDEX", "DROP INDEX",
            "CREATE SEQUENCE", "DROP SEQUENCE", "SET", "VACUUM", "ANALYZE"
        ]
        if singleWordTags.contains(line) {
            return (nil, "\(line) completed.")
        }

        if line.hasPrefix("INSERT ") {
            let parts = line.split(separator: " ")
            if parts.count == 3, let count = Int(parts[2]) {
                return (count, "Inserted \(count) row(s).")
            }
        }
        for prefix in ["UPDATE ", "DELETE ", "SELECT ", "MOVE ", "FETCH ", "COPY "] {
            if line.hasPrefix(prefix) {
                let parts = line.split(separator: " ")
                if parts.count == 2, let count = Int(parts[1]) {
                    return (count, "\(line) (\(count) row(s)).")
                }
            }
        }
        return nil
    }

    private func reconstructDDL(
        schema: String,
        table: String,
        columns: [TableColumnSchema],
        foreignKeys: [TableForeignKeySchema]
    ) -> String {
        let target = SQLDialectHelper.qualifiedTableName(table: table, schema: schema, engine: .postgresql)
        var lines: [String] = []
        for col in columns {
            let q = SQLDialectHelper.quoteIdentifier(col.name, engine: .postgresql)
            var parts = ["  \(q) \(col.dataType)"]
            if !col.nullable {
                parts.append("NOT NULL")
            }
            if let defVal = col.defaultValue, !defVal.isEmpty {
                parts.append("DEFAULT \(defVal)")
            }
            lines.append(parts.joined(separator: " "))
        }
        let pks = columns.filter(\.isPrimaryKey).map { SQLDialectHelper.quoteIdentifier($0.name, engine: .postgresql) }
        if !pks.isEmpty {
            lines.append("  PRIMARY KEY (\(pks.joined(separator: ", ")))")
        }
        for fk in foreignKeys {
            let fkName = SQLDialectHelper.quoteIdentifier(fk.name, engine: .postgresql)
            let cols = fk.columns.map { SQLDialectHelper.quoteIdentifier($0, engine: .postgresql) }.joined(separator: ", ")
            let refCols = fk.referencedColumns.map { SQLDialectHelper.quoteIdentifier($0, engine: .postgresql) }.joined(separator: ", ")
            var clause = "  CONSTRAINT \(fkName) FOREIGN KEY (\(cols)) REFERENCES \(fk.referencedTable) (\(refCols))"
            if let onDel = fk.onDelete { clause += " ON DELETE \(onDel)" }
            if let onUpd = fk.onUpdate { clause += " ON UPDATE \(onUpd)" }
            lines.append(clause)
        }
        return "CREATE TABLE \(target) (\n\(lines.joined(separator: ",\n"))\n);"
    }
}
