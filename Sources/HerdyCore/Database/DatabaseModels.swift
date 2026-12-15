import Foundation

public enum DatabaseEngine: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case mysql
    case postgresql
    case redis

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mysql: return "MySQL"
        case .postgresql: return "PostgreSQL"
        case .redis: return "Redis"
        }
    }

    public var shortName: String {
        switch self {
        case .mysql: return "MySQL"
        case .postgresql: return "PgSQL"
        case .redis: return "Redis"
        }
    }

    public var symbolName: String {
        switch self {
        case .mysql: return "cylinder.split.1x2.fill"
        case .postgresql: return "cylinder.fill"
        case .redis: return "memorychip.fill"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .mysql: return 3306
        case .postgresql: return 5432
        case .redis: return 6379
        }
    }

    public var isRelational: Bool {
        self == .mysql || self == .postgresql
    }

    public var serviceCategory: ManagedServiceCategory {
        switch self {
        case .mysql, .postgresql: return .database
        case .redis: return .cacheQueue
        }
    }
}

public enum SSHAuthMethod: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case agent
    case privateKey
    case password

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .agent: return "SSH Agent / ~/.ssh/config"
        case .privateKey: return "Private Key"
        case .password: return "Password"
        }
    }
}

public struct SSHTunnelConfig: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var host: String
    public var port: Int?
    public var username: String
    public var authMethod: SSHAuthMethod
    public var privateKeyPath: String
    public var jumpHost: String

    public init(
        enabled: Bool = false,
        host: String = "",
        port: Int? = nil,
        username: String = "",
        authMethod: SSHAuthMethod = .agent,
        privateKeyPath: String = "",
        jumpHost: String = ""
    ) {
        self.enabled = enabled
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.privateKeyPath = privateKeyPath
        self.jumpHost = jumpHost
    }

    public var isActive: Bool {
        enabled && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var expandedPrivateKeyPath: String {
        let trimmed = privateKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return NSString(string: trimmed).expandingTildeInPath
    }

    public var summaryLabel: String {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = cleanUser.isEmpty ? "" : "\(cleanUser)@"
        if let port, port != 22 {
            return "\(prefix)\(cleanHost):\(port)"
        }
        return "\(prefix)\(cleanHost)"
    }
}

public struct SSHRuntimeSecrets: Equatable, Sendable {
    public var password: String?
    public var passphrase: String?

    public init(password: String? = nil, passphrase: String? = nil) {
        self.password = password
        self.passphrase = passphrase
    }
}

public struct DatabaseConnectionConfig: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var engine: DatabaseEngine
    public var host: String
    public var port: Int
    public var username: String
    public var password: String
    public var defaultDatabase: String
    public var redisDB: Int
    public var socketPath: String?
    public var clientBinDirectory: String?
    public var managedServiceID: String?
    public var sshTunnel: SSHTunnelConfig?

    public var isManagedByHerdy: Bool {
        managedServiceID != nil
    }

    public var usesSSHTunnel: Bool {
        sshTunnel?.isActive == true
    }

    public func resolvedForTunnel(localPort: Int) -> DatabaseConnectionConfig {
        DatabaseConnectionConfig(
            id: id,
            name: name,
            engine: engine,
            host: "127.0.0.1",
            port: localPort,
            username: username,
            password: password,
            defaultDatabase: defaultDatabase,
            redisDB: redisDB,
            socketPath: nil,
            clientBinDirectory: clientBinDirectory,
            managedServiceID: managedServiceID,
            sshTunnel: nil
        )
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        engine: DatabaseEngine,
        host: String = "127.0.0.1",
        port: Int? = nil,
        username: String = "",
        password: String = "",
        defaultDatabase: String = "",
        redisDB: Int = 0,
        socketPath: String? = nil,
        clientBinDirectory: String? = nil,
        managedServiceID: String? = nil,
        sshTunnel: SSHTunnelConfig? = nil
    ) {
        self.id = id
        self.name = name
        self.engine = engine
        self.host = host
        self.port = port ?? engine.defaultPort
        self.username = username
        self.password = password
        self.defaultDatabase = defaultDatabase
        self.redisDB = redisDB
        self.socketPath = socketPath
        self.clientBinDirectory = clientBinDirectory
        self.managedServiceID = managedServiceID
        self.sshTunnel = sshTunnel
    }
}

