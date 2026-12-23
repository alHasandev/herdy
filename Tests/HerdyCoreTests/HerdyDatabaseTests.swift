import Foundation
import XCTest
@testable import HerdyCore

final class HerdyDatabaseTests: XCTestCase {
    func testMySQLCollationWarningAndTemporaryFix() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("original.sql")
        let output = directory.appendingPathComponent("fixed.sql")
        let dump = """
        CREATE TABLE `inovasi_nilai` (
          `name` varchar(100) COLLATE utf8mb4_0900_ai_ci COMMENT 'COLLATE utf8mb4_0900_ai_ci',
          `id` uuid NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
        INSERT INTO `inovasi_nilai` VALUES ('COLLATE=utf8mb4_0900_ai_ci', 'x');
        """
        try Data(dump.utf8).write(to: source)
        let fixer = MariaDBDumpReconciler(fix0900: true)
        XCTAssertThrowsError(try fixer.reconcile(inputPath: source.path, outputPath: nil)) {
            XCTAssertTrue($0 is UnsupportedImportCollation)
        }
        let warnings = try fixer.reconcile(inputPath: source.path, outputPath: output.path)
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: source), Data(dump.utf8))
        let expected = dump
            .replacingOccurrences(of: "COLLATE utf8mb4_0900_ai_ci COMMENT", with: "COLLATE utf8mb4_unicode_ci COMMENT")
            .replacingOccurrences(of: "COLLATE=utf8mb4_0900_ai_ci;", with: "COLLATE=utf8mb4_unicode_ci;")
        XCTAssertEqual(try Data(contentsOf: output), Data(expected.utf8))
        XCTAssertTrue(try fixer.reconcile(inputPath: output.path, outputPath: nil).isEmpty)
    }

    func testMariaDBDumpReconciliationPreservesInsertedData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("mariadb.sql")
        let output = directory.appendingPathComponent("mysql.sql")
        let dump = #"""
        /*M!999999\- enable the sandbox mode */
        CREATE TABLE `uuid` (
          `id` uuid NOT NULL,
          `previous` UUID DEFAULT NULL,
          `data` longtext COLLATE utf8mb4_uca1400_ai_ci NOT NULL DEFAULT 'it''s valid',
          `meta` json DEFAULT '[]',
          `notes` text NULL DEFAULT NULL COMMENT 'COLLATE utf8mb4_uca1400_ai_ci'
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_uca1400_ai_ci;
        INSERT INTO `uuid` VALUES ('x',NULL,'uuid NOT NULL','[]','COLLATE utf8mb4_uca1400_ai_ci');
        /*!50013 DEFINER=`root`@`localhost` SQL SECURITY DEFINER */
        DELIMITER ;;
        CREATE PROCEDURE `example`()
        BEGIN
        SET @example = 'COLLATE utf8mb4_uca1400_ai_ci';
        END ;;
        DELIMITER ;
        """#
        try dump.write(to: source, atomically: true, encoding: .utf8)

        let modern = try MariaDBDumpReconciler(mysqlVersion: "8.4.6-commercial")
        XCTAssertEqual(try modern.reconcile(inputPath: source.path, outputPath: output.path), [])
        let converted = try String(contentsOf: output, encoding: .utf8)
        XCTAssertFalse(converted.contains("enable the sandbox mode"))
        XCTAssertTrue(converted.contains("char(36) NOT NULL"))
        XCTAssertTrue(converted.contains("char(36) DEFAULT NULL"))
        XCTAssertTrue(converted.contains("longtext COLLATE utf8mb4_0900_ai_ci NOT NULL DEFAULT ('it''s valid')"))
        XCTAssertTrue(converted.contains("json DEFAULT ('[]')"))
        XCTAssertTrue(converted.contains("text NULL COMMENT 'COLLATE utf8mb4_uca1400_ai_ci'"))
        XCTAssertTrue(converted.contains("DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci"))
        XCTAssertTrue(converted.contains("/*!50013 SQL SECURITY DEFINER */"))
        for line in dump.split(separator: "\n") where line.hasPrefix("INSERT") || line.hasPrefix("SET @example") {
            XCTAssertTrue(converted.contains(line))
        }
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), dump)

        let legacy = try MariaDBDumpReconciler(mysqlVersion: "5.7.44")
        let legacyOutput = directory.appendingPathComponent("legacy.sql")
        let warnings = try legacy.reconcile(inputPath: source.path, outputPath: legacyOutput.path)
        let legacySQL = try String(contentsOf: legacyOutput, encoding: .utf8)
        XCTAssertTrue(legacySQL.contains("longtext COLLATE utf8mb4_unicode_520_ci NOT NULL,"))
        XCTAssertTrue(legacySQL.contains("json,"))
        XCTAssertTrue(warnings.first?.contains("Removed 2 literal column defaults") == true)
    }

    func testSQLDialectQuotingAndSelectBuilder() {
        XCTAssertEqual(SQLDialectHelper.quoteIdentifier("users", engine: .mysql), "`users`")
        XCTAssertEqual(SQLDialectHelper.quoteIdentifier("we`ird", engine: .mysql), "`we``ird`")
        XCTAssertEqual(SQLDialectHelper.quoteIdentifier("users", engine: .postgresql), "\"users\"")
        XCTAssertEqual(SQLDialectHelper.quoteIdentifier("we\"ird", engine: .postgresql), "\"we\"\"ird\"")

        let filters = [
            QueryFilterRule(column: "email", op: .ilike, value: "%@example.com"),
            QueryFilterRule(column: "deleted_at", op: .isNull),
            QueryFilterRule(column: "role_id", op: .in, value: "1, 2, 3")
        ]
        let sorts = [QuerySortRule(column: "created_at", ascending: false)]

        let mysqlQuery = SQLDialectHelper.buildSelectQuery(
            table: "users",
            engine: .mysql,
            filters: filters,
            sorts: sorts,
            limit: 50,
            offset: 100
        )
        XCTAssertTrue(mysqlQuery.contains("SELECT * FROM `users`"))
        XCTAssertTrue(mysqlQuery.contains("LOWER(CAST(`email` AS CHAR)) LIKE LOWER('%@example.com')"))
        XCTAssertTrue(mysqlQuery.contains("`deleted_at` IS NULL"))
        XCTAssertTrue(mysqlQuery.contains("`role_id` IN ('1', '2', '3')"))
        XCTAssertTrue(mysqlQuery.contains("ORDER BY `created_at` DESC LIMIT 50 OFFSET 100;"))

        let pgQuery = SQLDialectHelper.buildSelectQuery(
            table: "users",
            schema: "public",
            engine: .postgresql,
            filters: [QueryFilterRule(column: "email", op: .ilike, value: "%@example.com")],
            sorts: sorts,
            limit: 25,
            offset: 0
        )
        XCTAssertTrue(pgQuery.contains("SELECT * FROM \"public\".\"users\""))
        XCTAssertTrue(pgQuery.contains("CAST(\"email\" AS TEXT) ILIKE '%@example.com'"))
    }

    func testSQLMutationsAndCreateTableDDL() {
        let insert = SQLDialectHelper.buildInsertStatement(
            table: "posts",
            engine: .mysql,
            values: ["title": .text("O'Reilly"), "archived_at": .null]
        )
        XCTAssertEqual(insert, "INSERT INTO `posts` (`archived_at`, `title`) VALUES (NULL, 'O''Reilly');")

        let update = SQLDialectHelper.buildUpdateStatement(
            table: "posts",
            schema: "public",
            engine: .postgresql,
            whereColumns: ["id": .text("42"), "deleted_at": .null],
            setValues: ["title": .text("Updated")]
        )
        XCTAssertEqual(update, "UPDATE \"public\".\"posts\" SET \"title\" = 'Updated' WHERE \"deleted_at\" IS NULL AND \"id\" = '42';")

        let ddl = SQLDialectHelper.buildCreateTableDDL(
            table: "items",
            schema: "public",
            engine: .postgresql,
            columns: [
                TableColumnDraft(name: "id", dataType: "BIGINT", length: "", nullable: false, isPrimaryKey: true, isAutoIncrement: true),
                TableColumnDraft(name: "slug", dataType: "VARCHAR", length: "120", nullable: false)
            ]
        )
        XCTAssertTrue(ddl.contains("CREATE TABLE \"public\".\"items\""))
        XCTAssertTrue(ddl.contains("\"id\" BIGSERIAL NOT NULL"))
        XCTAssertTrue(ddl.contains("\"slug\" VARCHAR(120) NOT NULL"))
        XCTAssertTrue(ddl.contains("PRIMARY KEY (\"id\")"))
    }

    func testParseMySQLXMLHandlesNullEmptyMultilineAndMultipleResultSets() throws {
        let xml = """
        <?xml version="1.0"?>
        <resultset statement="SELECT id, name, bio FROM users">
          <row>
            <field name="id">1</field>
            <field name="name"></field>
            <field name="bio" xsi:nil="true" />
          </row>
          <row>
            <field name="id">2</field>
            <field name="name">Alice &amp; Bob</field>
            <field name="bio">Line 1
        Line 2</field>
          </row>
        </resultset>
        <resultset statement="SELECT COUNT(*) AS total FROM users">
          <row>
            <field name="total">2</field>
          </row>
        </resultset>
        """
        let sets = try SQLDialectHelper.parseMySQLXML(Data(xml.utf8))
        XCTAssertEqual(sets.count, 2)
        XCTAssertEqual(sets[0].columns, ["id", "name", "bio"])
        XCTAssertEqual(sets[0].rows[0], [.text("1"), .text(""), .null])
        XCTAssertEqual(sets[0].rows[1], [.text("2"), .text("Alice & Bob"), .text("Line 1\nLine 2")])
        XCTAssertEqual(sets[1].columns, ["total"])
        XCTAssertEqual(sets[1].rows[0], [.text("2")])
    }

    func testParseMySQLXMLHandlesRepeatedXMLDeclarationsAndEmptyResultSets() throws {
        let xml = """
        <?xml version="1.0"?>

        <resultset statement="SELECT COLUMN_NAME, COLUMN_TYPE FROM information_schema.COLUMNS" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <row>
            <field name="COLUMN_NAME">id</field>
            <field name="COLUMN_TYPE">bigint unsigned</field>
          </row>
        </resultset>
        <?xml version="1.0"?>

        <resultset statement="SELECT INDEX_NAME FROM information_schema.STATISTICS" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        </resultset>
        <?xml version="1.0"?>

        <resultset statement="SHOW CREATE TABLE `users`" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <row>
            <field name="Table">users</field>
            <field name="Create Table">CREATE TABLE `users` (`id` bigint unsigned NOT NULL)</field>
            <field name="XmlSnippet">&lt;?xml version=&quot;1.0&quot;?&gt;&lt;tag /&gt;</field>
          </row>
        </resultset>
        """
        let sets = try SQLDialectHelper.parseMySQLXML(Data(xml.utf8))
        XCTAssertEqual(sets.count, 3)
        XCTAssertEqual(sets[0].columns, ["COLUMN_NAME", "COLUMN_TYPE"])
        XCTAssertEqual(sets[0].rows, [[.text("id"), .text("bigint unsigned")]])
        XCTAssertEqual(sets[1].columns, [])
        XCTAssertEqual(sets[1].rows, [])
        XCTAssertEqual(sets[2].columns, ["Table", "Create Table", "XmlSnippet"])
        XCTAssertEqual(
            sets[2].rows[0][2],
            .text("<?xml version=\"1.0\"?><tag />")
        )
    }

    func testParseMySQLXMLSanitizesControlCharsInvalidUTF8AndPreservesDuplicateColumns() throws {
        var payload = Data("<?xml version=\"1.0\"?>\n<resultset statement=\"SELECT u.id, p.id FROM users u JOIN posts p\">\n  <row>\n    <field name=\"id\">10</field>\n    <field name=\"id\">20</field>\n    <field name=\"bin\">\u{0000}\u{0001}\u{000B}\u{001F}ok".utf8)
        payload.append(contentsOf: [0xFF, 0xFE])
        payload.append(Data("</field>\n  </row>\n</resultset>".utf8))

        let sets = try SQLDialectHelper.parseMySQLXML(payload)
        XCTAssertEqual(sets.count, 1)
        XCTAssertEqual(sets[0].columns, ["id", "id", "bin"])
        XCTAssertEqual(sets[0].rows.count, 1)
        XCTAssertEqual(sets[0].rows[0][0], .text("10"))
        XCTAssertEqual(sets[0].rows[0][1], .text("20"))
        XCTAssertEqual(
            sets[0].rows[0][2],
            .text("\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}ok\u{FFFD}\u{FFFD}")
        )
    }

    func testParsePostgreSQLCSVHandlesQuotedNewlinesQuotesAndNullSentinel() {
        let csv = #"""
        id,name,bio,note
        1,"Alice ""A""",__HERDY_SQL_NULL__,""
        2,"Bob, Jr.","Multi
        line",ok
        """#
        let parsed = SQLDialectHelper.parsePostgreSQLCSV(csv, nullSentinel: "__HERDY_SQL_NULL__")
        XCTAssertEqual(parsed.columns, ["id", "name", "bio", "note"])
        XCTAssertEqual(parsed.rows.count, 2)
        XCTAssertEqual(parsed.rows[0], [.text("1"), .text("Alice \"A\""), .null, .text("")])
        XCTAssertEqual(parsed.rows[1], [.text("2"), .text("Bob, Jr."), .text("Multi\nline"), .text("ok")])
    }

    func testSplitSQLStatementsAndFormat() {
        let sql = """
        -- comment with ; semicolon
        SELECT 'a;b' AS literal;
        /* block ; comment */
        UPDATE users SET name = "x;y" WHERE id = 1;
        """
        let parts = SQLDialectHelper.splitSQLStatements(sql)
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts[0].contains("SELECT 'a;b'"))
        XCTAssertTrue(parts[1].contains("UPDATE users"))

        let formatted = SQLDialectHelper.formatSQL("select id, name from users where active = 1 order by id desc limit 10")
        XCTAssertTrue(formatted.contains("SELECT id, name\nFROM users\nWHERE active = 1\nORDER BY id DESC\nLIMIT 10"))
    }

    func testRESPCodecEncodeAndDecode() {
        let cmd = RESPCodec.encodeCommand(["SET", "greeting", "hello world"])
        XCTAssertEqual(String(data: cmd, encoding: .utf8), "*3\r\n$3\r\nSET\r\n$8\r\ngreeting\r\n$11\r\nhello world\r\n")

        let buf = Data("+OK\r\n:42\r\n$-1\r\n*2\r\n$3\r\nfoo\r\n$3\r\nbar\r\n_\r\n".utf8)
        var cursor = buf

        let r1 = RESPCodec.decode(from: cursor)
        XCTAssertEqual(r1?.value, .simpleString("OK"))
        cursor.removeFirst(r1!.consumedBytes)

        let r2 = RESPCodec.decode(from: cursor)
        XCTAssertEqual(r2?.value, .integer(42))
        cursor.removeFirst(r2!.consumedBytes)

        let r3 = RESPCodec.decode(from: cursor)
        XCTAssertEqual(r3?.value, .bulkString(nil))
        cursor.removeFirst(r3!.consumedBytes)

        let r4 = RESPCodec.decode(from: cursor)
        XCTAssertEqual(r4?.value, .array([.bulkString(Data("foo".utf8)), .bulkString(Data("bar".utf8))]))
        cursor.removeFirst(r4!.consumedBytes)

        let r5 = RESPCodec.decode(from: cursor)
        XCTAssertEqual(r5?.value, .null)

        XCTAssertNil(RESPCodec.decode(from: Data("$5\r\nhel".utf8)))
    }

    func testRedisCacheQueueAnalyzerTreeAndLaravelJobParsing() {
        let keys = [
            RedisKeySummary(key: "laravel_cache:users:1", type: .string, ttlSeconds: 300, sizeOrLength: 120),
            RedisKeySummary(key: "laravel_cache:users:2", type: .string, ttlSeconds: 120, sizeOrLength: 90),
            RedisKeySummary(key: "queues:default", type: .list, ttlSeconds: -1, sizeOrLength: 3),
            RedisKeySummary(key: "queues:default:delayed", type: .zset, ttlSeconds: -1, sizeOrLength: 1),
            RedisKeySummary(key: "queues:emails:reserved", type: .zset, ttlSeconds: -1, sizeOrLength: 1),
            RedisKeySummary(key: "standalone", type: .string, ttlSeconds: -1, sizeOrLength: 5)
        ]

        let tree = RedisCacheQueueAnalyzer.buildNamespaceTree(keys: keys)
        XCTAssertTrue(tree.contains(where: { $0.name == "laravel_cache" && $0.totalKeyCount == 2 }))
        XCTAssertTrue(tree.contains(where: { $0.name == "(root keys)" && $0.totalKeyCount == 1 }))

        let queues = RedisCacheQueueAnalyzer.discoverQueues(from: keys)
        XCTAssertEqual(queues.map(\.name), ["default", "emails"])
        XCTAssertEqual(queues.map(\.baseKey), ["queues:default", "queues:emails"])

        let payload = #"""
        {"uuid":"abc-123","displayName":"App\\Jobs\\SendWelcomeEmail","job":"Illuminate\\Queue\\CallQueuedHandler@call","maxTries":3,"timeout":60,"attempts":1}
        """#
        let job = RedisCacheQueueAnalyzer.parseLaravelJob(rawPayload: payload, bucket: .delayed, indexOrScore: "1735689600")
        XCTAssertEqual(job.displayName, "App\\Jobs\\SendWelcomeEmail")
        XCTAssertEqual(job.uuid, "abc-123")
        XCTAssertEqual(job.attempts, 1)
        XCTAssertEqual(job.maxTries, 3)
        XCTAssertEqual(job.timeout, 60)
        XCTAssertNotNil(job.availableAt)

        let formattedPHP = RedisCacheQueueAnalyzer.formatReadablePayload("s:5:\"hello\";")
        XCTAssertEqual(formattedPHP.formatLabel, "PHP Serialized")
        XCTAssertEqual(formattedPHP.formatted, "string(5): \"hello\"")
    }

    func testHerdyConfigBackwardCompatAndManagedServiceMapping() throws {
        let legacyJSON = """
        {
          "tld": "test",
          "parkedPaths": ["/tmp"],
          "httpPort": 80,
          "httpsPort": 443
        }
        """
        let decoded = try JSONDecoder().decode(HerdyConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.databaseConnections.isEmpty)

        let services = [
            ManagedServiceInstance(id: "mysql-3306", type: .mysql, name: "MySQL 8", port: 3306, settings: ["dbUser": "root", "dbPassword": "secret", "dbName": "app"]),
            ManagedServiceInstance(id: "postgresql-5432", type: .postgresql, name: "PostgreSQL 16", port: 5432, settings: ["dbUser": "postgres", "dbName": "app_pg"]),
            ManagedServiceInstance(id: "redis-6379", type: .redis, name: "Redis 7", port: 6379),
            ManagedServiceInstance(id: "minio-9000", type: .minio, name: "MinIO", port: 9000)
        ]
        let custom = [
            DatabaseConnectionConfig(id: "custom-1", name: "Prod Replica", engine: .postgresql, host: "10.0.0.5", port: 5432, username: "readonly")
        ]

        let merged = HerdyDatabaseManager.mergedConnections(
            managedServices: services,
            customConnections: custom
        )
        XCTAssertEqual(merged.managed.count, 3)
        XCTAssertEqual(merged.managed.map(\.engine), [.mysql, .postgresql, .redis])
        XCTAssertEqual(merged.managed[0].password, "secret")
        XCTAssertEqual(merged.managed[0].defaultDatabase, "app")
        XCTAssertTrue(merged.managed[0].isManagedByHerdy)
        XCTAssertFalse(merged.custom[0].isManagedByHerdy)
    }

    func testMySQLClientTCPArgumentsAndSocketFallbackRules() {
        let localhostConfig = DatabaseConnectionConfig(
            name: "Local MySQL",
            engine: .mysql,
            host: "localhost",
            port: 3307,
            username: "",
            defaultDatabase: "app_db"
        )
        let tcpArgs = MySQLClient.buildTCPArguments(for: localhostConfig, database: "app_db")
        XCTAssertTrue(tcpArgs.contains("--protocol=tcp"))
        XCTAssertEqual(tcpArgs, [
            "--xml",
            "--default-character-set=utf8mb4",
            "--connect-timeout=6",
            "--protocol=tcp",
            "-h", "localhost",
            "-P", "3307",
            "-u", "root",
            "app_db"
        ])

        let blankHostConfig = DatabaseConnectionConfig(name: "Blank Host", engine: .mysql, host: "  ", port: 3306, username: "dev")
        let blankArgs = MySQLClient.buildTCPArguments(for: blankHostConfig, database: nil)
        XCTAssertTrue(blankArgs.contains("--protocol=tcp"))
        XCTAssertTrue(blankArgs.contains("127.0.0.1"))
        XCTAssertTrue(blankArgs.contains("dev"))

        let sockArgs = MySQLClient.buildSocketArguments(for: localhostConfig, socketPath: "/tmp/herdy.sock", database: nil)
        XCTAssertFalse(sockArgs.contains("--protocol=tcp"))
        XCTAssertTrue(sockArgs.contains("-S"))
        XCTAssertTrue(sockArgs.contains("/tmp/herdy.sock"))

        XCTAssertTrue(MySQLClient.shouldFallbackToSocket(stderr: "ERROR 2002 (HY000): Can't connect to MySQL server on '127.0.0.1:3306' (61)"))
        XCTAssertTrue(MySQLClient.shouldFallbackToSocket(stderr: "Connection refused"))
        XCTAssertFalse(MySQLClient.shouldFallbackToSocket(stderr: "ERROR 1045 (28000): Access denied for user 'root'@'127.0.0.1' (using password: NO)"))
        XCTAssertFalse(MySQLClient.shouldFallbackToSocket(stderr: "ERROR 1064 (42000): You have an error in your SQL syntax"))
    }

    func testCustomDataDirectoryDiscoveryResolutionAndBackwardsCompat() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("herdy-db-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Legacy ManagedServiceInstance without customDataDirectory
        let legacySvcJSON = """
        {
          "id": "mysql-3306",
          "type": "mysql",
          "name": "MySQL",
          "port": 3306,
          "autoStart": false,
          "settings": {}
        }
        """
        let legacySvc = try JSONDecoder().decode(ManagedServiceInstance.self, from: Data(legacySvcJSON.utf8))
        XCTAssertNil(legacySvc.customDataDirectory)
        XCTAssertFalse(legacySvc.usesCustomDataDirectory)

        // Default PG database is postgres
        XCTAssertEqual(ServiceCatalog.defaultSettings(for: .postgresql, instanceID: "pg-5432")["dbName"], "postgres")

        let paths = HerdyPaths(rootDir: tempRoot.appendingPathComponent("herdy-home", isDirectory: true))
        let isolated = ServiceCatalog.makeInstance(type: .mysql, port: 3306)
        XCTAssertEqual(
            ServiceCatalog.resolveDataDirectory(for: isolated, paths: paths),
            paths.serviceDataDir(for: isolated.id).path
        )

        let customInstance = ServiceCatalog.makeInstance(
            type: .mysql,
            port: 3306,
            customDataDirectory: "/opt/homebrew/var/mysql/../mysql",
            settingsOverrides: ["dbUser": "dev", "dbPassword": "secret"]
        )
        XCTAssertTrue(customInstance.usesCustomDataDirectory)
        XCTAssertEqual(ServiceCatalog.resolveDataDirectory(for: customInstance, paths: paths), "/opt/homebrew/var/mysql")
        XCTAssertEqual(customInstance.settings["dbUser"], "dev")
        XCTAssertEqual(customInstance.settings["dbPassword"], "secret")

        // Round-trip persistence
        let encoded = try JSONEncoder().encode(customInstance)
        let roundTripped = try JSONDecoder().decode(ManagedServiceInstance.self, from: encoded)
        XCTAssertEqual(roundTripped.customDataDirectory, customInstance.customDataDirectory)

        // Discovery of initialized vs empty directories
        let varRoot = tempRoot.appendingPathComponent("homebrew-var", isDirectory: true)
        let mysqlDir = varRoot.appendingPathComponent("mysql", isDirectory: true)
        let emptyMySQLDir = varRoot.appendingPathComponent("mysql@8.0", isDirectory: true)
        let pg16Dir = varRoot.appendingPathComponent("postgresql@16", isDirectory: true)
        try FileManager.default.createDirectory(at: mysqlDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyMySQLDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pg16Dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: mysqlDir.appendingPathComponent("mysql.ibd").path, contents: Data())
        try "16\n".write(to: pg16Dir.appendingPathComponent("PG_VERSION"), atomically: true, encoding: .utf8)

        XCTAssertTrue(ServiceCatalog.isDataDirectoryInitialized(type: .mysql, path: mysqlDir.path))
        XCTAssertFalse(ServiceCatalog.isDataDirectoryInitialized(type: .mysql, path: emptyMySQLDir.path))
        XCTAssertTrue(ServiceCatalog.isDataDirectoryInitialized(type: .postgresql, path: pg16Dir.path))

        let foundMySQL = ServiceCatalog.discoverExistingDataDirectories(for: .mysql, varRoots: [varRoot.path], homeDir: tempRoot.path)
        XCTAssertTrue(foundMySQL.contains(where: { $0.path == mysqlDir.standardizedFileURL.path && $0.source == "Homebrew" }))
        XCTAssertFalse(foundMySQL.contains(where: { $0.path == emptyMySQLDir.standardizedFileURL.path }))

        let foundPG = ServiceCatalog.discoverExistingDataDirectories(for: .postgresql, varRoots: [varRoot.path], homeDir: tempRoot.path)
        let pgMatch = foundPG.first(where: { $0.path == pg16Dir.standardizedFileURL.path })
        XCTAssertNotNil(pgMatch)
        XCTAssertEqual(pgMatch?.versionHint, "16")
    }

    func testLocalDatabaseDetectorParsingAndClassification() {
        let lsofFixture = """
        p101
        cmysqld
        n127.0.0.1:3306
        n[::1]:33060
        p202
        cpostgres
        n*:5432
        p303
        credis-server
        n127.0.0.1:6379
        p404
        ccaddy
        n*:80
        """
        let sockets = LocalDatabaseDetector.parseListeningSockets(from: lsofFixture)
        XCTAssertEqual(sockets.count, 5)
        XCTAssertEqual(sockets[0], ListeningSocketEntry(pid: 101, processName: "mysqld", host: "127.0.0.1", port: 3306))
        XCTAssertEqual(sockets[2], ListeningSocketEntry(pid: 202, processName: "postgres", host: "127.0.0.1", port: 5432))

        XCTAssertEqual(LocalDatabaseDetector.classifyEngine(processName: "mysqld", port: 3306), .mysql)
        XCTAssertNil(LocalDatabaseDetector.classifyEngine(processName: "mysqld", port: 33060))
        XCTAssertEqual(LocalDatabaseDetector.classifyEngine(processName: "postgres", port: 5432), .postgresql)
        XCTAssertEqual(LocalDatabaseDetector.classifyEngine(processName: "redis-server", port: 6379), .redis)
        XCTAssertEqual(LocalDatabaseDetector.classifyEngine(processName: "com.docker.backend", port: 5432), .postgresql)
        XCTAssertNil(LocalDatabaseDetector.classifyEngine(processName: "caddy", port: 80))

        let psFixture = """
          101 /opt/homebrew/opt/mysql/bin/mysqld --datadir=/opt/homebrew/var/mysql --socket=/tmp/mysql.sock
          202 /Applications/Postgres.app/Contents/Versions/16/bin/postgres -D "/Users/dev/Library/Application Support/Postgres/var-16"
        """
        let psMap = LocalDatabaseDetector.parsePSOutput(psFixture)
        XCTAssertEqual(psMap[101], "/opt/homebrew/opt/mysql/bin/mysqld --datadir=/opt/homebrew/var/mysql --socket=/tmp/mysql.sock")
        XCTAssertTrue(psMap[202]?.contains("Postgres.app") == true)

        let paths = HerdyPaths(rootDir: URL(fileURLWithPath: "/tmp/herdy-test-root"))
        let brewInfo = LocalDatabaseDetector.inspectCommandLine(
            psMap[101]!,
            processName: "mysqld",
            engine: .mysql,
            pid: 101,
            paths: paths
        )
        XCTAssertEqual(brewInfo.source, "Homebrew")
        XCTAssertEqual(brewInfo.dataDirectory, "/opt/homebrew/var/mysql")
        XCTAssertEqual(brewInfo.socketPath, "/tmp/mysql.sock")
        XCTAssertFalse(brewInfo.isManagedByHerdy)

        let pgAppInfo = LocalDatabaseDetector.inspectCommandLine(
            psMap[202]!,
            processName: "postgres",
            engine: .postgresql,
            pid: 202,
            paths: paths
        )
        XCTAssertEqual(pgAppInfo.source, "Postgres.app")
        XCTAssertEqual(pgAppInfo.dataDirectory, "/Users/dev/Library/Application Support/Postgres/var-16")
        XCTAssertFalse(pgAppInfo.isManagedByHerdy)

        let herdyInfo = LocalDatabaseDetector.inspectCommandLine(
            "/opt/homebrew/opt/mysql/bin/mysqld --datadir=/tmp/herdy-test-root/services/mysql-3306/data",
            processName: "mysqld",
            engine: .mysql,
            pid: 999,
            managedServices: [ManagedServiceInstance(id: "mysql-3306", type: .mysql, name: "MySQL", port: 3306)],
            managedServiceStates: ["mysql-3306": .running(pid: 999)],
            paths: paths
        )
        XCTAssertEqual(herdyInfo.source, "Herdy Managed")
        XCTAssertTrue(herdyInfo.isManagedByHerdy)
        XCTAssertEqual(herdyInfo.managedServiceID, "mysql-3306")

        let detected = DetectedLocalDatabaseService(
            engine: .mysql,
            processName: "mysqld",
            pid: 101,
            host: "127.0.0.1",
            port: 3306,
            source: "Homebrew",
            dataDirectory: "/opt/homebrew/var/mysql"
        )
        let cfg = detected.toConnectionConfig()
        XCTAssertEqual(cfg.host, "127.0.0.1")
        XCTAssertEqual(cfg.port, 3306)
        XCTAssertEqual(cfg.username, "root")
        XCTAssertNil(cfg.socketPath)
        XCTAssertFalse(cfg.isManagedByHerdy)
    }

    func testMySQLDumpRecognizesInvalidViewsForTheExportedDatabase() {
        let invalidView = "View 'app.dev.geo.stats' references invalid table(s) or column(s) or function(s) or definer/invoker of view lack rights to use them"
        let fieldError = "mysqldump: Couldn't execute 'SHOW FIELDS FROM `geo.stats`': \(invalidView) (1356)"
        let lockError = "mysqldump: Got error: 1356: \(invalidView) when using LOCK TABLES"

        XCTAssertEqual(DatabaseDumpManager.invalidMySQLDumpView(in: "Warning: example\n\(fieldError)", database: "app.dev"), "geo.stats")
        XCTAssertEqual(DatabaseDumpManager.invalidMySQLDumpView(in: lockError, database: "app.dev"), "geo.stats")
        XCTAssertNil(DatabaseDumpManager.invalidMySQLDumpView(in: fieldError, database: "appXdev"))
        XCTAssertNil(DatabaseDumpManager.invalidMySQLDumpView(in: fieldError.replacingOccurrences(of: "(1356)", with: "(1142)"), database: "app.dev"))
    }

    func testDatabaseDumpArgumentBuildersAndFormatDetection() throws {
        let mysqlConfig = DatabaseConnectionConfig(
            name: "Local MySQL",
            engine: .mysql,
            host: "localhost",
            port: 3306,
            username: "root",
            defaultDatabase: "app"
        )
        let mysqlExportOpts = DatabaseExportOptions(
            database: "app",
            tables: ["users", "posts"],
            mode: .structureOnly,
            format: .sql,
            includeDropStatements: true,
            singleTransaction: true,
            includeRoutinesAndTriggers: true,
            outputPath: "/tmp/app.sql"
        )
        let mysqlDumpTCP = DatabaseDumpManager.buildMySQLDumpArguments(config: mysqlConfig, options: mysqlExportOpts)
        XCTAssertEqual(mysqlDumpTCP, [
            "--protocol=tcp",
            "-h", "localhost",
            "-P", "3306",
            "-u", "root",
            "--default-character-set=utf8mb4",
            "--hex-blob",
            "--set-gtid-purged=OFF",
            "--no-data",
            "--add-drop-table",
            "--routines",
            "--triggers",
            "app",
            "users",
            "posts"
        ])

        let mysqlDataOnlyOpts = DatabaseExportOptions(
            database: "app",
            mode: .dataOnly,
            format: .sqlGzip,
            includeDropStatements: false,
            singleTransaction: true,
            includeRoutinesAndTriggers: true,
            outputPath: "/tmp/app.sql.gz"
        )
        let mysqlDumpSock = DatabaseDumpManager.buildMySQLDumpArguments(
            config: mysqlConfig,
            options: mysqlDataOnlyOpts,
            socketPath: "/tmp/mysql.sock"
        )
        XCTAssertTrue(mysqlDumpSock.contains("-S"))
        XCTAssertTrue(mysqlDumpSock.contains("/tmp/mysql.sock"))
        XCTAssertTrue(mysqlDumpSock.contains("--single-transaction"))
        XCTAssertTrue(mysqlDumpSock.contains("--no-create-info"))
        XCTAssertTrue(mysqlDumpSock.contains("--set-gtid-purged=OFF"))
        XCTAssertFalse(mysqlDumpSock.contains("--add-drop-table"))
        XCTAssertFalse(mysqlDumpSock.contains("--routines"))

        let pgConfig = DatabaseConnectionConfig(
            name: "Local PG",
            engine: .postgresql,
            host: "127.0.0.1",
            port: 5432,
            username: "postgres",
            defaultDatabase: "herdy"
        )
        let pgPlainOpts = DatabaseExportOptions(
            database: "herdy",
            schema: "public",
            tables: ["orders"],
            mode: .structureAndData,
            format: .sql,
            includeDropStatements: true,
            noOwnerAndPrivileges: true,
            outputPath: "/tmp/herdy.sql"
        )
        XCTAssertEqual(DatabaseDumpManager.buildPgDumpArguments(config: pgConfig, options: pgPlainOpts), [
            "-h", "127.0.0.1",
            "-p", "5432",
            "-U", "postgres",
            "-d", "herdy",
            "-Fp",
            "--clean",
            "--if-exists",
            "--no-owner",
            "--no-privileges",
            "-t", "public.orders"
        ])

        let pgCustomOpts = DatabaseExportOptions(
            database: "herdy",
            schema: "analytics",
            tables: [],
            mode: .structureAndData,
            format: .pgCustom,
            includeDropStatements: true,
            noOwnerAndPrivileges: true,
            outputPath: "/tmp/herdy.dump"
        )
        XCTAssertEqual(DatabaseDumpManager.buildPgDumpArguments(config: pgConfig, options: pgCustomOpts), [
            "-h", "127.0.0.1",
            "-p", "5432",
            "-U", "postgres",
            "-d", "herdy",
            "-Fc",
            "--no-owner",
            "--no-privileges",
            "-n", "analytics",
            "-f", "/tmp/herdy.dump"
        ])

        // Import argument builders
        let mysqlImportOpts = DatabaseImportOptions(
            database: "app",
            inputPath: "/tmp/app.sql",
            stopOnError: false,
            disableForeignKeyChecks: true
        )
        XCTAssertEqual(DatabaseDumpManager.buildMySQLImportArguments(config: mysqlConfig, options: mysqlImportOpts), [
            "--protocol=tcp",
            "-h", "localhost",
            "-P", "3306",
            "-u", "root",
            "--default-character-set=utf8mb4",
            "--force",
            "--init-command=SET SESSION FOREIGN_KEY_CHECKS=0;",
            "app"
        ])

        let pgImportOpts = DatabaseImportOptions(
            database: "herdy",
            inputPath: "/tmp/herdy.dump",
            stopOnError: true,
            cleanBeforeRestore: true
        )
        XCTAssertEqual(DatabaseDumpManager.buildPsqlImportArguments(config: pgConfig, options: pgImportOpts, useStdin: false), [
            "-X",
            "--no-psqlrc",
            "-v", "ON_ERROR_STOP=1",
            "-h", "127.0.0.1",
            "-p", "5432",
            "-U", "postgres",
            "-d", "herdy",
            "-f", "/tmp/herdy.dump"
        ])
        XCTAssertEqual(DatabaseDumpManager.buildPgRestoreArguments(config: pgConfig, options: pgImportOpts), [
            "-h", "127.0.0.1",
            "-p", "5432",
            "-U", "postgres",
            "-d", "herdy",
            "--no-owner",
            "--no-privileges",
            "--clean",
            "--if-exists",
            "--exit-on-error",
            "/tmp/herdy.dump"
        ])

        // Filename & extension helpers
        XCTAssertEqual(
            DatabaseDumpManager.replaceFileExtension(in: "/tmp/backup.sql.gz", with: .pgCustom),
            "/tmp/backup.dump"
        )
        XCTAssertEqual(
            DatabaseDumpManager.replaceFileExtension(in: "/tmp/backup.dump", with: .sqlGzip),
            "/tmp/backup.sql.gz"
        )
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let suggested = DatabaseDumpManager.suggestedExportFilename(
            database: "my app/db",
            tables: ["users"],
            format: .sqlGzip,
            date: fixedDate
        )
        XCTAssertTrue(suggested.hasPrefix("my-app-db-users_"))
        XCTAssertTrue(suggested.hasSuffix(".sql.gz"))

        // Magic-byte format detection
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("herdy-dump-fmt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pgDumpFile = tempRoot.appendingPathComponent("archive.bin")
        try Data([0x50, 0x47, 0x44, 0x4D, 0x50, 0x01, 0x0E]).write(to: pgDumpFile)
        XCTAssertEqual(DatabaseDumpManager.detectImportFormat(atPath: pgDumpFile.path), .pgCustomArchive)

        let gzFile = tempRoot.appendingPathComponent("dump.sql.gz")
        try Data([0x1F, 0x8B, 0x08, 0x00]).write(to: gzFile)
        XCTAssertEqual(DatabaseDumpManager.detectImportFormat(atPath: gzFile.path), .gzipSQL)

        let sqlFile = tempRoot.appendingPathComponent("plain.dump")
        try Data("CREATE TABLE users (id INT);".utf8).write(to: sqlFile)
        XCTAssertEqual(DatabaseDumpManager.detectImportFormat(atPath: sqlFile.path), .plainSQL)
    }

    func testDetectedDatabaseMatchingAndClientOnlyCatalogHelpers() {
        XCTAssertEqual(DatabaseEngine.mysql.serviceCategory, .database)
        XCTAssertEqual(DatabaseEngine.postgresql.serviceCategory, .database)
        XCTAssertEqual(DatabaseEngine.redis.serviceCategory, .cacheQueue)

        let detectedMySQL = DetectedLocalDatabaseService(
            engine: .mysql,
            processName: "mysqld",
            pid: 1015,
            host: "127.0.0.1",
            port: 3306,
            source: "Homebrew",
            dataDirectory: "/opt/homebrew/var/mysql"
        )

        let savedLocalhost = DatabaseConnectionConfig(
            id: "saved-mysql",
            name: "MySQL Homebrew",
            engine: .mysql,
            host: "localhost",
            port: 3306,
            username: "root",
            password: "secret'pw",
            defaultDatabase: "app_db"
        )
        let savedDifferentPort = DatabaseConnectionConfig(
            id: "saved-mysql-alt",
            name: "MySQL 3307",
            engine: .mysql,
            host: "127.0.0.1",
            port: 3307,
            username: "root"
        )
        let savedRemoteHost = DatabaseConnectionConfig(
            id: "saved-mysql-remote",
            name: "Remote MySQL",
            engine: .mysql,
            host: "10.0.0.5",
            port: 3306,
            username: "root"
        )
        let savedPg = DatabaseConnectionConfig(
            id: "saved-pg",
            name: "Postgres Homebrew",
            engine: .postgresql,
            host: "127.0.0.1",
            port: 5432,
            username: "dev",
            password: "pg'pass",
            defaultDatabase: "herdy"
        )
        let savedRedis = DatabaseConnectionConfig(
            id: "saved-redis",
            name: "Redis Homebrew",
            engine: .redis,
            host: "127.0.0.1",
            port: 6379,
            password: "rpass",
            redisDB: 2
        )

        XCTAssertTrue(detectedMySQL.matchesSavedConnection(savedLocalhost))
        XCTAssertFalse(detectedMySQL.matchesSavedConnection(savedDifferentPort))
        XCTAssertFalse(detectedMySQL.matchesSavedConnection(savedRemoteHost))
        XCTAssertFalse(detectedMySQL.matchesSavedConnection(savedPg))

        XCTAssertTrue(detectedMySQL.isSaved(in: [savedDifferentPort, savedLocalhost]))
        XCTAssertFalse(detectedMySQL.isSaved(in: [savedDifferentPort, savedRemoteHost, savedPg]))

        let mysqlCLI = ServiceCatalog.cliCommand(for: savedLocalhost)
        XCTAssertEqual(
            mysqlCLI,
            "MYSQL_PWD='secret'\\''pw' mysql --protocol=tcp -h 'localhost' -P 3306 -u 'root' 'app_db'"
        )
        XCTAssertEqual(
            ServiceCatalog.envSnippet(for: savedLocalhost),
            """
            DB_CONNECTION=mysql
            DB_HOST=localhost
            DB_PORT=3306
            DB_DATABASE=app_db
            DB_USERNAME=root
            DB_PASSWORD=secret'pw
            """
        )

        XCTAssertEqual(
            ServiceCatalog.cliCommand(for: savedPg),
            "PGPASSWORD='pg'\\''pass' psql -h '127.0.0.1' -p 5432 -U 'dev' -d 'herdy'"
        )
        XCTAssertEqual(
            ServiceCatalog.envSnippet(for: savedPg),
            """
            DB_CONNECTION=pgsql
            DB_HOST=127.0.0.1
            DB_PORT=5432
            DB_DATABASE=herdy
            DB_USERNAME=dev
            DB_PASSWORD=pg'pass
            """
        )

        XCTAssertEqual(
            ServiceCatalog.cliCommand(for: savedRedis),
            "REDISCLI_AUTH='rpass' redis-cli -h '127.0.0.1' -p 6379 -n 2"
        )
        XCTAssertEqual(
            ServiceCatalog.envSnippet(for: savedRedis),
            """
            REDIS_CLIENT=phpredis
            REDIS_HOST=127.0.0.1
            REDIS_PASSWORD=rpass
            REDIS_PORT=6379
            REDIS_DB=2
            CACHE_STORE=redis
            QUEUE_CONNECTION=redis
            """
        )
    }

    func testExtractBinaryDirectoryAndToConnectionConfigPropagatesClientBinDir() {
        XCTAssertEqual(
            LocalDatabaseDetector.extractBinaryDirectory(
                from: "/Users/Shared/DBngin/mysql/8.0.33/bin/mysqld --datadir=/Users/Shared/DBngin/mysql/8.0.33/data --port=3306",
                engine: .mysql
            ),
            "/Users/Shared/DBngin/mysql/8.0.33/bin"
        )
        XCTAssertEqual(
            LocalDatabaseDetector.extractBinaryDirectory(
                from: "/Users/Shared/DBngin/postgresql/16.4/bin/postgres -D /Users/Shared/DBngin/postgresql/16.4/data",
                engine: .postgresql
            ),
            "/Users/Shared/DBngin/postgresql/16.4/bin"
        )
        XCTAssertEqual(
            LocalDatabaseDetector.extractBinaryDirectory(
                from: "/Users/dev/Library/Application Support/Herd/bin/mysqld --datadir=/Users/dev/Library/Application Support/Herd/data",
                engine: .mysql
            ),
            "/Users/dev/Library/Application Support/Herd/bin"
        )
        XCTAssertEqual(
            LocalDatabaseDetector.extractBinaryDirectory(
                from: "\"/Users/dev/Library/Application Support/Herd/bin/mysqld\" --datadir=/tmp/data",
                engine: .mysql
            ),
            "/Users/dev/Library/Application Support/Herd/bin"
        )
        XCTAssertNil(
            LocalDatabaseDetector.extractBinaryDirectory(
                from: "/Applications/Docker.app/Contents/MacOS/com.docker.backend --vm",
                engine: .mysql
            )
        )

        let detected = DetectedLocalDatabaseService(
            engine: .mysql,
            processName: "mysqld",
            pid: 555,
            host: "127.0.0.1",
            port: 3306,
            source: "DBngin",
            dataDirectory: "/Users/Shared/DBngin/mysql/8.0.33/data",
            binaryDirectory: "/Users/Shared/DBngin/mysql/8.0.33/bin"
        )
        let config = detected.toConnectionConfig()
        XCTAssertEqual(config.clientBinDirectory, "/Users/Shared/DBngin/mysql/8.0.33/bin")
    }

    func testDatabaseClientLocatorFindsDBnginPostgresAppAndPreferredBinDirs() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("herdy-client-locator-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        func makeExecutable(at relativePath: String) throws -> String {
            let fileURL = tempRoot.appendingPathComponent(relativePath)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\nexit 0\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
            return fileURL.path
        }

        let dbnginRoot = tempRoot.appendingPathComponent("DBngin").path
        let mysql57 = try makeExecutable(at: "DBngin/mysql/5.7.23/bin/mysql")
        _ = try makeExecutable(at: "DBngin/mysql/8.0.33/bin/mysql")
        let mysql84 = try makeExecutable(at: "DBngin/mysql/8.4.0/bin/mysql")
        let mysqldump84 = try makeExecutable(at: "DBngin/mysql/8.4.0/bin/mysqldump")

        let foundLatestMySQL = DatabaseClientLocator.findMySQLFamilyTool(
            "mysql",
            optRoots: [],
            standardBinDirs: [],
            dbnginRoot: dbnginRoot,
            mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
            mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
            herdRoot: tempRoot.appendingPathComponent("none-herd").path,
            pathEnv: ""
        )
        XCTAssertEqual(foundLatestMySQL, mysql84)

        let foundLatestDump = DatabaseClientLocator.findMySQLFamilyTool(
            "mysqldump",
            optRoots: [],
            standardBinDirs: [],
            dbnginRoot: dbnginRoot,
            mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
            mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
            herdRoot: tempRoot.appendingPathComponent("none-herd").path,
            pathEnv: ""
        )
        XCTAssertEqual(foundLatestDump, mysqldump84)

        // Numeric version ordering: 10.0.0 > 9.0.1
        _ = try makeExecutable(at: "DBngin/mysql/9.0.1/bin/mysql")
        let mysql10 = try makeExecutable(at: "DBngin/mysql/10.0.0/bin/mysql")
        let foundNumericMax = DatabaseClientLocator.findMySQLFamilyTool(
            "mysql",
            optRoots: [],
            standardBinDirs: [],
            dbnginRoot: dbnginRoot,
            mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
            mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
            herdRoot: tempRoot.appendingPathComponent("none-herd").path,
            pathEnv: ""
        )
        XCTAssertEqual(foundNumericMax, mysql10)

        // Respects preferredBinDirectory first, falls back when stale
        let preferred57Dir = (mysql57 as NSString).deletingLastPathComponent
        let foundPreferred = DatabaseClientLocator.findMySQLFamilyTool(
            "mysql",
            preferredBinDirectory: preferred57Dir,
            optRoots: [],
            standardBinDirs: [],
            dbnginRoot: dbnginRoot,
            mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
            mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
            herdRoot: tempRoot.appendingPathComponent("none-herd").path,
            pathEnv: ""
        )
        XCTAssertEqual(foundPreferred, mysql57)

        let foundAfterStalePreferred = DatabaseClientLocator.findMySQLFamilyTool(
            "mysql",
            preferredBinDirectory: tempRoot.appendingPathComponent("stale-bin-dir").path,
            optRoots: [],
            standardBinDirs: [],
            dbnginRoot: dbnginRoot,
            mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
            mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
            herdRoot: tempRoot.appendingPathComponent("none-herd").path,
            pathEnv: ""
        )
        XCTAssertEqual(foundAfterStalePreferred, mysql10)

        // MariaDB fallback aliases when mysql/mysqldump are absent
        let mariaDBRoot = tempRoot.appendingPathComponent("DBnginMaria").path
        let mariaClient = try makeExecutable(at: "DBnginMaria/mariadb/11.4.2/bin/mariadb")
        let mariaDump = try makeExecutable(at: "DBnginMaria/mariadb/11.4.2/bin/mariadb-dump")
        XCTAssertEqual(
            DatabaseClientLocator.findMySQLFamilyTool(
                "mysql",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: mariaDBRoot,
                mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
                mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: ""
            ),
            mariaClient
        )
        XCTAssertEqual(
            DatabaseClientLocator.findMySQLFamilyTool(
                "mysqldump",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: mariaDBRoot,
                mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
                mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: ""
            ),
            mariaDump
        )

        // DBngin PostgreSQL + Postgres.app
        let psql16 = try makeExecutable(at: "DBngin/postgresql/16.4/bin/psql")
        let pgDump16 = try makeExecutable(at: "DBngin/postgresql/16.4/bin/pg_dump")
        let pgRestore16 = try makeExecutable(at: "DBngin/postgresql/16.4/bin/pg_restore")
        _ = try makeExecutable(at: "DBngin/postgresql/15.1/bin/psql")

        XCTAssertEqual(
            DatabaseClientLocator.findPostgreSQLFamilyTool(
                "psql",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: dbnginRoot,
                postgresAppVersionsRoot: tempRoot.appendingPathComponent("none-pgapp").path,
                edbPostgresRoot: tempRoot.appendingPathComponent("none-edb").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: ""
            ),
            psql16
        )
        XCTAssertEqual(
            DatabaseClientLocator.findPostgreSQLFamilyTool(
                "pg_dump",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: dbnginRoot,
                postgresAppVersionsRoot: tempRoot.appendingPathComponent("none-pgapp").path,
                edbPostgresRoot: tempRoot.appendingPathComponent("none-edb").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: ""
            ),
            pgDump16
        )
        XCTAssertEqual(
            DatabaseClientLocator.findPostgreSQLFamilyTool(
                "pg_restore",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: dbnginRoot,
                postgresAppVersionsRoot: tempRoot.appendingPathComponent("none-pgapp").path,
                edbPostgresRoot: tempRoot.appendingPathComponent("none-edb").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: ""
            ),
            pgRestore16
        )

        let pgAppLatest = try makeExecutable(at: "PostgresApp/Versions/latest/bin/psql")
        XCTAssertEqual(
            DatabaseClientLocator.findPostgreSQLFamilyTool(
                "psql",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: tempRoot.appendingPathComponent("none-dbngin").path,
                postgresAppVersionsRoot: tempRoot.appendingPathComponent("PostgresApp/Versions").path,
                edbPostgresRoot: tempRoot.appendingPathComponent("none-edb").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: ""
            ),
            pgAppLatest
        )

        // Running-service bin directory fallback
        let customRunningMySQL = try makeExecutable(at: "CustomRuntime/bin/mysql")
        let customRunningBinDir = (customRunningMySQL as NSString).deletingLastPathComponent
        XCTAssertEqual(
            DatabaseClientLocator.findMySQLFamilyTool(
                "mysql",
                optRoots: [],
                standardBinDirs: [],
                dbnginRoot: tempRoot.appendingPathComponent("none-dbngin").path,
                mysqlInstallerRoot: tempRoot.appendingPathComponent("none-mysql").path,
                mampRoot: tempRoot.appendingPathComponent("none-mamp").path,
                herdRoot: tempRoot.appendingPathComponent("none-herd").path,
                pathEnv: "",
                runningBinDirs: { [customRunningBinDir] }
            ),
            customRunningMySQL
        )
    }

    func testDatabaseConnectionConfigBackwardCompatDecodingWithoutClientBinDir() throws {
        let legacyJSON = """
        {
          "id": "conn-1",
          "name": "DBngin MySQL",
          "engine": "mysql",
          "host": "127.0.0.1",
          "port": 3306,
          "username": "root",
          "password": "",
          "defaultDatabase": "app",
          "redisDB": 0
        }
        """
        let decoded = try JSONDecoder().decode(DatabaseConnectionConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "conn-1")
        XCTAssertEqual(decoded.name, "DBngin MySQL")
        XCTAssertNil(decoded.clientBinDirectory)
    }
}
