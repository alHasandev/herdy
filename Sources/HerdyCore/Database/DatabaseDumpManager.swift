import Darwin
import Foundation

public enum DatabaseExportMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case structureAndData
    case structureOnly
    case dataOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .structureAndData: return "Structure & Data"
        case .structureOnly: return "Structure Only"
        case .dataOnly: return "Data Only"
        }
    }
}

public enum DatabaseExportFormat: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case sql
    case sqlGzip
    case pgCustom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sql: return "SQL (.sql)"
        case .sqlGzip: return "Compressed SQL (.sql.gz)"
        case .pgCustom: return "PostgreSQL Custom (.dump)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .sql: return "sql"
        case .sqlGzip: return "sql.gz"
        case .pgCustom: return "dump"
        }
    }

    public static func supportedFormats(for engine: DatabaseEngine) -> [DatabaseExportFormat] {
        switch engine {
        case .mysql:
            return [.sql, .sqlGzip]
        case .postgresql:
            return [.sql, .sqlGzip, .pgCustom]
        case .redis:
            return []
        }
    }
}

public enum DatabaseImportDetectedFormat: String, Codable, Equatable, Hashable, Sendable {
    case plainSQL
    case gzipSQL
    case pgCustomArchive

    public var displayName: String {
        switch self {
        case .plainSQL: return "Plain SQL"
        case .gzipSQL: return "Gzipped SQL"
        case .pgCustomArchive: return "PostgreSQL Custom Dump"
        }
    }
}

public struct DatabaseExportOptions: Equatable, Sendable {
    public var database: String
    public var schema: String?
    public var tables: [String]
    public var mode: DatabaseExportMode
    public var format: DatabaseExportFormat
    public var includeDropStatements: Bool
    public var singleTransaction: Bool
    public var includeRoutinesAndTriggers: Bool
    public var noOwnerAndPrivileges: Bool
    public var outputPath: String

    public init(
        database: String,
        schema: String? = nil,
        tables: [String] = [],
        mode: DatabaseExportMode = .structureAndData,
        format: DatabaseExportFormat = .sql,
        includeDropStatements: Bool = true,
        singleTransaction: Bool = true,
        includeRoutinesAndTriggers: Bool = true,
        noOwnerAndPrivileges: Bool = true,
        outputPath: String
    ) {
        self.database = database
        self.schema = schema
        self.tables = tables
        self.mode = mode
        self.format = format
        self.includeDropStatements = includeDropStatements
        self.singleTransaction = singleTransaction
        self.includeRoutinesAndTriggers = includeRoutinesAndTriggers
        self.noOwnerAndPrivileges = noOwnerAndPrivileges
        self.outputPath = outputPath
    }
}

public struct DatabaseImportOptions: Equatable, Sendable {
    public var database: String
    public var inputPath: String
    public var createDatabaseIfMissing: Bool
    public var stopOnError: Bool
    public var cleanBeforeRestore: Bool
    public var disableForeignKeyChecks: Bool
    public var convertMariaDBDump: Bool
    public var fixUnsupportedCollation = false

    public init(
        database: String,
        inputPath: String,
        createDatabaseIfMissing: Bool = false,
        stopOnError: Bool = true,
        cleanBeforeRestore: Bool = false,
        disableForeignKeyChecks: Bool = false,
        convertMariaDBDump: Bool = false
    ) {
        self.database = database
        self.inputPath = inputPath
        self.createDatabaseIfMissing = createDatabaseIfMissing
        self.stopOnError = stopOnError
        self.cleanBeforeRestore = cleanBeforeRestore
        self.disableForeignKeyChecks = disableForeignKeyChecks
        self.convertMariaDBDump = convertMariaDBDump
    }
}

public struct DatabaseTransferResult: Equatable, Sendable {
    public let filePath: String
    public let bytesTransferred: Int64
    public let durationMs: Double
    public let warnings: [String]
    public let summary: String

    public init(
        filePath: String,
        bytesTransferred: Int64,
        durationMs: Double,
        warnings: [String] = [],
        summary: String
    ) {
        self.filePath = filePath
        self.bytesTransferred = bytesTransferred
        self.durationMs = durationMs
        self.warnings = warnings
        self.summary = summary
    }
}

