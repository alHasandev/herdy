import Foundation

public struct MySQLClient: Sendable {
    public let paths: HerdyPaths
    private let sshTunnels: SSHTunnelManager?

    public init(paths: HerdyPaths = HerdyPaths(), sshTunnels: SSHTunnelManager? = nil) {
        self.paths = paths
        self.sshTunnels = sshTunnels
    }

    private func resolveConfig(_ config: DatabaseConnectionConfig) async throws -> DatabaseConnectionConfig {
        guard config.usesSSHTunnel, let sshTunnels else { return config }
        return try await sshTunnels.resolveConnection(config)
    }

    public func testConnection(_ config: DatabaseConnectionConfig) async throws -> String {
        let result = try await runSingleQuery(config: config, database: nil, sql: "SELECT VERSION() AS version;")
        let version = result.rows.first?.first?.rawText ?? "MySQL"
        return version
    }

    public func listDatabases(_ config: DatabaseConnectionConfig) async throws -> [String] {
        let result = try await runSingleQuery(config: config, database: nil, sql: "SHOW DATABASES;")
        return result.rows.compactMap { $0.first?.rawText }.sorted()
    }

    public func createDatabase(_ config: DatabaseConnectionConfig, name: String) async throws {
        let q = SQLDialectHelper.quoteIdentifier(name, engine: .mysql)
        _ = try await executeSQL(config, database: nil, sql: "CREATE DATABASE \(q) CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;")
    }

    public func dropDatabase(_ config: DatabaseConnectionConfig, name: String) async throws {
        let q = SQLDialectHelper.quoteIdentifier(name, engine: .mysql)
        _ = try await executeSQL(config, database: nil, sql: "DROP DATABASE \(q);")
    }

    public func listObjects(_ config: DatabaseConnectionConfig, database: String) async throws -> [DatabaseObjectSummary] {
        let dbLit = SQLDialectHelper.sqlLiteral(.text(database))
        let sql = """
        SELECT TABLE_NAME, TABLE_TYPE, ENGINE, TABLE_ROWS, COALESCE(DATA_LENGTH, 0) + COALESCE(INDEX_LENGTH, 0) AS TOTAL_BYTES, COALESCE(TABLE_COMMENT, '') AS TABLE_COMMENT
        FROM information_schema.TABLES
        WHERE TABLE_SCHEMA = \(dbLit)
        ORDER BY TABLE_TYPE ASC, TABLE_NAME ASC;
        """
        let res = try await runSingleQuery(config: config, database: database, sql: sql)
        return res.rows.compactMap { row in
            guard row.count >= 6, let name = row[0].rawText else { return nil }
            let typeRaw = (row[1].rawText ?? "").uppercased()
            let kind: DatabaseObjectKind = typeRaw.contains("VIEW") ? .view : .table
            let engine = row[2].rawText
            let rowCount = row[3].rawText.flatMap { Int64($0) }
            let totalBytes = row[4].rawText.flatMap { Int64($0) }
            let comment = row[5].rawText
            return DatabaseObjectSummary(
                name: name,
                schema: database,
                kind: kind,
                rowCount: rowCount,
                dataBytes: totalBytes,
                engine: engine,
                comment: (comment?.isEmpty == false) ? comment : nil
            )
        }
    }