// MARK: - Relational Metadata

public enum DatabaseObjectKind: String, Codable, Equatable, Hashable, Sendable {
    case table
    case view
    case sequence

    public var displayName: String {
        switch self {
        case .table: return "Table"
        case .view: return "View"
        case .sequence: return "Sequence"
        }
    }

    public var symbolName: String {
        switch self {
        case .table: return "tablecells"
        case .view: return "eye.square"
        case .sequence: return "number.square"
        }
    }
}

public struct DatabaseObjectSummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String {
        let sc = schema ?? ""
        return "\(kind.rawValue):\(sc):\(name)"
    }
    public let name: String
    public let schema: String?
    public let kind: DatabaseObjectKind
    public let rowCount: Int64?
    public let dataBytes: Int64?
    public let engine: String?
    public let comment: String?

    public init(
        name: String,
        schema: String? = nil,
        kind: DatabaseObjectKind,
        rowCount: Int64? = nil,
        dataBytes: Int64? = nil,
        engine: String? = nil,
        comment: String? = nil
    ) {
        self.name = name
        self.schema = schema
        self.kind = kind
        self.rowCount = rowCount
        self.dataBytes = dataBytes
        self.engine = engine
        self.comment = comment
    }
}

public struct TableColumnSchema: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let dataType: String
    public let nullable: Bool
    public let isPrimaryKey: Bool
    public let isAutoIncrement: Bool
    public let defaultValue: String?
    public let extra: String?
    public let comment: String?

    public init(
        name: String,
        dataType: String,
        nullable: Bool = true,
        isPrimaryKey: Bool = false,
        isAutoIncrement: Bool = false,
        defaultValue: String? = nil,
        extra: String? = nil,
        comment: String? = nil
    ) {
        self.name = name
        self.dataType = dataType
        self.nullable = nullable
        self.isPrimaryKey = isPrimaryKey
        self.isAutoIncrement = isAutoIncrement
        self.defaultValue = defaultValue
        self.extra = extra
        self.comment = comment
    }
}

public struct TableIndexSchema: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(name):\(columns.joined(separator: ","))" }
    public let name: String
    public let columns: [String]
    public let isUnique: Bool
    public let isPrimary: Bool
    public let indexType: String?

    public init(
        name: String,
        columns: [String],
        isUnique: Bool = false,
        isPrimary: Bool = false,
        indexType: String? = nil
    ) {
        self.name = name
        self.columns = columns
        self.isUnique = isUnique
        self.isPrimary = isPrimary
        self.indexType = indexType
    }
}

public struct TableForeignKeySchema: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let columns: [String]
    public let referencedTable: String
    public let referencedSchema: String?
    public let referencedTableName: String
    public let referencedColumns: [String]
    public let onDelete: String?
    public let onUpdate: String?

    public init(
        name: String,
        columns: [String],
        referencedTable: String,
        referencedColumns: [String],
        onDelete: String? = nil,
        onUpdate: String? = nil,
        referencedSchema: String? = nil,
        referencedTableName: String? = nil
    ) {
        self.name = name
        self.columns = columns
        self.referencedTable = referencedTable
        self.referencedSchema = referencedSchema
        self.referencedTableName = referencedTableName ?? referencedTable
        self.referencedColumns = referencedColumns
        self.onDelete = onDelete
        self.onUpdate = onUpdate
    }
}

public struct TableStructure: Equatable, Sendable {
    public let tableName: String
    public let schema: String?
    public let columns: [TableColumnSchema]
    public let indexes: [TableIndexSchema]
    public let foreignKeys: [TableForeignKeySchema]
    public let createDDL: String

    public init(
        tableName: String,
        schema: String? = nil,
        columns: [TableColumnSchema] = [],
        indexes: [TableIndexSchema] = [],
        foreignKeys: [TableForeignKeySchema] = [],
        createDDL: String = ""
    ) {
        self.tableName = tableName
        self.schema = schema
        self.columns = columns
        self.indexes = indexes
        self.foreignKeys = foreignKeys
        self.createDDL = createDDL
    }

    public var primaryKeyColumns: [String] {
        columns.filter(\.isPrimaryKey).map(\.name)
    }
}