public struct DatabaseDumpManager: Sendable {
    private static let mysqlGTIDOption = "--set-gtid-purged=OFF"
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

    // MARK: - Format Detection & Naming Helpers

    public static func detectImportFormat(atPath path: String) -> DatabaseImportDetectedFormat {
        if let handle = FileHandle(forReadingAtPath: path) {
            let magic = handle.readData(ofLength: 5)
            try? handle.close()
            if magic.count >= 5 && Array(magic.prefix(5)) == [0x50, 0x47, 0x44, 0x4D, 0x50] {
                return .pgCustomArchive
            }
            if magic.count >= 2 && Array(magic.prefix(2)) == [0x1F, 0x8B] {
                return .gzipSQL
            }
            if !magic.isEmpty {
                return .plainSQL
            }
        }

        let lower = path.lowercased()
        if lower.hasSuffix(".gz") {
            return .gzipSQL
        }
        if lower.hasSuffix(".dump") || lower.hasSuffix(".backup") {
            return .pgCustomArchive
        }
        return .plainSQL
    }

    public static func suggestedExportFilename(
        database: String,
        tables: [String] = [],
        format: DatabaseExportFormat,
        date: Date = Date()
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: date)

        let cleanDB = sanitizeFilenameToken(database.isEmpty ? "database" : database)
        let tablePart: String
        if tables.count == 1, let only = tables.first, !only.isEmpty {
            tablePart = "-\(sanitizeFilenameToken(only))"
        } else if tables.count > 1 {
            tablePart = "-\(tables.count)tables"
        } else {
            tablePart = ""
        }
        return "\(cleanDB)\(tablePart)_\(stamp).\(format.fileExtension)"
    }

    public static func replaceFileExtension(in path: String, with format: DatabaseExportFormat) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let knownSuffixes = [".sql.gz", ".sql", ".dump", ".backup", ".gz"]
        var base = trimmed
        let lower = trimmed.lowercased()
        for suffix in knownSuffixes where lower.hasSuffix(suffix) {
            base = String(trimmed.dropLast(suffix.count))
            break
        }
        return "\(base).\(format.fileExtension)"
    }

    private static func sanitizeFilenameToken(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped)
        return collapsed.isEmpty ? "database" : collapsed
    }

    // MARK: - Argument Builders

    public static func buildMySQLDumpArguments(
        config: DatabaseConnectionConfig,
        options: DatabaseExportOptions,
        socketPath: String? = nil
    ) -> [String] {
        let user = config.username.isEmpty ? "root" : config.username
        var args: [String]
        if let socketPath, !socketPath.isEmpty {
            args = ["-S", socketPath, "-u", user]
        } else {
            let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let host = trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost
            args = ["--protocol=tcp", "-h", host, "-P", String(config.port), "-u", user]
        }

        args.append(contentsOf: ["--default-character-set=utf8mb4", "--hex-blob", mysqlGTIDOption])

        if options.singleTransaction && options.mode != .structureOnly {
            args.append("--single-transaction")
        }

        switch options.mode {
        case .structureAndData:
            break
        case .structureOnly:
            args.append("--no-data")
        case .dataOnly:
            args.append("--no-create-info")
        }

        if options.mode != .dataOnly {
            args.append(options.includeDropStatements ? "--add-drop-table" : "--skip-add-drop-table")
            if options.includeRoutinesAndTriggers {
                args.append(contentsOf: ["--routines", "--triggers"])
            }
        }

        args.append(options.database)
        if !options.tables.isEmpty {
            args.append(contentsOf: options.tables)
        }
        return args
    }

    public static func buildPgDumpArguments(
        config: DatabaseConnectionConfig,
        options: DatabaseExportOptions
    ) -> [String] {
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost
        let user = config.username.isEmpty ? "postgres" : config.username

        var args = [
            "-h", host,
            "-p", String(config.port),
            "-U", user,
            "-d", options.database,
            options.format == .pgCustom ? "-Fc" : "-Fp"
        ]

        switch options.mode {
        case .structureAndData:
            break
        case .structureOnly:
            args.append("--schema-only")
        case .dataOnly:
            args.append("--data-only")
        }

        if options.includeDropStatements && options.mode != .dataOnly && options.format != .pgCustom {
            args.append(contentsOf: ["--clean", "--if-exists"])
        }

        if options.noOwnerAndPrivileges {
            args.append(contentsOf: ["--no-owner", "--no-privileges"])
        }

        let schema = options.schema?.trimmingCharacters(in: .whitespacesAndNewlines)
        if options.tables.isEmpty {
            if let schema, !schema.isEmpty {
                args.append(contentsOf: ["-n", schema])
            }
        } else {
            for table in options.tables {
                let target = (schema?.isEmpty == false) ? "\(schema!).\(table)" : table
                args.append(contentsOf: ["-t", target])
            }
        }

        if options.format == .pgCustom {
            args.append(contentsOf: ["-f", options.outputPath])
        }

        return args
    }

    public static func buildMySQLImportArguments(
        config: DatabaseConnectionConfig,
        options: DatabaseImportOptions,
        socketPath: String? = nil
    ) -> [String] {
        let user = config.username.isEmpty ? "root" : config.username
        var args: [String]
        if let socketPath, !socketPath.isEmpty {
            args = ["-S", socketPath, "-u", user]
        } else {
            let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let host = trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost
            args = ["--protocol=tcp", "-h", host, "-P", String(config.port), "-u", user]
        }

        args.append("--default-character-set=utf8mb4")
        if !options.stopOnError {
            args.append("--force")
        }
        if options.disableForeignKeyChecks {
            args.append("--init-command=SET SESSION FOREIGN_KEY_CHECKS=0;")
        }
        args.append(options.database)
        return args
    }

    public static func buildPsqlImportArguments(
        config: DatabaseConnectionConfig,
        options: DatabaseImportOptions,
        useStdin: Bool
    ) -> [String] {
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost
        let user = config.username.isEmpty ? "postgres" : config.username

        var args = ["-X", "--no-psqlrc"]
        if options.stopOnError {
            args.append(contentsOf: ["-v", "ON_ERROR_STOP=1"])
        }
        args.append(contentsOf: ["-h", host, "-p", String(config.port), "-U", user, "-d", options.database])
        if !useStdin {
            args.append(contentsOf: ["-f", options.inputPath])
        }
        return args
    }

    public static func buildPgRestoreArguments(
        config: DatabaseConnectionConfig,
        options: DatabaseImportOptions
    ) -> [String] {
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = trimmedHost.isEmpty ? "127.0.0.1" : trimmedHost
        let user = config.username.isEmpty ? "postgres" : config.username

        var args = [
            "-h", host,
            "-p", String(config.port),
            "-U", user,
            "-d", options.database,
            "--no-owner",
            "--no-privileges"
        ]
        if options.cleanBeforeRestore {
            args.append(contentsOf: ["--clean", "--if-exists"])
        }
        if options.stopOnError {
            args.append("--exit-on-error")
        }
        args.append(options.inputPath)
        return args
    }

    // MARK: - Streaming Export & Import Execution

    public func exportDatabase(
        _ config: DatabaseConnectionConfig,
        options: DatabaseExportOptions
    ) async throws -> DatabaseTransferResult {
        guard config.engine.isRelational else {
            throw DatabaseClientError.unsupportedOperation("Database export is only supported for MySQL and PostgreSQL.")
        }
        let config = try await resolveConfig(config)
        let dbName = options.database.trimmingCharacters(in: .whitespacesAndNewlines)
        let outPath = options.outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dbName.isEmpty else {
            throw DatabaseClientError.queryFailed("Please select a database to export.")
        }
        guard !outPath.isEmpty else {
            throw DatabaseClientError.queryFailed("Please choose a destination file path.")
        }

        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let start = CFAbsoluteTimeGetCurrent()
        var warnings: [String] = []

        switch config.engine {
        case .mysql:
            guard options.format != .pgCustom else {
                throw DatabaseClientError.unsupportedOperation("PostgreSQL custom dump format is not supported for MySQL.")
            }
            guard let dumpPath = DatabaseClientLocator.findMySQLDumpBinary(
                preferredBinDirectory: config.clientBinDirectory,
                paths: paths
            ) else {
                throw DatabaseClientError.binaryNotFound(.mysql, "Install MySQL via Herdy Services or `brew install mysql-client`.")
            }

            var env: [String: String] = [:]
            if !config.password.isEmpty {
                env["MYSQL_PWD"] = config.password
            }

            let temporaryURL = outURL.deletingLastPathComponent()
                .appendingPathComponent(".herdy-export-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: temporaryURL) }

            var dumpOptions = options
            dumpOptions.database = dbName
            var socketPath: String?
            var supportsGTIDOption = true
            var skippedViews: [String] = []

            while true {
                var args = Self.buildMySQLDumpArguments(config: config, options: dumpOptions, socketPath: socketPath)
                if !supportsGTIDOption {
                    args.removeAll { $0 == Self.mysqlGTIDOption }
                }
                if options.tables.isEmpty {
                    args.insert(contentsOf: skippedViews.map { "--ignore-table=\(dbName).\($0)" }, at: 0)
                }
                let result = try await runExportPipeline(
                    executable: dumpPath,
                    arguments: args,
                    environment: env,
                    outputPath: temporaryURL.path,
                    compressWithGzip: options.format == .sqlGzip
                )

                let cleaned = cleanMySQLWarnings(result.stderrText)
                if result.exitCode == 0 {
                    if !cleaned.isEmpty {
                        warnings.append(cleaned)
                    }
                    break
                }

                if supportsGTIDOption,
                   cleaned.contains("unknown variable 'set-gtid-purged=OFF'")
                    || cleaned.contains("unknown option '--set-gtid-purged=OFF'") {
                    supportsGTIDOption = false
                    continue
                }
                if socketPath == nil,
                   MySQLClient.shouldFallbackToSocket(stderr: cleaned),
                   let socket = config.socketPath,
                   !socket.isEmpty,
                   FileManager.default.fileExists(atPath: socket),
                   (config.host == "127.0.0.1" || config.host == "localhost") {
                    socketPath = socket
                    continue
                }
                if let view = Self.invalidMySQLDumpView(in: cleaned, database: dbName),
                   !skippedViews.contains(view),
                   (options.tables.isEmpty || (dumpOptions.tables.contains(view) && dumpOptions.tables.contains { $0 != view })) {
                    skippedViews.append(view)
                    dumpOptions.tables.removeAll { $0 == view }
                    warnings.append("Skipped invalid or inaccessible view \(dbName).\(view) (MySQL error 1356).")
                    continue
                }

                throw DatabaseClientError.queryFailed(cleaned.isEmpty ? "mysqldump failed (exit \(result.exitCode))." : cleaned)
            }

            guard rename(temporaryURL.path, outPath) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }

        case .postgresql:
            guard let pgDumpPath = DatabaseClientLocator.findPgDumpBinary(
                preferredBinDirectory: config.clientBinDirectory,
                paths: paths
            ) else {
                throw DatabaseClientError.binaryNotFound(.postgresql, "Install PostgreSQL via Herdy Services or `brew install libpq`.")
            }

            var env: [String: String] = ["PGCONNECT_TIMEOUT": "6"]
            if !config.password.isEmpty {
                env["PGPASSWORD"] = config.password
            }

            let args = Self.buildPgDumpArguments(config: config, options: options)
            let result: StreamingRunResult
            if options.format == .pgCustom {
                result = try await runDirectProcess(
                    executable: pgDumpPath,
                    arguments: args,
                    environment: env
                )
            } else {
                result = try await runExportPipeline(
                    executable: pgDumpPath,
                    arguments: args,
                    environment: env,
                    outputPath: outPath,
                    compressWithGzip: options.format == .sqlGzip
                )
            }

            if result.exitCode != 0 {
                cleanupFailedExportFile(at: outPath)
                let msg = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                throw DatabaseClientError.queryFailed(msg.isEmpty ? "pg_dump failed (exit \(result.exitCode))." : msg)
            }
            let warn = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !warn.isEmpty {
                warnings.append(warn)
            }

        case .redis:
            throw DatabaseClientError.unsupportedOperation("Database export is not supported for Redis.")
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

        return DatabaseTransferResult(
            filePath: outPath,
            bytesTransferred: bytes,
            durationMs: elapsedMs,
            warnings: warnings,
            summary: "Exported \(dbName) (\(sizeStr)) in \(String(format: "%.0f", elapsedMs)) ms"
        )
    }

    public func importDatabase(
        _ config: DatabaseConnectionConfig,
        options: DatabaseImportOptions
    ) async throws -> DatabaseTransferResult {
        guard config.engine.isRelational else {
            throw DatabaseClientError.unsupportedOperation("Database import is only supported for MySQL and PostgreSQL.")
        }
        let config = try await resolveConfig(config)
        let dbName = options.database.trimmingCharacters(in: .whitespacesAndNewlines)
        let inPath = options.inputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dbName.isEmpty else {
            throw DatabaseClientError.queryFailed("Please specify a target database name.")
        }
        guard !inPath.isEmpty, FileManager.default.fileExists(atPath: inPath) else {
            throw DatabaseClientError.queryFailed("Import file does not exist: \(inPath)")
        }

        let detectedFormat = Self.detectImportFormat(atPath: inPath)
        let start = CFAbsoluteTimeGetCurrent()
        var warnings: [String] = []

        let convertMariaDBDump = config.engine == .mysql && options.convertMariaDBDump
        if options.createDatabaseIfMissing && config.engine != .mysql {
            try await ensureDatabaseExists(config: config, database: dbName)
        }

        switch config.engine {
        case .mysql:
            guard detectedFormat != .pgCustomArchive else {
                throw DatabaseClientError.unsupportedOperation("PostgreSQL custom archive (.dump) cannot be imported into MySQL.")
            }
            guard let mysqlPath = DatabaseClientLocator.findMySQLBinary(
                preferredBinDirectory: config.clientBinDirectory,
                paths: paths
            ) else {
                throw DatabaseClientError.binaryNotFound(.mysql, "Install MySQL via Herdy Services or `brew install mysql-client`.")
            }

            var env: [String: String] = [:]
            if !config.password.isEmpty {
                env["MYSQL_PWD"] = config.password
            }

            var importPath = inPath
            var decompress = detectedFormat == .gzipSQL
            var temporaryDirectory: URL?
            defer {
                if let temporaryDirectory {
                    try? FileManager.default.removeItem(at: temporaryDirectory)
                }
            }

            let client = MySQLClient(paths: paths)
            let results = try await client.executeSQL(
                config, database: nil,
                sql: "SHOW COLLATION WHERE Collation IN ('utf8mb4_0900_ai_ci', 'utf8mb4_unicode_ci')"
            )
            let names = results.flatMap(\.rows).compactMap { $0.first?.rawText?.lowercased() }
            let needsCheck = !names.contains("utf8mb4_0900_ai_ci") && names.contains("utf8mb4_unicode_ci")
            var converter: MariaDBDumpReconciler?
            if convertMariaDBDump {
                let version = try await client.testConnection(config)
                if !version.localizedCaseInsensitiveContains("MariaDB") {
                    converter = try MariaDBDumpReconciler(mysqlVersion: version, fix0900: needsCheck)
                }
            }
            if needsCheck || converter != nil {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("herdy-import-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
                temporaryDirectory = directory
                var sourcePath = inPath
                if decompress {
                    sourcePath = directory.appendingPathComponent("source.sql").path
                    let gzip = try await runExportPipeline(
                        executable: "/usr/bin/gzip",
                        arguments: ["-dc", "--", inPath],
                        environment: [:],
                        outputPath: sourcePath,
                        compressWithGzip: false
                    )
                    guard gzip.exitCode == 0 else {
                        throw DatabaseClientError.queryFailed(gzip.stderrText.isEmpty
                            ? "Could not decompress the SQL dump (exit \(gzip.exitCode))."
                            : gzip.stderrText)
                    }
                }
                let reconciler = converter ?? MariaDBDumpReconciler(fix0900: true)
                let requireConfirmation = needsCheck && !options.fixUnsupportedCollation
                let destination = converter == nil && requireConfirmation
                    ? nil : directory.appendingPathComponent("mysql.sql").path
                warnings += try await Task.detached(priority: .userInitiated) { [sourcePath] in
                    try reconciler.reconcile(
                        inputPath: sourcePath, outputPath: destination,
                        requireConfirmation: requireConfirmation
                    )
                }.value
                importPath = destination ?? sourcePath
                decompress = false
            }
            if options.createDatabaseIfMissing {
                try await ensureDatabaseExists(config: config, database: dbName)
            }

            let tcpArgs = Self.buildMySQLImportArguments(config: config, options: options)
            var result = try await runImportPipeline(
                executable: mysqlPath,
                arguments: tcpArgs,
                environment: env,
                inputPath: importPath,
                decompressWithGzip: decompress
            )

            if result.exitCode != 0,
               MySQLClient.shouldFallbackToSocket(stderr: result.stderrText),
               let sock = config.socketPath,
               !sock.isEmpty,
               FileManager.default.fileExists(atPath: sock),
               (config.host == "127.0.0.1" || config.host == "localhost") {
                let sockArgs = Self.buildMySQLImportArguments(config: config, options: options, socketPath: sock)
                result = try await runImportPipeline(
                    executable: mysqlPath,
                    arguments: sockArgs,
                    environment: env,
                    inputPath: importPath,
                    decompressWithGzip: decompress
                )
            }

            if result.exitCode != 0 {
                let cleaned = cleanMySQLWarnings(result.stderrText)
                throw DatabaseClientError.queryFailed(cleaned.isEmpty ? "MySQL import failed (exit \(result.exitCode))." : cleaned)
            }
            let warn = cleanMySQLWarnings(result.stderrText)
            if !warn.isEmpty {
                warnings.append(warn)
            }

        case .postgresql:
            var env: [String: String] = ["PGCONNECT_TIMEOUT": "6"]
            if !config.password.isEmpty {
                env["PGPASSWORD"] = config.password
            }

            let result: StreamingRunResult
            switch detectedFormat {
            case .pgCustomArchive:
                guard let pgRestorePath = DatabaseClientLocator.findPgRestoreBinary(
                    preferredBinDirectory: config.clientBinDirectory,
                    paths: paths
                ) else {
                    throw DatabaseClientError.binaryNotFound(.postgresql, "Install PostgreSQL via Herdy Services or `brew install libpq`.")
                }
                let args = Self.buildPgRestoreArguments(config: config, options: options)
                result = try await runDirectProcess(
                    executable: pgRestorePath,
                    arguments: args,
                    environment: env
                )

            case .plainSQL:
                guard let psqlPath = DatabaseClientLocator.findPsqlBinary(
                    preferredBinDirectory: config.clientBinDirectory,
                    paths: paths
                ) else {
                    throw DatabaseClientError.binaryNotFound(.postgresql, "Install PostgreSQL via Herdy Services or `brew install libpq`.")
                }
                let args = Self.buildPsqlImportArguments(config: config, options: options, useStdin: false)
                result = try await runDirectProcess(
                    executable: psqlPath,
                    arguments: args,
                    environment: env
                )

            case .gzipSQL:
                guard let psqlPath = DatabaseClientLocator.findPsqlBinary(
                    preferredBinDirectory: config.clientBinDirectory,
                    paths: paths
                ) else {
                    throw DatabaseClientError.binaryNotFound(.postgresql, "Install PostgreSQL via Herdy Services or `brew install libpq`.")
                }
                let args = Self.buildPsqlImportArguments(config: config, options: options, useStdin: true)
                result = try await runImportPipeline(
                    executable: psqlPath,
                    arguments: args,
                    environment: env,
                    inputPath: inPath,
                    decompressWithGzip: true
                )
            }

            let stderrTrimmed = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.exitCode != 0 {
                // pg_restore returns exit code 1 for non-fatal warnings when --exit-on-error is disabled
                if detectedFormat == .pgCustomArchive && !options.stopOnError && result.exitCode == 1 {
                    if !stderrTrimmed.isEmpty {
                        warnings.append(stderrTrimmed)
                    }
                } else {
                    throw DatabaseClientError.queryFailed(stderrTrimmed.isEmpty ? "PostgreSQL import failed (exit \(result.exitCode))." : stderrTrimmed)
                }
            } else if !stderrTrimmed.isEmpty {
                warnings.append(stderrTrimmed)
            }

        case .redis:
            throw DatabaseClientError.unsupportedOperation("Database import is not supported for Redis.")
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let attrs = try? FileManager.default.attributesOfItem(atPath: inPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

        return DatabaseTransferResult(
            filePath: inPath,
            bytesTransferred: bytes,
            durationMs: elapsedMs,
            warnings: warnings,
            summary: "Imported \(detectedFormat.displayName) (\(sizeStr)) into \(dbName) in \(String(format: "%.0f", elapsedMs)) ms"
        )
    }

    // MARK: - Helpers

    private func ensureDatabaseExists(config: DatabaseConnectionConfig, database: String) async throws {
        switch config.engine {
        case .mysql:
            let client = MySQLClient(paths: paths)
            let dbs = try await client.listDatabases(config)
            if !dbs.contains(database) {
                try await client.createDatabase(config, name: database)
            }
        case .postgresql:
            let client = PostgreSQLClient(paths: paths)
            let dbs = try await client.listDatabases(config)
            if !dbs.contains(database) {
                try await client.createDatabase(config, name: database)
            }
        case .redis:
            break
        }
    }

    static func invalidMySQLDumpView(in stderr: String, database: String) -> String? {
        let escapedDatabase = NSRegularExpression.escapedPattern(for: database)
        let pattern = #"(?:Couldn't execute '.+': |Got error: 1356: )View '\#(escapedDatabase)\.(.+)' references invalid table\(s\) .+(?: \(1356\)| when using LOCK TABLES)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        for line in stderr.components(separatedBy: .newlines) {
            if let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                return String(line[range])
            }
        }
        return nil
    }

    private func cleanMySQLWarnings(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: "mysql: [Warning] Using a password on the command line interface can be insecure.",
            with: ""
        )
        .replacingOccurrences(
            of: "mysqldump: [Warning] Using a password on the command line interface can be insecure.",
            with: ""
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func cleanupFailedExportFile(at path: String) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if size == 0 {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private struct StreamingRunResult: Sendable {
        let exitCode: Int32
        let stderrText: String
    }

    private func mergedEnvironment(_ extra: [String: String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(basePath)"
        for (k, v) in extra {
            env[k] = v
        }
        return env
    }

    private func runDirectProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]
    ) async throws -> StreamingRunResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = self.mergedEnvironment(environment)

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                var errData = Data()
                let ioGroup = DispatchGroup()
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    _ = outPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                proc.waitUntilExit()
                ioGroup.wait()

                let errText = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: StreamingRunResult(exitCode: proc.terminationStatus, stderrText: errText))
            }
        }
    }

    private func runExportPipeline(
        executable: String,
        arguments: [String],
        environment: [String: String],
        outputPath: String,
        compressWithGzip: Bool
    ) async throws -> StreamingRunResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                FileManager.default.createFile(atPath: outputPath, contents: nil)
                guard let outHandle = FileHandle(forWritingAtPath: outputPath) else {
                    continuation.resume(throwing: DatabaseClientError.queryFailed("Cannot open output file for writing: \(outputPath)"))
                    return
                }

                let env = self.mergedEnvironment(environment)
                let dumpProc = Process()
                dumpProc.executableURL = URL(fileURLWithPath: executable)
                dumpProc.arguments = arguments
                dumpProc.environment = env

                let dumpErrPipe = Pipe()
                dumpProc.standardError = dumpErrPipe

                var gzipProc: Process?
                var gzipErrPipe: Pipe?
                var dumpOutPipe: Pipe?

                if compressWithGzip {
                    let pipe = Pipe()
                    dumpProc.standardOutput = pipe
                    dumpOutPipe = pipe

                    let gz = Process()
                    gz.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
                    gz.arguments = ["-c"]
                    gz.standardInput = pipe
                    gz.standardOutput = outHandle
                    let gzErr = Pipe()
                    gz.standardError = gzErr
                    gzipProc = gz
                    gzipErrPipe = gzErr
                } else {
                    dumpProc.standardOutput = outHandle
                }

                var dumpErrData = Data()
                var gzErrData = Data()
                let ioGroup = DispatchGroup()

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    dumpErrData = dumpErrPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                if let gzipErrPipe {
                    ioGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        gzErrData = gzipErrPipe.fileHandleForReading.readDataToEndOfFile()
                        ioGroup.leave()
                    }
                }

                do {
                    if let gzipProc {
                        try gzipProc.run()
                    }
                    try dumpProc.run()
                    // Close parent-side handles so EOF propagates cleanly across the pipe
                    try? outHandle.close()
                    if let dumpOutPipe {
                        try? dumpOutPipe.fileHandleForWriting.close()
                        try? dumpOutPipe.fileHandleForReading.close()
                    }
                } catch {
                    try? outHandle.close()
                    continuation.resume(throwing: error)
                    return
                }

                dumpProc.waitUntilExit()
                gzipProc?.waitUntilExit()
                ioGroup.wait()

                let dumpErr = String(data: dumpErrData, encoding: .utf8) ?? ""
                let gzErr = String(data: gzErrData, encoding: .utf8) ?? ""
                let combinedErr = [dumpErr, gzErr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")

                let finalCode: Int32
                if dumpProc.terminationStatus != 0 {
                    finalCode = dumpProc.terminationStatus
                } else if let gzipProc, gzipProc.terminationStatus != 0 {
                    finalCode = gzipProc.terminationStatus
                } else {
                    finalCode = 0
                }

                continuation.resume(returning: StreamingRunResult(exitCode: finalCode, stderrText: combinedErr))
            }
        }
    }

    private func runImportPipeline(
        executable: String,
        arguments: [String],
        environment: [String: String],
        inputPath: String,
        decompressWithGzip: Bool
    ) async throws -> StreamingRunResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let env = self.mergedEnvironment(environment)
                let importProc = Process()
                importProc.executableURL = URL(fileURLWithPath: executable)
                importProc.arguments = arguments
                importProc.environment = env

                let importOutPipe = Pipe()
                let importErrPipe = Pipe()
                importProc.standardOutput = importOutPipe
                importProc.standardError = importErrPipe

                var gzipProc: Process?
                var gzipErrPipe: Pipe?
                var pipeBetween: Pipe?
                var inHandle: FileHandle?

                if decompressWithGzip {
                    let pipe = Pipe()
                    pipeBetween = pipe

                    let gz = Process()
                    gz.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
                    gz.arguments = ["-dc", inputPath]
                    gz.standardOutput = pipe
                    let gzErr = Pipe()
                    gz.standardError = gzErr
                    gzipProc = gz
                    gzipErrPipe = gzErr

                    importProc.standardInput = pipe
                } else {
                    guard let fh = FileHandle(forReadingAtPath: inputPath) else {
                        continuation.resume(throwing: DatabaseClientError.queryFailed("Cannot open input file for reading: \(inputPath)"))
                        return
                    }
                    inHandle = fh
                    importProc.standardInput = fh
                }

                var importErrData = Data()
                var gzErrData = Data()
                let ioGroup = DispatchGroup()

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    _ = importOutPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    importErrData = importErrPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                if let gzipErrPipe {
                    ioGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        gzErrData = gzipErrPipe.fileHandleForReading.readDataToEndOfFile()
                        ioGroup.leave()
                    }
                }

                do {
                    if let gzipProc {
                        try gzipProc.run()
                    }
                    try importProc.run()
                    try? inHandle?.close()
                    if let pipeBetween {
                        try? pipeBetween.fileHandleForWriting.close()
                        try? pipeBetween.fileHandleForReading.close()
                    }
                } catch {
                    try? inHandle?.close()
                    continuation.resume(throwing: error)
                    return
                }

                importProc.waitUntilExit()
                gzipProc?.waitUntilExit()
                ioGroup.wait()

                let impErr = String(data: importErrData, encoding: .utf8) ?? ""
                let gzErr = String(data: gzErrData, encoding: .utf8) ?? ""
                let combinedErr = [impErr, gzErr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")

                let finalCode: Int32
                if importProc.terminationStatus != 0 {
                    finalCode = importProc.terminationStatus
                } else if let gzipProc, gzipProc.terminationStatus != 0 {
                    finalCode = gzipProc.terminationStatus
                } else {
                    finalCode = 0
                }

                continuation.resume(returning: StreamingRunResult(exitCode: finalCode, stderrText: combinedErr))
            }
        }
    }
}