    public func inspectTableStructure(
        _ config: DatabaseConnectionConfig,
        database: String,
        table: String
    ) async throws -> TableStructure {
        let dbLit = SQLDialectHelper.sqlLiteral(.text(database))
        let tblLit = SQLDialectHelper.sqlLiteral(.text(table))

        let colsSQL = """
        SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, COLUMN_DEFAULT, EXTRA, COLUMN_COMMENT
        FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = \(dbLit) AND TABLE_NAME = \(tblLit)
        ORDER BY ORDINAL_POSITION ASC;
        """
        let idxSQL = """
        SELECT INDEX_NAME, NON_UNIQUE, INDEX_TYPE, COLUMN_NAME
        FROM information_schema.STATISTICS
        WHERE TABLE_SCHEMA = \(dbLit) AND TABLE_NAME = \(tblLit)
        ORDER BY INDEX_NAME ASC, SEQ_IN_INDEX ASC;
        """
        let fkSQL = """
        SELECT kcu.CONSTRAINT_NAME, kcu.COLUMN_NAME, kcu.REFERENCED_TABLE_NAME, kcu.REFERENCED_COLUMN_NAME,
               COALESCE(rc.DELETE_RULE, '') AS DELETE_RULE, COALESCE(rc.UPDATE_RULE, '') AS UPDATE_RULE,
               kcu.REFERENCED_TABLE_SCHEMA
        FROM information_schema.KEY_COLUMN_USAGE kcu
        LEFT JOIN information_schema.REFERENTIAL_CONSTRAINTS rc
          ON rc.CONSTRAINT_SCHEMA = kcu.TABLE_SCHEMA AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME AND rc.TABLE_NAME = kcu.TABLE_NAME
        WHERE kcu.TABLE_SCHEMA = \(dbLit) AND kcu.TABLE_NAME = \(tblLit) AND kcu.REFERENCED_TABLE_NAME IS NOT NULL
        ORDER BY kcu.CONSTRAINT_NAME ASC, kcu.ORDINAL_POSITION ASC;
        """
        let qTable = SQLDialectHelper.quoteIdentifier(table, engine: .mysql)
        let ddlSQL = "SHOW CREATE TABLE \(qTable);"

        let results = try await executeSQL(config, database: database, sql: "\(colsSQL)\n\(idxSQL)\n\(fkSQL)\n\(ddlSQL)")

        var columns: [TableColumnSchema] = []
        if results.indices.contains(0) {
            for row in results[0].rows where row.count >= 7 {
                guard let colName = row[0].rawText else { continue }
                let dataType = row[1].rawText ?? ""
                let nullable = (row[2].rawText ?? "").uppercased() == "YES"
                let colKey = (row[3].rawText ?? "").uppercased()
                let defaultVal = row[4].rawText
                let extra = row[5].rawText
                let comment = row[6].rawText
                columns.append(TableColumnSchema(
                    name: colName,
                    dataType: dataType,
                    nullable: nullable,
                    isPrimaryKey: colKey == "PRI",
                    isAutoIncrement: (extra ?? "").lowercased().contains("auto_increment"),
                    defaultValue: defaultVal,
                    extra: (extra?.isEmpty == false) ? extra : nil,
                    comment: (comment?.isEmpty == false) ? comment : nil
                ))
            }
        }

        var indexes: [TableIndexSchema] = []
        if results.indices.contains(1) {
            var grouped: [String: (nonUnique: Bool, type: String?, cols: [String])] = [:]
            var order: [String] = []
            for row in results[1].rows where row.count >= 4 {
                guard let idxName = row[0].rawText, let colName = row[3].rawText else { continue }
                let nonUnique = (row[1].rawText ?? "1") != "0"
                let idxType = row[2].rawText
                if grouped[idxName] == nil {
                    order.append(idxName)
                    grouped[idxName] = (nonUnique, idxType, [colName])
                } else {
                    grouped[idxName]?.cols.append(colName)
                }
            }
            for name in order {
                if let entry = grouped[name] {
                    indexes.append(TableIndexSchema(
                        name: name,
                        columns: entry.cols,
                        isUnique: !entry.nonUnique,
                        isPrimary: name.uppercased() == "PRIMARY",
                        indexType: entry.type
                    ))
                }
            }
        }

        var foreignKeys: [TableForeignKeySchema] = []
        if results.indices.contains(2) {
            var grouped: [String: (cols: [String], refTable: String, refCols: [String], onDelete: String?, onUpdate: String?, refSchema: String?)] = [:]
            var order: [String] = []
            for row in results[2].rows where row.count >= 7 {
                guard let fkName = row[0].rawText,
                      let col = row[1].rawText,
                      let refTable = row[2].rawText,
                      let refCol = row[3].rawText else { continue }
                let delRule = row[4].rawText
                let updRule = row[5].rawText
                if grouped[fkName] == nil {
                    order.append(fkName)
                    grouped[fkName] = ([col], refTable, [refCol], delRule, updRule, row[6].rawText)
                } else {
                    grouped[fkName]?.cols.append(col)
                    grouped[fkName]?.refCols.append(refCol)
                }
            }
            for name in order {
                if let entry = grouped[name] {
                    foreignKeys.append(TableForeignKeySchema(
                        name: name,
                        columns: entry.cols,
                        referencedTable: entry.refTable,
                        referencedColumns: entry.refCols,
                        onDelete: (entry.onDelete?.isEmpty == false) ? entry.onDelete : nil,
                        onUpdate: (entry.onUpdate?.isEmpty == false) ? entry.onUpdate : nil,
                        referencedSchema: entry.refSchema
                    ))
                }
            }
        }

        var createDDL = ""
        if results.indices.contains(3), let firstRow = results[3].rows.first, firstRow.count >= 2 {
            createDDL = firstRow[1].rawText ?? ""
        }

        return TableStructure(
            tableName: table,
            schema: database,
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            createDDL: createDDL
        )
    }