public struct TableColumnDraft: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var dataType: String
    public var length: String
    public var nullable: Bool
    public var isPrimaryKey: Bool
    public var isAutoIncrement: Bool
    public var defaultValue: String
    public var comment: String

    public init(
        id: UUID = UUID(),
        name: String = "",
        dataType: String = "VARCHAR",
        length: String = "255",
        nullable: Bool = true,
        isPrimaryKey: Bool = false,
        isAutoIncrement: Bool = false,
        defaultValue: String = "",
        comment: String = ""
    ) {
        self.id = id
        self.name = name
        self.dataType = dataType
        self.length = length
        self.nullable = nullable
        self.isPrimaryKey = isPrimaryKey
        self.isAutoIncrement = isAutoIncrement
        self.defaultValue = defaultValue
        self.comment = comment
    }
}

// MARK: - Query & Grid Data

public enum SQLCellValue: Equatable, Hashable, Sendable {
    case null
    case text(String)

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var rawText: String? {
        switch self {
        case .null: return nil
        case .text(let value): return value
        }
    }

    public var displayText: String {
        switch self {
        case .null: return "NULL"
        case .text(let value): return value
        }
    }
}

public enum QueryFilterOperator: String, CaseIterable, Identifiable, Sendable {
    case equals = "="
    case notEquals = "!="
    case greaterThan = ">"
    case greaterOrEqual = ">="
    case lessThan = "<"
    case lessOrEqual = "<="
    case like = "LIKE"
    case ilike = "ILIKE"
    case `in` = "IN"
    case isNull = "IS NULL"
    case isNotNull = "IS NOT NULL"

    public var id: String { rawValue }

    public var requiresValue: Bool {
        self != .isNull && self != .isNotNull
    }
}

public struct QueryFilterRule: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var enabled: Bool
    public var column: String
    public var op: QueryFilterOperator
    public var value: String

    public init(
        id: UUID = UUID(),
        enabled: Bool = true,
        column: String,
        op: QueryFilterOperator = .equals,
        value: String = ""
    ) {
        self.id = id
        self.enabled = enabled
        self.column = column
        self.op = op
        self.value = value
    }
}

public struct QuerySortRule: Equatable, Sendable {
    public var column: String
    public var ascending: Bool

    public init(column: String, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

public struct QueryExecutionResult: Equatable, Sendable {
    public let columns: [String]
    public let rows: [[SQLCellValue]]
    public let affectedRows: Int?
    public let durationMs: Double
    public let executedSQL: String
    public let message: String?

    public init(
        columns: [String] = [],
        rows: [[SQLCellValue]] = [],
        affectedRows: Int? = nil,
        durationMs: Double = 0,
        executedSQL: String = "",
        message: String? = nil
    ) {
        self.columns = columns
        self.rows = rows
        self.affectedRows = affectedRows
        self.durationMs = durationMs
        self.executedSQL = executedSQL
        self.message = message
    }
}

public struct TableDataPage: Equatable, Sendable {
    public let columns: [String]
    public let columnSchemas: [TableColumnSchema]
    public let rows: [[SQLCellValue]]
    public let totalCount: Int64
    public let limit: Int
    public let offset: Int
    public let executedSQL: String
    public let durationMs: Double

    public init(
        columns: [String],
        columnSchemas: [TableColumnSchema],
        rows: [[SQLCellValue]],
        totalCount: Int64,
        limit: Int,
        offset: Int,
        executedSQL: String,
        durationMs: Double
    ) {
        self.columns = columns
        self.columnSchemas = columnSchemas
        self.rows = rows
        self.totalCount = totalCount
        self.limit = limit
        self.offset = offset
        self.executedSQL = executedSQL
        self.durationMs = durationMs
    }
}

public enum TableRowMutation: Equatable, Sendable {
    case insert(values: [String: SQLCellValue])
    case update(whereColumns: [String: SQLCellValue], setValues: [String: SQLCellValue])
    case delete(whereColumns: [String: SQLCellValue])
}

// MARK: - Redis & Cache/Queue Models

public struct RedisDatabaseSummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: Int { dbIndex }
    public let dbIndex: Int
    public let keyCount: Int
    public let expiresCount: Int

    public init(dbIndex: Int, keyCount: Int, expiresCount: Int) {
        self.dbIndex = dbIndex
        self.keyCount = keyCount
        self.expiresCount = expiresCount
    }
}

public enum RedisKeyType: String, CaseIterable, Identifiable, Codable, Sendable {
    case string
    case hash
    case list
    case set
    case zset
    case stream
    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .string: return "String"
        case .hash: return "Hash"
        case .list: return "List"
        case .set: return "Set"
        case .zset: return "Sorted Set"
        case .stream: return "Stream"
        case .unknown: return "Unknown"
        }
    }

    public var badgeText: String {
        switch self {
        case .string: return "STR"
        case .hash: return "HASH"
        case .list: return "LIST"
        case .set: return "SET"
        case .zset: return "ZSET"
        case .stream: return "STRM"
        case .unknown: return "KEY"
        }
    }
}

