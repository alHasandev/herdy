import Foundation
import XCTest
@testable import HerdyCore

final class HerdyDatabaseTests: XCTestCase {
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
}