    public func fetchTablePage(
        _ config: DatabaseConnectionConfig,
        database: String,
        table: String,
        filters: [QueryFilterRule] = [],
        sorts: [QuerySortRule] = [],
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> TableDataPage {
        let structure = try await inspectTableStructure(config, database: database, table: table)
        let dataSQL = SQLDialectHelper.buildSelectQuery(
            table: table,
            schema: database,
            engine: .mysql,
            filters: filters,
            sorts: sorts,
            limit: limit,
            offset: offset
        )
        let countSQL = SQLDialectHelper.buildCountQuery(
            table: table,
            schema: database,
            engine: .mysql,
            filters: filters
        )

        let results = try await executeSQL(config, database: database, sql: "\(dataSQL)\n\(countSQL)")
        let dataResult = results.first ?? QueryExecutionResult()
        let countValue = results.dropFirst().first?.rows.first?.first?.rawText.flatMap { Int64($0) } ?? Int64(dataResult.rows.count)
        let cols = dataResult.columns.isEmpty ? structure.columns.map(\.name) : dataResult.columns

        return TableDataPage(
            columns: cols,
            columnSchemas: structure.columns,
            rows: dataResult.rows,
            totalCount: countValue,
            limit: limit,
            offset: offset,
            executedSQL: dataSQL,
            durationMs: dataResult.durationMs
        )
    }

    public func applyMutations(
        _ config: DatabaseConnectionConfig,
        database: String,
        table: String,
        mutations: [TableRowMutation]
    ) async throws -> Int {
        guard !mutations.isEmpty else { return 0 }
        var statements = ["START TRANSACTION;"]
        for mutation in mutations {
            switch mutation {
            case .insert(let values):
                statements.append(SQLDialectHelper.buildInsertStatement(table: table, schema: database, engine: .mysql, values: values))
            case .update(let whereCols, let setValues):
                statements.append(SQLDialectHelper.buildUpdateStatement(table: table, schema: database, engine: .mysql, whereColumns: whereCols, setValues: setValues))
            case .delete(let whereCols):
                statements.append(SQLDialectHelper.buildDeleteStatement(table: table, schema: database, engine: .mysql, whereColumns: whereCols))
            }
        }
        statements.append("COMMIT;")
        _ = try await executeSQL(config, database: database, sql: statements.joined(separator: "\n"))
        return mutations.count
    }

    public func truncateTable(_ config: DatabaseConnectionConfig, database: String, table: String) async throws {
        let q = SQLDialectHelper.quoteIdentifier(table, engine: .mysql)
        _ = try await executeSQL(config, database: database, sql: "TRUNCATE TABLE \(q);")
    }

    public func emptyTable(_ config: DatabaseConnectionConfig, database: String, table: String) async throws {
        let q = SQLDialectHelper.quoteIdentifier(table, engine: .mysql)
        _ = try await executeSQL(config, database: database, sql: "DELETE FROM \(q);")
    }

    public func dropTable(_ config: DatabaseConnectionConfig, database: String, table: String, isView: Bool = false) async throws {
        let q = SQLDialectHelper.quoteIdentifier(table, engine: .mysql)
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

    public static func buildTCPArguments(for config: DatabaseConnectionConfig, database: String?) -> [String] {
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetHost = trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost
        var args = [
            "--xml",
            "--default-character-set=utf8mb4",
            "--connect-timeout=6",
            "--protocol=tcp",
            "-h", targetHost,
            "-P", String(config.port),
            "-u", config.username.isEmpty ? "root" : config.username
        ]
        if let database, !database.isEmpty {
            args.append(database)
        }
        return args
    }

    public static func buildSocketArguments(
        for config: DatabaseConnectionConfig,
        socketPath: String,
        database: String?
    ) -> [String] {
        var args = [
            "--xml",
            "--default-character-set=utf8mb4",
            "--connect-timeout=6",
            "-S", socketPath,
            "-u", config.username.isEmpty ? "root" : config.username
        ]
        if let database, !database.isEmpty {
            args.append(database)
        }
        return args
    }

    public static func shouldFallbackToSocket(stderr: String) -> Bool {
        let lower = stderr.lowercased()
        let transportMarkers = [
            "can't connect",
            "cannot connect",
            "connection refused",
            "error 2002",
            "error 2003",
            "lost connection"
        ]
        return transportMarkers.contains(where: { lower.contains($0) })
    }

    public func executeSQL(
        _ config: DatabaseConnectionConfig,
        database: String?,
        sql: String
    ) async throws -> [QueryExecutionResult] {
        let config = try await resolveConfig(config)
        guard let mysqlPath = DatabaseClientLocator.findMySQLBinary(
            preferredBinDirectory: config.clientBinDirectory,
            paths: paths
        ) else {
            throw DatabaseClientError.binaryNotFound(.mysql, "Install MySQL via Herdy Services or `brew install mysql-client`.")
        }

        let args = Self.buildTCPArguments(for: config, database: database)

        var env: [String: String] = [:]
        if !config.password.isEmpty {
            env["MYSQL_PWD"] = config.password
        }

        let stdinData = Data(sql.utf8)
        var output = try await DatabaseClientLocator.runProcessAsync(
            executable: mysqlPath,
            arguments: args,
            extraEnvironment: env,
            stdinData: stdinData
        )

        // Fallback to Herdy Unix socket only when local TCP transport fails and socket exists
        let tcpErrText = String(data: output.stderr, encoding: .utf8) ?? ""
        if output.exitCode != 0,
           Self.shouldFallbackToSocket(stderr: tcpErrText),
           let sock = config.socketPath,
           !sock.isEmpty,
           FileManager.default.fileExists(atPath: sock),
           (config.host == "127.0.0.1" || config.host == "localhost") {
            let sockArgs = Self.buildSocketArguments(for: config, socketPath: sock, database: database)
            output = try await DatabaseClientLocator.runProcessAsync(
                executable: mysqlPath,
                arguments: sockArgs,
                extraEnvironment: env,
                stdinData: stdinData
            )
        }

        if output.exitCode != 0 {
            let errText = String(data: output.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "mysql exited with status \(output.exitCode)"
            let cleaned = errText.replacingOccurrences(of: "mysql: [Warning] Using a password on the command line interface can be insecure.", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            throw DatabaseClientError.queryFailed(cleaned.isEmpty ? "MySQL query failed (exit \(output.exitCode))." : cleaned)
        }

        let parsedSets = try SQLDialectHelper.parseMySQLXML(output.stdout)
        if parsedSets.isEmpty {
            return [
                QueryExecutionResult(
                    columns: [],
                    rows: [],
                    affectedRows: nil,
                    durationMs: output.durationMs,
                    executedSQL: sql,
                    message: "Query executed successfully."
                )
            ]
        }

        return parsedSets.map { set in
            QueryExecutionResult(
                columns: set.columns,
                rows: set.rows,
                affectedRows: nil,
                durationMs: output.durationMs,
                executedSQL: sql,
                message: "\(set.rows.count) row(s) returned."
            )
        }
    }

    private func runSingleQuery(
        config: DatabaseConnectionConfig,
        database: String?,
        sql: String
    ) async throws -> QueryExecutionResult {
        let results = try await executeSQL(config, database: database, sql: sql)
        return results.first ?? QueryExecutionResult(executedSQL: sql)
    }
}