public struct RedisKeySummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let type: RedisKeyType
    public let ttlSeconds: Int64
    public let sizeOrLength: Int64

    public init(key: String, type: RedisKeyType, ttlSeconds: Int64, sizeOrLength: Int64) {
        self.key = key
        self.type = type
        self.ttlSeconds = ttlSeconds
        self.sizeOrLength = sizeOrLength
    }

    public var ttlDisplay: String {
        if ttlSeconds == -1 { return "No Expiry" }
        if ttlSeconds == -2 { return "Expired" }
        if ttlSeconds < 60 { return "\(ttlSeconds)s" }
        if ttlSeconds < 3600 { return "\(ttlSeconds / 60)m \(ttlSeconds % 60)s" }
        return "\(ttlSeconds / 3600)h \((ttlSeconds % 3600) / 60)m"
    }
}

public struct RedisHashField: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { field }
    public var field: String
    public var value: String

    public init(field: String, value: String) {
        self.field = field
        self.value = value
    }
}

public struct RedisZSetMember: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(member)::\(score)" }
    public var member: String
    public var score: Double

    public init(member: String, score: Double) {
        self.member = member
        self.score = score
    }
}

public struct RedisStreamEntry: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let fields: [RedisHashField]

    public init(id: String, fields: [RedisHashField]) {
        self.id = id
        self.fields = fields
    }
}

public struct RedisKeyDetail: Equatable, Sendable {
    public let key: String
    public let type: RedisKeyType
    public let ttlSeconds: Int64
    public let encoding: String?
    public let stringValue: String?
    public let hashFields: [RedisHashField]
    public let listItems: [String]
    public let setMembers: [String]
    public let zsetMembers: [RedisZSetMember]
    public let streamEntries: [RedisStreamEntry]

    public init(
        key: String,
        type: RedisKeyType,
        ttlSeconds: Int64,
        encoding: String? = nil,
        stringValue: String? = nil,
        hashFields: [RedisHashField] = [],
        listItems: [String] = [],
        setMembers: [String] = [],
        zsetMembers: [RedisZSetMember] = [],
        streamEntries: [RedisStreamEntry] = []
    ) {
        self.key = key
        self.type = type
        self.ttlSeconds = ttlSeconds
        self.encoding = encoding
        self.stringValue = stringValue
        self.hashFields = hashFields
        self.listItems = listItems
        self.setMembers = setMembers
        self.zsetMembers = zsetMembers
        self.streamEntries = streamEntries
    }
}

public struct RedisServerInfo: Equatable, Sendable {
    public let version: String
    public let usedMemoryHuman: String
    public let connectedClients: Int
    public let uptimeSeconds: Int
    public let keyspaceHits: Int64
    public let keyspaceMisses: Int64
    public let instantaneousOpsPerSec: Int
    public let databases: [RedisDatabaseSummary]
    public let rawSections: [String: [String: String]]

    public init(
        version: String = "",
        usedMemoryHuman: String = "0B",
        connectedClients: Int = 0,
        uptimeSeconds: Int = 0,
        keyspaceHits: Int64 = 0,
        keyspaceMisses: Int64 = 0,
        instantaneousOpsPerSec: Int = 0,
        databases: [RedisDatabaseSummary] = [],
        rawSections: [String: [String: String]] = [:]
    ) {
        self.version = version
        self.usedMemoryHuman = usedMemoryHuman
        self.connectedClients = connectedClients
        self.uptimeSeconds = uptimeSeconds
        self.keyspaceHits = keyspaceHits
        self.keyspaceMisses = keyspaceMisses
        self.instantaneousOpsPerSec = instantaneousOpsPerSec
        self.databases = databases
        self.rawSections = rawSections
    }

    public var hitRatePercent: Double? {
        let total = keyspaceHits + keyspaceMisses
        guard total > 0 else { return nil }
        return (Double(keyspaceHits) / Double(total)) * 100.0
    }
}

public struct RedisNamespaceNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let fullPrefix: String
    public var children: [RedisNamespaceNode]
    public var keys: [RedisKeySummary]
    public var totalKeyCount: Int

    public init(
        id: String,
        name: String,
        fullPrefix: String,
        children: [RedisNamespaceNode] = [],
        keys: [RedisKeySummary] = [],
        totalKeyCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.fullPrefix = fullPrefix
        self.children = children
        self.keys = keys
        self.totalKeyCount = totalKeyCount
    }
}

public struct RedisCacheGroup: Identifiable, Equatable, Sendable {
    public var id: String { prefix }
    public let prefix: String
    public let keyCount: Int
    public let totalSizeBytes: Int64
    public let keys: [RedisKeySummary]

    public init(prefix: String, keyCount: Int, totalSizeBytes: Int64, keys: [RedisKeySummary]) {
        self.prefix = prefix
        self.keyCount = keyCount
        self.totalSizeBytes = totalSizeBytes
        self.keys = keys
    }
}

public enum RedisQueueBucket: String, CaseIterable, Identifiable, Sendable {
    case pending
    case delayed
    case reserved

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pending: return "Pending"
        case .delayed: return "Delayed"
        case .reserved: return "Reserved"
        }
    }
}

public struct RedisQueueSummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { baseKey }
    public let name: String
    public let baseKey: String
    public let pendingCount: Int
    public let delayedCount: Int
    public let reservedCount: Int

    public init(name: String, baseKey: String, pendingCount: Int, delayedCount: Int, reservedCount: Int) {
        self.name = name
        self.baseKey = baseKey
        self.pendingCount = pendingCount
        self.delayedCount = delayedCount
        self.reservedCount = reservedCount
    }

    public var totalCount: Int {
        pendingCount + delayedCount + reservedCount
    }
}

public struct RedisQueueJob: Identifiable, Equatable, Sendable {
    public let id: String
    public let bucket: RedisQueueBucket
    public let indexOrScore: String
    public let rawPayload: String
    public let displayName: String
    public let uuid: String?
    public let jobClass: String?
    public let queueName: String?
    public let attempts: Int?
    public let maxTries: Int?
    public let timeout: Int?
    public let availableAt: Date?
    public let prettyJSON: String?

    public init(
        id: String,
        bucket: RedisQueueBucket,
        indexOrScore: String,
        rawPayload: String,
        displayName: String,
        uuid: String? = nil,
        jobClass: String? = nil,
        queueName: String? = nil,
        attempts: Int? = nil,
        maxTries: Int? = nil,
        timeout: Int? = nil,
        availableAt: Date? = nil,
        prettyJSON: String? = nil
    ) {
        self.id = id
        self.bucket = bucket
        self.indexOrScore = indexOrScore
        self.rawPayload = rawPayload
        self.displayName = displayName
        self.uuid = uuid
        self.jobClass = jobClass
        self.queueName = queueName
        self.attempts = attempts
        self.maxTries = maxTries
        self.timeout = timeout
        self.availableAt = availableAt
        self.prettyJSON = prettyJSON
    }
}

// MARK: - Errors

public enum DatabaseClientError: LocalizedError, Equatable, Sendable {
    case binaryNotFound(DatabaseEngine, String)
    case connectionFailed(String)
    case sshTunnelFailed(String)
    case queryFailed(String)
    case protocolError(String)
    case timeout(String)
    case unsupportedOperation(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let engine, let hint):
            return "\(engine.displayName) client CLI not found. \(hint)"
        case .connectionFailed(let msg):
            return "Connection failed: \(msg)"
        case .sshTunnelFailed(let msg):
            return "SSH tunnel failed: \(msg)"
        case .queryFailed(let msg):
            return msg
        case .protocolError(let msg):
            return "Protocol error: \(msg)"
        case .timeout(let msg):
            return "Request timed out: \(msg)"
        case .unsupportedOperation(let msg):
            return msg
        }
    }
}
