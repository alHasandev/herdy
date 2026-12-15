import AppKit
import Combine
import Foundation
import HerdyCore
import SwiftUI

public enum RedisWorkspaceMode: String, CaseIterable, Identifiable, Hashable {
    case allKeys = "All Keys"
    case cache = "Cache"
    case queues = "Queues"

    public var id: String { rawValue }
}

public enum QueryResultLayout: String, CaseIterable, Identifiable {
    case bottom = "Bottom"
    case right = "Right"
    case full = "Results Only"

    public var id: String { rawValue }
}

public enum HerdyDBTabKind: Hashable {
    case objects(connectionID: String, database: String, schema: String?)
    case relationshipDiagram(connectionID: String, database: String, schema: String?)
    case tableData(connectionID: String, database: String, schema: String?, table: String)
    case tableDesign(connectionID: String, database: String, schema: String?, table: String?)
    case sqlQuery(connectionID: String, database: String?, schema: String?)
    case redisWorkspace(connectionID: String, dbIndex: Int)
    case console(connectionID: String, database: String?, redisDB: Int)
}

public struct HerdyDBTab: Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public var subtitle: String
    public var engine: DatabaseEngine
    public var kind: HerdyDBTabKind

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String = "",
        engine: DatabaseEngine,
        kind: HerdyDBTabKind
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.engine = engine
        self.kind = kind
    }

    public var connectionID: String {
        switch kind {
        case .objects(let cid, _, _),
             .relationshipDiagram(let cid, _, _),
             .tableData(let cid, _, _, _),
             .tableDesign(let cid, _, _, _),
             .sqlQuery(let cid, _, _),
             .redisWorkspace(let cid, _),
             .console(let cid, _, _):
            return cid
        }
    }

    public var symbolName: String {
        switch kind {
        case .objects: return "square.grid.2x2"
        case .relationshipDiagram: return "point.3.connected.trianglepath.dotted"
        case .tableData: return "tablecells"
        case .tableDesign: return "slider.horizontal.3"
        case .sqlQuery: return "doc.text.magnifyingglass"
        case .redisWorkspace: return "memorychip"
        case .console: return "terminal"
        }
    }
}

public struct DBQueryHistoryEntry: Identifiable, Equatable {
    public let id = UUID()
    public let timestamp: Date
    public let connectionName: String
    public let database: String?
    public let sql: String
    public let durationMs: Double
    public let succeeded: Bool
    public let message: String
}

public struct DBTransferRequest: Identifiable, Equatable {
    public let id = UUID()
    public let connection: DatabaseConnectionConfig
    public let database: String?
    public let schema: String?
    public let tables: [String]

    public init(
        connection: DatabaseConnectionConfig,
        database: String? = nil,
        schema: String? = nil,
        tables: [String] = []
    ) {
        self.connection = connection
        self.database = database
        self.schema = schema
        self.tables = tables
    }
}

public enum DBInspectorTarget: Equatable {
    case connection(String)
    case table(connectionID: String, database: String, schema: String?, table: String)
    case redisKey(connectionID: String, dbIndex: Int, key: String)
}

// MARK: - Per-Tab State Models

@MainActor
public final class TableDataTabState: ObservableObject {
    @Published public var isLoading = false
    @Published public var errorMessage: String?
    @Published public var page: TableDataPage?
    @Published public var filters: [QueryFilterRule] = []
    @Published public var sorts: [QuerySortRule] = []
    @Published public var showFilterBar = false
    @Published public var limit = 100
    @Published public var offset = 0
    @Published public var hiddenColumns: Set<String> = []
    @Published public var isFormView = false

    // Dirty tracking: rowIndex -> [colIndex: SQLCellValue]
    @Published public var modifiedCells: [Int: [Int: SQLCellValue]] = [:]
    @Published public var insertedRows: [[SQLCellValue]] = []
    @Published public var deletedRowIndices: Set<Int> = []
    @Published public var selectedRowIndex: Int?
    @Published public var selectedColumnIndex: Int?
    @Published public var isApplying = false

    public var hasPendingChanges: Bool {
        !modifiedCells.isEmpty || !insertedRows.isEmpty || !deletedRowIndices.isEmpty
    }

    public func clearPendingChanges() {
        modifiedCells = [:]
        insertedRows = []
        deletedRowIndices = []
    }
}

@MainActor
public final class TableDesignTabState: ObservableObject {
    @Published public var isLoading = false
    @Published public var isApplying = false
    @Published public var errorMessage: String?
    @Published public var statusMessage: String?
    @Published public var tableNameInput: String
    @Published public var isNewTable: Bool
    @Published public var drafts: [TableColumnDraft] = []
    @Published public var existingStructure: TableStructure?

    public init(tableName: String?) {
        self.isNewTable = (tableName == nil)
        self.tableNameInput = tableName ?? "new_table"
        if tableName == nil {
            self.drafts = [
                TableColumnDraft(name: "id", dataType: "BIGINT", length: "", nullable: false, isPrimaryKey: true, isAutoIncrement: true),
                TableColumnDraft(name: "name", dataType: "VARCHAR", length: "255", nullable: false),
                TableColumnDraft(name: "created_at", dataType: "TIMESTAMP", length: "", nullable: true)
            ]
        }
    }
}

public struct QueryResultTabItem: Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public var isPinned: Bool
    public let result: QueryExecutionResult

    public init(id: UUID = UUID(), title: String, isPinned: Bool = false, result: QueryExecutionResult) {
        self.id = id
        self.title = title
        self.isPinned = isPinned
        self.result = result
    }
}

@MainActor
public final class SQLQueryTabState: ObservableObject {
    @Published public var sqlText: String
    @Published public var selectedSQLText: String = ""
    @Published public var selectedConnectionID: String
    @Published public var selectedDatabase: String
    @Published public var selectedSchema: String
    @Published public var isRunning = false
    @Published public var resultTabs: [QueryResultTabItem] = []
    @Published public var activeResultID: UUID?
    @Published public var explainResult: QueryExecutionResult?
    @Published public var messages: [String] = []
    @Published public var resultLayout: QueryResultLayout = .bottom
    @Published public var activeBottomSubtab: Int = 0 // 0 = Result, 1 = Messages, 2 = Explain

    public init(connectionID: String, database: String?, schema: String?, initialSQL: String = "") {
        self.selectedConnectionID = connectionID
        self.selectedDatabase = database ?? ""
        self.selectedSchema = schema ?? "public"
        self.sqlText = initialSQL
    }
}

@MainActor
public final class RedisWorkspaceTabState: ObservableObject {
    @Published public var dbIndex: Int
    @Published public var mode: RedisWorkspaceMode = .allKeys
    @Published public var isLoading = false
    @Published public var errorMessage: String?

    // Keys browser
    @Published public var pattern: String = "*"
    @Published public var typeFilter: RedisKeyType? = nil
    @Published public var isTreeView = true
    @Published public var keys: [RedisKeySummary] = []
    @Published public var nextCursor: String = "0"
    @Published public var selectedKeyName: String?
    @Published public var selectedKeyDetail: RedisKeyDetail?
    @Published public var isLoadingDetail = false
    @Published public var serverInfo: RedisServerInfo?

    // Cache & Queue
    @Published public var cacheGroups: [RedisCacheGroup] = []
    @Published public var selectedCachePrefix: String?
    @Published public var queues: [RedisQueueSummary] = []
    @Published public var selectedQueue: RedisQueueSummary?
    @Published public var selectedBucket: RedisQueueBucket = .pending
    @Published public var queueJobs: [RedisQueueJob] = []
    @Published public var selectedJob: RedisQueueJob?

    public init(dbIndex: Int, mode: RedisWorkspaceMode = .allKeys) {
        self.dbIndex = dbIndex
        self.mode = mode
    }
}

public struct ConsoleEntry: Identifiable, Equatable {
    public let id = UUID()
    public let timestamp = Date()
    public let command: String
    public let output: String
    public let isError: Bool
}

@MainActor
public final class ConsoleTabState: ObservableObject {
    @Published public var selectedDatabase: String
    @Published public var selectedRedisDB: Int
    @Published public var inputText: String = ""
    @Published public var entries: [ConsoleEntry] = []
    @Published public var commandHistory: [String] = []
    @Published public var isRunning = false

    public init(database: String?, redisDB: Int) {
        self.selectedDatabase = database ?? ""
        self.selectedRedisDB = redisDB
    }
}

// MARK: - Main ViewModel

@MainActor
public final class HerdyDBViewModel: ObservableObject {
    private enum DefaultTab {
        case none
        case automatic
        case configured

        func opensObjects(configuredDatabase: String, in databases: [String]) -> Bool {
            switch self {
            case .none: false
            case .automatic: true
            case .configured: !configuredDatabase.isEmpty && databases.contains(configuredDatabase)
            }
        }
    }

    struct SidebarObject: Equatable {
        let connectionID: String
        let database: String
        let schema: String?
        let name: String
    }

    public weak var appViewModel: AppViewModel?

    @Published public var managedConnections: [DatabaseConnectionConfig] = []
    @Published public var detectedLocalDatabases: [DetectedLocalDatabaseService] = []
    @Published public var customConnections: [DatabaseConnectionConfig] = []
    @Published public var serviceStates: [String: ProcessState] = [:]

    @Published public var connectedIDs: Set<String> = []
    @Published public var connectingIDs: Set<String> = []
    @Published public var activeSSHTunnelPorts: [String: Int] = [:]
    @Published public var serverVersions: [String: String] = [:]
    @Published public var databasesByConnection: [String: [String]] = [:]
    @Published public var schemasByConnDB: [String: [String]] = [:] // "\(connID)::\(db)"
    @Published public var objectsByKey: [String: [DatabaseObjectSummary]] = [:] // "\(connID)::\(db)::\(schema)"
    @Published public var redisDatabasesByConnection: [String: [RedisDatabaseSummary]] = [:]
    @Published public var redisServerInfoByConnection: [String: RedisServerInfo] = [:]
    @Published public var showEmptyRedisDBs: Bool = false

    // Navigation & Sidebar
    @Published public var sidebarFilterText: String = ""
    @Published public var engineFilter: DatabaseEngine? = nil
    @Published public var selectedConnectionID: String?
    @Published public var expandedNodeIDs: Set<String> = []
    @Published var clickedSidebarObject: SidebarObject?

    func isShowingObjects(connectionID: String, database: String) -> Bool {
        guard case let .objects(activeConnectionID, activeDatabase, _) = activeTab?.kind else { return false }
        return activeConnectionID == connectionID && activeDatabase == database
    }

    var highlightedSidebarObject: SidebarObject? {
        if let clickedSidebarObject { return clickedSidebarObject }
        switch activeTab?.kind {
        case let .tableData(connectionID, database, schema, table),
             let .tableDesign(connectionID, database, schema, table?):
            return SidebarObject(connectionID: connectionID, database: database, schema: schema, name: table)
        default:
            return nil
        }
    }

    // 4-Zone Window Controls
    @Published public var showNavigationPane: Bool = true
    @Published public var showInspectorPane: Bool = true
    @Published public var tabs: [HerdyDBTab] = []
    @Published public var activeTabID: UUID? {
        didSet {
            if clickedSidebarObject != nil { clickedSidebarObject = nil }
        }
    }

    // Inspector & Global Feedback
    @Published public var inspectorTarget: DBInspectorTarget?
    @Published public var inspectedTableStructure: TableStructure?
    private var tableInspection: (target: DBInspectorTarget, task: Task<Void, Never>)?
    @Published public var inspectedRedisKey: RedisKeyDetail?
    @Published public var queryHistory: [DBQueryHistoryEntry] = []
    @Published public var statusMessage: String = "Ready"
    @Published public var lastDurationMs: Double?
    @Published public var errorBanner: String?

    // Modals
    @Published public var showConnectionSheet: Bool = false
    @Published public var editingConnection: DatabaseConnectionConfig?
    @Published public var prefillConnection: DatabaseConnectionConfig?
    @Published public var createDatabaseConnection: DatabaseConnectionConfig?
    @Published public var exportRequest: DBTransferRequest?
    @Published public var importRequest: DBTransferRequest?
    @Published public var focusedStoppedService: ManagedServiceInstance?

    // Per-tab state storage
    private var tableDataStates: [UUID: TableDataTabState] = [:]
    private var relationshipDiagramStates: [UUID: DBRelationshipDiagramState] = [:]
    private var relationshipDiagramCache: [HerdyDBTabKind: (connection: DatabaseConnectionConfig, diagram: DatabaseRelationshipDiagram)] = [:]
    private var tableDesignStates: [UUID: TableDesignTabState] = [:]
    private var sqlQueryStates: [UUID: SQLQueryTabState] = [:]
    private var redisWorkspaceStates: [UUID: RedisWorkspaceTabState] = [:]
    private var consoleStates: [UUID: ConsoleTabState] = [:]

    private var cancellables: Set<AnyCancellable> = []
    private var sshStateListenerID: UUID?
    public let dbManager: HerdyDatabaseManager

    public init(appViewModel: AppViewModel? = nil) {
        self.appViewModel = appViewModel
        let paths = appViewModel?.herdyPaths ?? HerdyPaths()
        let manager = HerdyDatabaseManager(paths: paths)
        self.dbManager = manager
        Task { [weak self] in
            let listenerID = await manager.sshTunnels.addStateListener { [weak self] snapshot in
                Task { @MainActor in
                    self?.activeSSHTunnelPorts = snapshot
                }
            }
            await MainActor.run {
                self?.sshStateListenerID = listenerID
            }
        }
        if let appViewModel {
            bind(to: appViewModel)
        }
    }

    public func bind(to appVM: AppViewModel) {
        self.appViewModel = appVM
        cancellables.removeAll()

        syncConnections(managedServices: appVM.managedServices, custom: appVM.config.databaseConnections)
        detectedLocalDatabases = appVM.detectedLocalDatabases.filter {
            !$0.isManagedByHerdy && !$0.isSaved(in: appVM.config.databaseConnections)
        }
        serviceStates = appVM.serviceStates

        appVM.$managedServices
            .combineLatest(appVM.$config)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] services, config in
                self?.syncConnections(managedServices: services, custom: config.databaseConnections)
            }
            .store(in: &cancellables)

        appVM.$detectedLocalDatabases
            .combineLatest(appVM.$config)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] detected, config in
                self?.detectedLocalDatabases = detected.filter {
                    !$0.isManagedByHerdy && !$0.isSaved(in: config.databaseConnections)
                }
            }
            .store(in: &cancellables)

        appVM.$serviceStates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] states in
                self?.serviceStates = states
            }
            .store(in: &cancellables)
    }

    private func syncConnections(managedServices: [ManagedServiceInstance], custom: [DatabaseConnectionConfig]) {
        let paths = appViewModel?.herdyPaths ?? HerdyPaths()
        let merged = HerdyDatabaseManager.mergedConnections(
            managedServices: managedServices,
            customConnections: custom,
            paths: paths
        )
        self.managedConnections = merged.managed
        self.customConnections = merged.custom
    }

    public var detectedConnections: [DatabaseConnectionConfig] {
        detectedLocalDatabases.map { $0.toConnectionConfig() }
    }

    public var allConnections: [DatabaseConnectionConfig] {
        managedConnections + detectedConnections + customConnections
    }

    public func detectedService(for connectionID: String) -> DetectedLocalDatabaseService? {
        detectedLocalDatabases.first(where: { $0.toConnectionConfig().id == connectionID })
    }

    public func managedService(for connectionID: String) -> ManagedServiceInstance? {
        guard let svcID = connection(for: connectionID)?.managedServiceID else { return nil }
        return appViewModel?.managedServices.first(where: { $0.id == svcID })
    }

    public func isDetectedConnection(_ connection: DatabaseConnectionConfig) -> Bool {
        connection.id.hasPrefix("detected:")
    }

    public func openDetectedLocalDatabase(_ detected: DetectedLocalDatabaseService) {
        let conn = detected.toConnectionConfig()
        selectedConnectionID = conn.id
        expandedNodeIDs.insert("conn:\(conn.id)")
        inspectorTarget = .connection(conn.id)
        focusedStoppedService = nil
        Task {
            await connect(conn, openDefaultTab: true)
        }
    }

    public func openSavedConnection(_ connection: DatabaseConnectionConfig) {
        selectedConnectionID = connection.id
        expandedNodeIDs.insert("conn:\(connection.id)")
        inspectorTarget = .connection(connection.id)
        focusedStoppedService = nil
        Task {
            await connect(connection, defaultTab: .configured)
        }
    }

    public func prepareSaveDetectedConnection(_ detected: DetectedLocalDatabaseService) {
        editingConnection = nil
        prefillConnection = detected.toConnectionConfig(id: UUID().uuidString)
        showConnectionSheet = true
    }

    public var activeTab: HerdyDBTab? {
        guard let activeTabID else { return tabs.first }
        return tabs.first(where: { $0.id == activeTabID }) ?? tabs.first
    }

    public func connection(for id: String) -> DatabaseConnectionConfig? {
        allConnections.first(where: { $0.id == id })
    }

    public func isServiceRunning(for connection: DatabaseConnectionConfig) -> Bool? {
        guard let svcID = connection.managedServiceID else { return nil }
        return serviceStates[svcID]?.isRunning ?? false
    }

    // MARK: - Tab State Accessors

    public func tableDataState(for tabID: UUID) -> TableDataTabState {
        if let existing = tableDataStates[tabID] { return existing }
        let state = TableDataTabState()
        tableDataStates[tabID] = state
        return state
    }

    public func tableDesignState(for tabID: UUID, tableName: String?) -> TableDesignTabState {
        if let existing = tableDesignStates[tabID] { return existing }
        let state = TableDesignTabState(tableName: tableName)
        tableDesignStates[tabID] = state
        return state
    }

    public func sqlQueryState(for tabID: UUID, connectionID: String, database: String?, schema: String?) -> SQLQueryTabState {
        if let existing = sqlQueryStates[tabID] { return existing }
        let state = SQLQueryTabState(connectionID: connectionID, database: database, schema: schema)
        sqlQueryStates[tabID] = state
        return state
    }

    public func redisWorkspaceState(for tabID: UUID, dbIndex: Int) -> RedisWorkspaceTabState {
        if let existing = redisWorkspaceStates[tabID] { return existing }
        let state = RedisWorkspaceTabState(dbIndex: dbIndex)
        redisWorkspaceStates[tabID] = state
        return state
    }

    public func consoleState(for tabID: UUID, database: String?, redisDB: Int) -> ConsoleTabState {
        if let existing = consoleStates[tabID] { return existing }
        let state = ConsoleTabState(database: database, redisDB: redisDB)
        consoleStates[tabID] = state
        return state
    }

    // MARK: - Herdy Service Integration

    public func openManagedService(_ instance: ManagedServiceInstance) {
        guard let conn = HerdyDatabaseManager.connectionConfig(
            for: instance,
            paths: appViewModel?.herdyPaths ?? HerdyPaths()
        ) else { return }

        selectedConnectionID = conn.id
        expandedNodeIDs.insert("conn:\(conn.id)")
        inspectorTarget = .connection(conn.id)

        let running = serviceStates[instance.id]?.isRunning == true
        if !running {
            focusedStoppedService = instance
            statusMessage = "\(instance.name) is stopped. Start the service to connect."
            return
        }

        focusedStoppedService = nil
        Task {
            await connect(conn, openDefaultTab: true)
        }
    }

    public func startAndConnectManagedService(_ connection: DatabaseConnectionConfig) {
        guard let svcID = connection.managedServiceID, let appVM = appViewModel else { return }
        errorBanner = nil
        appVM.startManagedService(svcID)
        focusedStoppedService = nil
        statusMessage = "Starting \(connection.name)..."

        Task {
            // Give managed service a short moment to bind its socket/port, then connect with brief retries
            for attempt in 0..<8 {
                try? await Task.sleep(nanoseconds: attempt == 0 ? 700_000_000 : 500_000_000)
                if await connect(connection, openDefaultTab: true, suppressErrorOnRetry: attempt < 7) {
                    return
                }
            }
        }
    }

    public func stopManagedService(_ connection: DatabaseConnectionConfig) {
        guard let svcID = connection.managedServiceID else { return }
        disconnect(connection.id)
        appViewModel?.stopManagedService(svcID)
    }

    // MARK: - Connection Lifecycle

    @discardableResult
    public func connect(
        _ connection: DatabaseConnectionConfig,
        openDefaultTab: Bool = false,
        suppressErrorOnRetry: Bool = false
    ) async -> Bool {
        await connect(connection, defaultTab: openDefaultTab ? .automatic : .none, suppressErrorOnRetry: suppressErrorOnRetry)
    }

    @discardableResult
    private func connect(
        _ connection: DatabaseConnectionConfig,
        defaultTab: DefaultTab,
        suppressErrorOnRetry: Bool = false
    ) async -> Bool {
        connectingIDs.insert(connection.id)
        selectedConnectionID = connection.id
        inspectorTarget = .connection(connection.id)
        if !suppressErrorOnRetry {
            errorBanner = nil
        }

        let wasConnected = connectedIDs.contains(connection.id)
        do {
            let start = CFAbsoluteTimeGetCurrent()
            let version: String
            if connection.usesSSHTunnel {
                statusMessage = "Opening SSH tunnel to \(connection.sshTunnel?.summaryLabel ?? "server")..."
                let resolved = try await dbManager.ensureSSHTunnel(for: connection)
                version = try await dbManager.testConnectionUsingActiveTunnel(resolved)
            } else {
                version = try await dbManager.testConnection(connection)
            }
            serverVersions[connection.id] = version
            connectedIDs.insert(connection.id)
            expandedNodeIDs.insert("conn:\(connection.id)")

            switch connection.engine {
            case .mysql:
                let dbs = try await dbManager.mysql.listDatabases(connection)
                databasesByConnection[connection.id] = dbs
                let targetDB = dbs.first(where: { $0 == connection.defaultDatabase })
                    ?? dbs.first(where: { !["information_schema", "performance_schema", "mysql", "sys"].contains($0) })
                    ?? dbs.first
                if let targetDB {
                    expandedNodeIDs.insert("db:\(connection.id)::\(targetDB)")
                    try? await loadObjects(connection: connection, database: targetDB, schema: nil)
                    if defaultTab.opensObjects(configuredDatabase: connection.defaultDatabase, in: dbs) {
                        openObjectsTab(connection: connection, database: targetDB, schema: nil)
                    }
                }

            case .postgresql:
                let dbs = try await dbManager.postgresql.listDatabases(connection)
                databasesByConnection[connection.id] = dbs
                let targetDB = dbs.first(where: { $0 == connection.defaultDatabase }) ?? dbs.first ?? "postgres"
                expandedNodeIDs.insert("db:\(connection.id)::\(targetDB)")
                let schemas = try await dbManager.postgresql.listSchemas(connection, database: targetDB)
                schemasByConnDB["\(connection.id)::\(targetDB)"] = schemas
                let targetSchema = schemas.first(where: { $0 == "public" }) ?? schemas.first ?? "public"
                expandedNodeIDs.insert("schema:\(connection.id)::\(targetDB)::\(targetSchema)")
                try? await loadObjects(connection: connection, database: targetDB, schema: targetSchema)
                if defaultTab.opensObjects(configuredDatabase: connection.defaultDatabase, in: dbs) {
                    openObjectsTab(connection: connection, database: targetDB, schema: targetSchema)
                }

            case .redis:
                let info = try await dbManager.redis.fetchServerInfo(connection)
                redisServerInfoByConnection[connection.id] = info
                redisDatabasesByConnection[connection.id] = info.databases
                if defaultTab != .none {
                    openRedisWorkspace(connection: connection, dbIndex: connection.redisDB, mode: .allKeys)
                }
            }

            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            lastDurationMs = elapsed
            statusMessage = "Connected to \(connection.name)"
            connectingIDs.remove(connection.id)
            return true
        } catch {
            connectingIDs.remove(connection.id)
            if !wasConnected && connection.usesSSHTunnel {
                await dbManager.closeSSHTunnel(for: connection.id)
            }
            if !suppressErrorOnRetry {
                errorBanner = error.localizedDescription
                statusMessage = "Connection failed"
            }
            return false
        }
    }

    public func disconnect(_ connectionID: String) {
        connectedIDs.remove(connectionID)
        databasesByConnection.removeValue(forKey: connectionID)
        redisDatabasesByConnection.removeValue(forKey: connectionID)
        redisServerInfoByConnection.removeValue(forKey: connectionID)
        activeSSHTunnelPorts.removeValue(forKey: connectionID)
        Task {
            await dbManager.closeSSHTunnel(for: connectionID)
        }
        statusMessage = "Disconnected"
    }

    // MARK: - SSH Tunnel & Credentials

    public func openTunnelForCLI(_ connection: DatabaseConnectionConfig) async throws -> DatabaseConnectionConfig {
        guard connection.usesSSHTunnel else { return connection }
        let resolved = try await dbManager.ensureSSHTunnel(for: connection)
        activeSSHTunnelPorts[connection.id] = resolved.port
        return resolved
    }

    public func hasSSHSecret(for connectionID: String, kind: SSHSecretKind) -> Bool {
        (try? dbManager.sshCredentials.hasSecret(for: connectionID, kind: kind)) ?? false
    }

    public func saveSSHSecrets(
        for connection: DatabaseConnectionConfig,
        password: String?,
        clearPassword: Bool,
        passphrase: String?,
        clearPassphrase: Bool
    ) throws {
        let label = connection.sshTunnel?.summaryLabel ?? connection.name
        if !connection.usesSSHTunnel {
            try dbManager.sshCredentials.deleteAllSecrets(for: connection.id)
        } else {
            if clearPassword {
                try dbManager.sshCredentials.setSecret(nil, for: connection.id, kind: .password, label: label)
            } else if let password, !password.isEmpty {
                try dbManager.sshCredentials.setSecret(password, for: connection.id, kind: .password, label: label)
            }

            if clearPassphrase {
                try dbManager.sshCredentials.setSecret(nil, for: connection.id, kind: .passphrase, label: label)
            } else if let passphrase, !passphrase.isEmpty {
                try dbManager.sshCredentials.setSecret(passphrase, for: connection.id, kind: .passphrase, label: label)
            }
        }

        Task {
            await dbManager.closeSSHTunnel(for: connection.id)
        }
    }

    public func deleteSSHCredentials(for connectionID: String) {
        activeSSHTunnelPorts.removeValue(forKey: connectionID)
        Task {
            await dbManager.closeSSHTunnel(for: connectionID)
        }
        try? dbManager.sshCredentials.deleteAllSecrets(for: connectionID)
    }

    public func shutdown() {
        clearRelationshipDiagramCache()
        dbManager.closeAllSSHTunnelsSync()
    }

    // MARK: - Metadata Loaders

    public func loadSchemas(connection: DatabaseConnectionConfig, database: String) async throws {
        guard connection.engine == .postgresql else { return }
        let schemas = try await dbManager.postgresql.listSchemas(connection, database: database)
        schemasByConnDB["\(connection.id)::\(database)"] = schemas
    }

    public func loadObjects(
        connection: DatabaseConnectionConfig,
        database: String,
        schema: String?
    ) async throws {
        let key = objectCacheKey(connectionID: connection.id, database: database, schema: schema)
        switch connection.engine {
        case .mysql:
            let objs = try await dbManager.mysql.listObjects(connection, database: database)
            objectsByKey[key] = objs
        case .postgresql:
            let targetSchema = schema ?? "public"
            let objs = try await dbManager.postgresql.listObjects(connection, database: database, schema: targetSchema)
            objectsByKey[key] = objs
        case .redis:
            break
        }
    }

    public func objects(for connectionID: String, database: String, schema: String?) -> [DatabaseObjectSummary] {
        objectsByKey[objectCacheKey(connectionID: connectionID, database: database, schema: schema)] ?? []
    }

    private func objectCacheKey(connectionID: String, database: String, schema: String?) -> String {
        "\(connectionID)::\(database)::\(schema ?? "")"
    }

    public func refreshRedisServerInfo(_ connection: DatabaseConnectionConfig) async {
        do {
            let info = try await dbManager.redis.fetchServerInfo(connection)
            redisServerInfoByConnection[connection.id] = info
            redisDatabasesByConnection[connection.id] = info.databases
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func createDatabase(connection: DatabaseConnectionConfig, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            switch connection.engine {
            case .mysql:
                try await dbManager.mysql.createDatabase(connection, name: trimmed)
                databasesByConnection[connection.id] = try await dbManager.mysql.listDatabases(connection)
            case .postgresql:
                try await dbManager.postgresql.createDatabase(connection, name: trimmed)
                databasesByConnection[connection.id] = try await dbManager.postgresql.listDatabases(connection)
            case .redis:
                return
            }
            statusMessage = "Created database '\(trimmed)'"
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Tab Management

    public func openObjectsTab(connection: DatabaseConnectionConfig, database: String, schema: String?) {
        let kind = HerdyDBTabKind.objects(connectionID: connection.id, database: database, schema: schema)
        if let existing = tabs.first(where: { $0.kind == kind }) {
            activeTabID = existing.id
            return
        }
        let subtitle = schema.map { "\(connection.name) · \(database).\($0)" } ?? "\(connection.name) · \(database)"
        let tab = HerdyDBTab(
            title: "Objects · \(schema ?? database)",
            subtitle: subtitle,
            engine: connection.engine,
            kind: kind
        )
        tabs.append(tab)
        activeTabID = tab.id
        Task {
            try? await loadObjects(connection: connection, database: database, schema: schema)
        }
    }

    func openRelationshipDiagram(connection: DatabaseConnectionConfig, database: String, schema: String?) {
        guard connection.engine.isRelational else { return }
        let scope = connection.engine == .postgresql ? (schema ?? "public") : nil
        let kind = HerdyDBTabKind.relationshipDiagram(connectionID: connection.id, database: database, schema: scope)
        if let existing = tabs.first(where: { $0.kind == kind }) {
            activeTabID = existing.id
            loadRelationshipDiagram(tabID: existing.id, connection: connection, database: database, schema: scope)
            return
        }
        let tab = HerdyDBTab(
            title: "ER Diagram · \(scope ?? database)",
            subtitle: scope.map { "\(connection.name) · \(database).\($0)" } ?? "\(connection.name) · \(database)",
            engine: connection.engine,
            kind: kind
        )
        relationshipDiagramStates[tab.id] = DBRelationshipDiagramState()
        tabs.append(tab)
        activeTabID = tab.id
        loadRelationshipDiagram(tabID: tab.id, connection: connection, database: database, schema: scope)
    }

    func relationshipDiagramState(for tabID: UUID) -> DBRelationshipDiagramState? {
        relationshipDiagramStates[tabID]
    }

    func clearRelationshipDiagramCache() {
        for state in relationshipDiagramStates.values {
            state.loadTask?.cancel()
        }
        relationshipDiagramStates.removeAll()
        relationshipDiagramCache.removeAll()
    }

    func loadRelationshipDiagram(tabID: UUID, connection: DatabaseConnectionConfig, database: String, schema: String?) {
        guard connection.engine.isRelational, let state = relationshipDiagramStates[tabID] else { return }
        let schema = connection.engine == .postgresql ? (schema ?? "public") : nil
        let kind = HerdyDBTabKind.relationshipDiagram(connectionID: connection.id, database: database, schema: schema)
        if state.connection != connection {
            state.loadTask?.cancel()
            state.loadTask = nil
            state.connection = connection
            let cached = relationshipDiagramCache[kind]
            state.diagram = cached?.connection == connection ? cached?.diagram : nil
        }
        guard state.loadTask == nil else { return }
        state.isLoading = true
        state.error = nil
        state.loadTask = Task {
            defer {
                if !Task.isCancelled {
                    state.isLoading = false
                    state.loadTask = nil
                }
            }
            do {
                let scope = schema ?? database
                let objects: [DatabaseObjectSummary]
                switch connection.engine {
                case .mysql:
                    objects = try await dbManager.mysql.listObjects(connection, database: database)
                case .postgresql:
                    objects = try await dbManager.postgresql.listObjects(connection, database: database, schema: scope)
                case .redis:
                    return
                }

                var tables: [TableStructure] = []
                for object in objects where object.kind == .table {
                    try Task.checkCancellation()
                    let table: TableStructure
                    if connection.engine == .mysql {
                        table = try await dbManager.mysql.inspectTableStructure(connection, database: database, table: object.name)
                    } else {
                        table = try await dbManager.postgresql.inspectTableStructure(
                            connection, database: database, schema: scope, table: object.name
                        )
                    }
                    tables.append(table)
                }
                try Task.checkCancellation()
                let diagram = DatabaseRelationshipDiagram(scope: scope, tables: tables)
                relationshipDiagramCache[kind] = (connection, diagram)
                state.diagram = diagram
                if let selected = state.selectedTable, !tables.contains(where: { $0.tableName == selected }) {
                    state.selectedTable = nil
                }
            } catch {
                if !Task.isCancelled {
                    state.error = error.localizedDescription
                }
            }
        }
    }

    public func openTableData(connection: DatabaseConnectionConfig, database: String, schema: String?, table: String) {
        let kind = HerdyDBTabKind.tableData(connectionID: connection.id, database: database, schema: schema, table: table)
        if let existing = tabs.first(where: { $0.kind == kind }) {
            activeTabID = existing.id
            inspectTable(connection: connection, database: database, schema: schema, table: table)
            return
        }
        let subtitle = schema.map { "\(connection.name) · \(database).\($0)" } ?? "\(connection.name) · \(database)"
        let tab = HerdyDBTab(
            title: table,
            subtitle: subtitle,
            engine: connection.engine,
            kind: kind
        )
        tabs.append(tab)
        activeTabID = tab.id
        inspectTable(connection: connection, database: database, schema: schema, table: table)
        Task {
            await loadTableData(tabID: tab.id, connection: connection, database: database, schema: schema, table: table)
        }
    }

    public func openTableDesigner(connection: DatabaseConnectionConfig, database: String, schema: String?, table: String?) {
        let kind = HerdyDBTabKind.tableDesign(connectionID: connection.id, database: database, schema: schema, table: table)
        if let existing = tabs.first(where: { $0.kind == kind }) {
            activeTabID = existing.id
            return
        }
        let title = table.map { "Design: \($0)" } ?? "New Table"
        let subtitle = schema.map { "\(connection.name) · \(database).\($0)" } ?? "\(connection.name) · \(database)"
        let tab = HerdyDBTab(title: title, subtitle: subtitle, engine: connection.engine, kind: kind)
        tabs.append(tab)
        activeTabID = tab.id
        if let table {
            Task {
                await loadTableDesign(tabID: tab.id, connection: connection, database: database, schema: schema, table: table)
            }
        }
    }

    public func openNewQuery(connection: DatabaseConnectionConfig? = nil, database: String? = nil, schema: String? = nil, initialSQL: String = "") {
        let targetConn = connection
            ?? activeTab.flatMap { self.connection(for: $0.connectionID) }
            ?? selectedConnectionID.flatMap { self.connection(for: $0) }
            ?? allConnections.first(where: { $0.engine.isRelational })

        guard let conn = targetConn else {
            errorBanner = "Add or select a MySQL/PostgreSQL connection first."
            return
        }

        if conn.engine == .redis {
            openConsole(connection: conn)
            return
        }

        let targetDB = database
            ?? databasesByConnection[conn.id]?.first(where: { $0 == conn.defaultDatabase })
            ?? databasesByConnection[conn.id]?.first
            ?? conn.defaultDatabase

        let queryNumber = tabs.filter {
            if case .sqlQuery = $0.kind { return true }
            return false
        }.count + 1

        let kind = HerdyDBTabKind.sqlQuery(connectionID: conn.id, database: targetDB, schema: schema)
        let tab = HerdyDBTab(
            title: "Query \(queryNumber)",
            subtitle: "\(conn.name)\(targetDB.isEmpty ? "" : " · \(targetDB)")",
            engine: conn.engine,
            kind: kind
        )
        let state = sqlQueryState(for: tab.id, connectionID: conn.id, database: targetDB, schema: schema)
        state.sqlText = initialSQL.isEmpty ? "-- \(conn.name)\nSELECT 1;\n" : initialSQL
        tabs.append(tab)
        activeTabID = tab.id
    }

    public func openRedisWorkspace(connection: DatabaseConnectionConfig, dbIndex: Int = 0, mode: RedisWorkspaceMode = .allKeys) {
        let kind = HerdyDBTabKind.redisWorkspace(connectionID: connection.id, dbIndex: dbIndex)
        if let existing = tabs.first(where: { $0.kind == kind }) {
            activeTabID = existing.id
            let state = redisWorkspaceState(for: existing.id, dbIndex: dbIndex)
            state.mode = mode
            Task {
                await reloadRedisWorkspace(tabID: existing.id, connection: connection)
            }
            return
        }
        let tab = HerdyDBTab(
            title: "db\(dbIndex)",
            subtitle: "\(connection.name) · Redis",
            engine: .redis,
            kind: kind
        )
        let state = redisWorkspaceState(for: tab.id, dbIndex: dbIndex)
        state.mode = mode
        tabs.append(tab)
        activeTabID = tab.id
        Task {
            await reloadRedisWorkspace(tabID: tab.id, connection: connection)
        }
    }

    public func openConsole(connection: DatabaseConnectionConfig? = nil, database: String? = nil, redisDB: Int = 0) {
        let targetConn = connection
            ?? activeTab.flatMap { self.connection(for: $0.connectionID) }
            ?? selectedConnectionID.flatMap { self.connection(for: $0) }
            ?? allConnections.first

        guard let conn = targetConn else { return }
        let targetDB = database ?? databasesByConnection[conn.id]?.first ?? conn.defaultDatabase
        let tab = HerdyDBTab(
            title: "Console · \(conn.name)",
            subtitle: conn.engine == .redis ? "db\(redisDB)" : targetDB,
            engine: conn.engine,
            kind: .console(connectionID: conn.id, database: targetDB, redisDB: redisDB)
        )
        _ = consoleState(for: tab.id, database: targetDB, redisDB: redisDB)
        tabs.append(tab)
        activeTabID = tab.id
    }

    public func openExportSheet(
        connection: DatabaseConnectionConfig? = nil,
        database: String? = nil,
        schema: String? = nil,
        tables: [String] = []
    ) {
        guard let conn = resolveRelationalConnection(explicit: connection) else {
            errorBanner = "Select or connect to a MySQL or PostgreSQL database first."
            return
        }
        let context = resolveDatabaseContext(for: conn, explicitDatabase: database, explicitSchema: schema)
        exportRequest = DBTransferRequest(
            connection: conn,
            database: context.database,
            schema: context.schema,
            tables: tables
        )
    }

    public func openImportSheet(
        connection: DatabaseConnectionConfig? = nil,
        database: String? = nil
    ) {
        guard let conn = resolveRelationalConnection(explicit: connection) else {
            errorBanner = "Select or connect to a MySQL or PostgreSQL database first."
            return
        }
        let context = resolveDatabaseContext(for: conn, explicitDatabase: database, explicitSchema: nil)
        importRequest = DBTransferRequest(
            connection: conn,
            database: context.database,
            schema: nil,
            tables: []
        )
    }

    public func performExport(
        connection: DatabaseConnectionConfig,
        options: DatabaseExportOptions
    ) async throws -> DatabaseTransferResult {
        let result = try await dbManager.dump.exportDatabase(connection, options: options)
        lastDurationMs = result.durationMs
        statusMessage = result.summary
        return result
    }

    public func performImport(
        connection: DatabaseConnectionConfig,
        options: DatabaseImportOptions
    ) async throws -> DatabaseTransferResult {
        let result = try await dbManager.dump.importDatabase(connection, options: options)
        lastDurationMs = result.durationMs
        statusMessage = result.summary

        // Refresh database, schema, and object lists so newly imported tables appear immediately
        if connectedIDs.contains(connection.id) {
            switch connection.engine {
            case .mysql:
                if let dbs = try? await dbManager.mysql.listDatabases(connection) {
                    databasesByConnection[connection.id] = dbs
                }
                try? await loadObjects(connection: connection, database: options.database, schema: nil)
            case .postgresql:
                if let dbs = try? await dbManager.postgresql.listDatabases(connection) {
                    databasesByConnection[connection.id] = dbs
                }
                if let schemas = try? await dbManager.postgresql.listSchemas(connection, database: options.database) {
                    schemasByConnDB["\(connection.id)::\(options.database)"] = schemas
                    let targetSchema = schemas.first(where: { $0 == "public" }) ?? schemas.first ?? "public"
                    try? await loadObjects(connection: connection, database: options.database, schema: targetSchema)
                }
            case .redis:
                break
            }
        }
        return result
    }

    private func resolveRelationalConnection(explicit: DatabaseConnectionConfig?) -> DatabaseConnectionConfig? {
        if let explicit, explicit.engine.isRelational {
            return explicit
        }
        if let active = activeTab,
           let conn = connection(for: active.connectionID),
           conn.engine.isRelational {
            return conn
        }
        if let selectedID = selectedConnectionID,
           let conn = connection(for: selectedID),
           conn.engine.isRelational {
            return conn
        }
        return allConnections.first(where: { $0.engine.isRelational && connectedIDs.contains($0.id) })
            ?? allConnections.first(where: { $0.engine.isRelational })
    }

    private func resolveDatabaseContext(
        for conn: DatabaseConnectionConfig,
        explicitDatabase: String?,
        explicitSchema: String?
    ) -> (database: String?, schema: String?) {
        var db = explicitDatabase
        var schema = explicitSchema

        if db == nil, let active = activeTab, active.connectionID == conn.id {
            switch active.kind {
            case .objects(_, let tabDB, let tabSchema),
                 .relationshipDiagram(_, let tabDB, let tabSchema),
                 .tableData(_, let tabDB, let tabSchema, _),
                 .tableDesign(_, let tabDB, let tabSchema, _):
                db = tabDB
                schema = schema ?? tabSchema
            case .sqlQuery(_, let tabDB, let tabSchema):
                db = tabDB
                schema = schema ?? tabSchema
            case .console(_, let tabDB, _):
                db = tabDB
            case .redisWorkspace:
                break
            }
        }

        if db == nil || db?.isEmpty == true {
            let dbs = databasesByConnection[conn.id] ?? []
            db = dbs.first(where: { $0 == conn.defaultDatabase })
                ?? dbs.first(where: { !["information_schema", "performance_schema", "mysql", "sys"].contains($0) })
                ?? dbs.first
                ?? (conn.defaultDatabase.isEmpty ? nil : conn.defaultDatabase)
        }
        return (db, schema)
    }

    public func openCreateTableForCurrentContext() {
        guard let active = activeTab, let conn = connection(for: active.connectionID), conn.engine.isRelational else {
            if let conn = selectedConnectionID.flatMap({ connection(for: $0) }), conn.engine.isRelational {
                let db = databasesByConnection[conn.id]?.first ?? conn.defaultDatabase
                openTableDesigner(connection: conn, database: db, schema: conn.engine == .postgresql ? "public" : nil, table: nil)
            }
            return
        }
        switch active.kind {
        case .objects(_, let db, let sc),
             .tableData(_, let db, let sc, _),
             .tableDesign(_, let db, let sc, _):
            openTableDesigner(connection: conn, database: db, schema: sc, table: nil)
        case .sqlQuery(_, let db, let sc):
            let resolvedDB = db ?? databasesByConnection[conn.id]?.first ?? conn.defaultDatabase
            openTableDesigner(connection: conn, database: resolvedDB, schema: sc ?? (conn.engine == .postgresql ? "public" : nil), table: nil)
        default:
            break
        }
    }

    public func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: idx)
        relationshipDiagramStates.removeValue(forKey: id)?.loadTask?.cancel()
        tableDataStates.removeValue(forKey: id)
        tableDesignStates.removeValue(forKey: id)
        sqlQueryStates.removeValue(forKey: id)
        redisWorkspaceStates.removeValue(forKey: id)
        consoleStates.removeValue(forKey: id)

        if activeTabID == id {
            if tabs.isEmpty {
                activeTabID = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                activeTabID = tabs[nextIdx].id
            }
        }
    }

    public func closeActiveTab() {
        if let activeTabID {
            closeTab(activeTabID)
        }
    }

    public func selectNextTab() {
        guard tabs.count > 1, let activeTabID, let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        self.activeTabID = tabs[(idx + 1) % tabs.count].id
    }

    public func selectPreviousTab() {
        guard tabs.count > 1, let activeTabID, let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        self.activeTabID = tabs[(idx - 1 + tabs.count) % tabs.count].id
    }

    // MARK: - Data Grid Actions

    public func loadTableData(
        tabID: UUID,
        connection: DatabaseConnectionConfig,
        database: String,
        schema: String?,
        table: String
    ) async {
        let state = tableDataState(for: tabID)
        state.isLoading = true
        state.errorMessage = nil

        do {
            let page: TableDataPage
            switch connection.engine {
            case .mysql:
                page = try await dbManager.mysql.fetchTablePage(
                    connection,
                    database: database,
                    table: table,
                    filters: state.filters,
                    sorts: state.sorts,
                    limit: state.limit,
                    offset: state.offset
                )
            case .postgresql:
                page = try await dbManager.postgresql.fetchTablePage(
                    connection,
                    database: database,
                    schema: schema ?? "public",
                    table: table,
                    filters: state.filters,
                    sorts: state.sorts,
                    limit: state.limit,
                    offset: state.offset
                )
            case .redis:
                return
            }
            state.page = page
            state.clearPendingChanges()
            state.isLoading = false
            lastDurationMs = page.durationMs
            statusMessage = "\(table): \(page.rows.count) of \(page.totalCount) rows"
        } catch {
            state.isLoading = false
            state.errorMessage = error.localizedDescription
            errorBanner = error.localizedDescription
        }
    }

    public func applyTableMutations(
        tabID: UUID,
        connection: DatabaseConnectionConfig,
        database: String,
        schema: String?,
        table: String
    ) async {
        let state = tableDataState(for: tabID)
        guard let page = state.page, state.hasPendingChanges else { return }

        state.isApplying = true
        state.errorMessage = nil

        var mutations: [TableRowMutation] = []

        func buildWhereColumns(forRow row: [SQLCellValue]) -> [String: SQLCellValue] {
            let pkNames = Set(page.columnSchemas.filter(\.isPrimaryKey).map(\.name))
            var whereMap: [String: SQLCellValue] = [:]
            for (colIdx, colName) in page.columns.enumerated() {
                if !pkNames.isEmpty && !pkNames.contains(colName) { continue }
                let val = colIdx < row.count ? row[colIdx] : .null
                whereMap[colName] = val
            }
            if whereMap.isEmpty {
                for (colIdx, colName) in page.columns.enumerated() {
                    whereMap[colName] = colIdx < row.count ? row[colIdx] : .null
                }
            }
            return whereMap
        }

        // Deletes (highest index order safe)
        for rowIdx in state.deletedRowIndices.sorted(by: >) where rowIdx < page.rows.count {
            mutations.append(.delete(whereColumns: buildWhereColumns(forRow: page.rows[rowIdx])))
        }

        // Updates
        for (rowIdx, colEdits) in state.modifiedCells where !state.deletedRowIndices.contains(rowIdx) && rowIdx < page.rows.count {
            var setValues: [String: SQLCellValue] = [:]
            for (colIdx, newVal) in colEdits where colIdx < page.columns.count {
                setValues[page.columns[colIdx]] = newVal
            }
            if !setValues.isEmpty {
                mutations.append(.update(whereColumns: buildWhereColumns(forRow: page.rows[rowIdx]), setValues: setValues))
            }
        }

        // Inserts
        for newRow in state.insertedRows {
            var values: [String: SQLCellValue] = [:]
            for (colIdx, colName) in page.columns.enumerated() where colIdx < newRow.count {
                let schemaItem = page.columnSchemas.first(where: { $0.name == colName })
                let cell = newRow[colIdx]
                if cell.isNull && (schemaItem?.isAutoIncrement == true || schemaItem?.defaultValue != nil) {
                    continue
                }
                values[colName] = cell
            }
            if !values.isEmpty {
                mutations.append(.insert(values: values))
            }
        }

        do {
            let count: Int
            switch connection.engine {
            case .mysql:
                count = try await dbManager.mysql.applyMutations(connection, database: database, table: table, mutations: mutations)
            case .postgresql:
                count = try await dbManager.postgresql.applyMutations(connection, database: database, schema: schema ?? "public", table: table, mutations: mutations)
            case .redis:
                return
            }
            state.isApplying = false
            statusMessage = "Applied \(count) change(s) to \(table)"
            await loadTableData(tabID: tabID, connection: connection, database: database, schema: schema, table: table)
        } catch {
            state.isApplying = false
            state.errorMessage = error.localizedDescription
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Table Designer Actions

    public func loadTableDesign(
        tabID: UUID,
        connection: DatabaseConnectionConfig,
        database: String,
        schema: String?,
        table: String
    ) async {
        let state = tableDesignState(for: tabID, tableName: table)
        state.isLoading = true
        state.errorMessage = nil
        do {
            let structure: TableStructure
            switch connection.engine {
            case .mysql:
                structure = try await dbManager.mysql.inspectTableStructure(connection, database: database, table: table)
            case .postgresql:
                structure = try await dbManager.postgresql.inspectTableStructure(connection, database: database, schema: schema ?? "public", table: table)
            case .redis:
                return
            }
            state.existingStructure = structure
            state.drafts = structure.columns.map { col in
                TableColumnDraft(
                    name: col.name,
                    dataType: col.dataType,
                    length: "",
                    nullable: col.nullable,
                    isPrimaryKey: col.isPrimaryKey,
                    isAutoIncrement: col.isAutoIncrement,
                    defaultValue: col.defaultValue ?? "",
                    comment: col.comment ?? ""
                )
            }
            state.isLoading = false
        } catch {
            state.isLoading = false
            state.errorMessage = error.localizedDescription
        }
    }

    public func applyNewTableDesign(
        tabID: UUID,
        connection: DatabaseConnectionConfig,
        database: String,
        schema: String?
    ) async {
        let state = tableDesignState(for: tabID, tableName: nil)
        let ddl = SQLDialectHelper.buildCreateTableDDL(
            table: state.tableNameInput,
            schema: schema,
            engine: connection.engine,
            columns: state.drafts
        )
        state.isApplying = true
        state.errorMessage = nil
        do {
            switch connection.engine {
            case .mysql:
                _ = try await dbManager.mysql.executeSQL(connection, database: database, sql: ddl)
            case .postgresql:
                _ = try await dbManager.postgresql.executeSQL(connection, database: database, sql: ddl)
            case .redis:
                return
            }
            state.isApplying = false
            state.isNewTable = false
            state.statusMessage = "Table '\(state.tableNameInput)' created."
            try? await loadObjects(connection: connection, database: database, schema: schema)
            await loadTableDesign(tabID: tabID, connection: connection, database: database, schema: schema, table: state.tableNameInput)
        } catch {
            state.isApplying = false
            state.errorMessage = error.localizedDescription
        }
    }

    // MARK: - SQL Query Execution

    public func runQuery(tabID: UUID, selectedOnly: Bool = false, explain: Bool = false) async {
        guard let state = sqlQueryStates[tabID],
              let conn = connection(for: state.selectedConnectionID) else { return }

        let sqlToRun: String
        if selectedOnly && !state.selectedSQLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sqlToRun = state.selectedSQLText
        } else {
            sqlToRun = state.sqlText
        }

        let trimmed = sqlToRun.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        state.isRunning = true
        let db = state.selectedDatabase.isEmpty ? nil : state.selectedDatabase

        do {
            if explain {
                let exp: QueryExecutionResult
                switch conn.engine {
                case .mysql:
                    exp = try await dbManager.mysql.explainSQL(conn, database: db, sql: trimmed)
                case .postgresql:
                    exp = try await dbManager.postgresql.explainSQL(conn, database: db, sql: trimmed)
                case .redis:
                    return
                }
                state.explainResult = exp
                state.activeBottomSubtab = 2
                state.messages.append("EXPLAIN completed in \(String(format: "%.1f", exp.durationMs)) ms")
                lastDurationMs = exp.durationMs
                state.isRunning = false
                return
            }

            let results: [QueryExecutionResult]
            switch conn.engine {
            case .mysql:
                results = try await dbManager.mysql.executeSQL(conn, database: db, sql: trimmed)
            case .postgresql:
                results = try await dbManager.postgresql.executeSQL(conn, database: db, sql: trimmed)
            case .redis:
                return
            }

            let pinned = state.resultTabs.filter(\.isPinned)
            var newResultTabs = pinned
            for (idx, res) in results.enumerated() where !res.columns.isEmpty {
                let item = QueryResultTabItem(title: "Result \(idx + 1)", isPinned: false, result: res)
                newResultTabs.append(item)
            }
            state.resultTabs = newResultTabs
            if let firstUnpinned = newResultTabs.last(where: { !$0.isPinned }) ?? newResultTabs.first {
                state.activeResultID = firstUnpinned.id
                state.activeBottomSubtab = 0
            } else {
                state.activeBottomSubtab = 1
            }

            let totalDuration = results.first?.durationMs ?? 0
            let msgSummary = results.compactMap(\.message).joined(separator: " | ")
            state.messages.append("[\(Date().formatted(date: .omitted, time: .standard))] OK (\(String(format: "%.1f", totalDuration)) ms): \(msgSummary)")
            lastDurationMs = totalDuration
            statusMessage = msgSummary.isEmpty ? "Query finished" : msgSummary
            queryHistory.insert(DBQueryHistoryEntry(
                timestamp: Date(),
                connectionName: conn.name,
                database: db,
                sql: trimmed,
                durationMs: totalDuration,
                succeeded: true,
                message: msgSummary
            ), at: 0)
            if queryHistory.count > 100 { queryHistory.removeLast(queryHistory.count - 100) }
            state.isRunning = false
        } catch {
            state.isRunning = false
            state.activeBottomSubtab = 1
            state.messages.append("[\(Date().formatted(date: .omitted, time: .standard))] ERROR: \(error.localizedDescription)")
            queryHistory.insert(DBQueryHistoryEntry(
                timestamp: Date(),
                connectionName: conn.name,
                database: db,
                sql: trimmed,
                durationMs: 0,
                succeeded: false,
                message: error.localizedDescription
            ), at: 0)
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Redis Workspace Actions

    public func reloadRedisWorkspace(tabID: UUID, connection: DatabaseConnectionConfig, appendMore: Bool = false) async {
        let state = redisWorkspaceState(for: tabID, dbIndex: 0)
        state.isLoading = true
        state.errorMessage = nil

        do {
            let cursor = appendMore ? state.nextCursor : "0"
            let scanRes = try await dbManager.redis.scanKeys(
                connection,
                db: state.dbIndex,
                pattern: state.pattern,
                cursor: cursor,
                count: 250,
                typeFilter: state.typeFilter
            )
            if appendMore {
                var existing = Dictionary(uniqueKeysWithValues: state.keys.map { ($0.key, $0) })
                for k in scanRes.keys { existing[k.key] = k }
                state.keys = existing.values.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            } else {
                state.keys = scanRes.keys.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            }
            state.nextCursor = scanRes.nextCursor

            let info = try await dbManager.redis.fetchServerInfo(connection)
            state.serverInfo = info
            redisServerInfoByConnection[connection.id] = info
            redisDatabasesByConnection[connection.id] = info.databases

            state.cacheGroups = RedisCacheQueueAnalyzer.analyzeCacheGroups(keys: state.keys)
            state.queues = try await RedisCacheQueueAnalyzer.loadQueueSummaries(
                client: dbManager.redis,
                config: connection,
                db: state.dbIndex
            )
            if let currentQueue = state.selectedQueue,
               let refreshedQueue = state.queues.first(where: { $0.baseKey == currentQueue.baseKey }) {
                state.selectedQueue = refreshedQueue
                await loadQueueJobs(tabID: tabID, connection: connection, queue: refreshedQueue)
            } else if let firstQueue = state.queues.first {
                state.selectedQueue = firstQueue
                await loadQueueJobs(tabID: tabID, connection: connection, queue: firstQueue)
            } else {
                state.queueJobs = []
            }

            state.isLoading = false
            statusMessage = "Redis db\(state.dbIndex): \(state.keys.count) key(s) loaded"
        } catch {
            state.isLoading = false
            state.errorMessage = error.localizedDescription
            errorBanner = error.localizedDescription
        }
    }

    public func loadRedisKeyDetail(tabID: UUID, connection: DatabaseConnectionConfig, key: String) async {
        let state = redisWorkspaceState(for: tabID, dbIndex: 0)
        state.selectedKeyName = key
        state.isLoadingDetail = true
        do {
            let detail = try await dbManager.redis.fetchKeyDetail(connection, db: state.dbIndex, key: key)
            state.selectedKeyDetail = detail
            state.isLoadingDetail = false
            inspectorTarget = .redisKey(connectionID: connection.id, dbIndex: state.dbIndex, key: key)
            inspectedRedisKey = detail
        } catch {
            state.isLoadingDetail = false
            state.errorMessage = error.localizedDescription
        }
    }

    public func loadQueueJobs(tabID: UUID, connection: DatabaseConnectionConfig, queue: RedisQueueSummary) async {
        let state = redisWorkspaceState(for: tabID, dbIndex: 0)
        state.selectedQueue = queue
        do {
            state.queueJobs = try await RedisCacheQueueAnalyzer.loadQueueJobs(
                client: dbManager.redis,
                config: connection,
                db: state.dbIndex,
                queue: queue,
                bucket: state.selectedBucket
            )
            state.selectedJob = state.queueJobs.first
        } catch {
            state.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Inspector & Refresh

    public func inspectTable(connection: DatabaseConnectionConfig, database: String, schema: String?, table: String) {
        let target = DBInspectorTarget.table(connectionID: connection.id, database: database, schema: schema, table: table)
        if tableInspection?.target == target, inspectorTarget == target { return }

        tableInspection?.task.cancel()
        if inspectorTarget != target {
            inspectedTableStructure = nil
            inspectorTarget = target
        }

        let task = Task {
            defer {
                if !Task.isCancelled { tableInspection = nil }
            }
            do {
                let structure: TableStructure
                switch connection.engine {
                case .mysql:
                    structure = try await dbManager.mysql.inspectTableStructure(connection, database: database, table: table)
                case .postgresql:
                    structure = try await dbManager.postgresql.inspectTableStructure(connection, database: database, schema: schema ?? "public", table: table)
                case .redis:
                    return
                }
                guard !Task.isCancelled, inspectorTarget == target else { return }
                inspectedTableStructure = structure
            } catch {
                // Non-fatal in inspector
            }
        }
        tableInspection = (target, task)
    }

    public func refreshActive() {
        guard let tab = activeTab, let conn = connection(for: tab.connectionID) else {
            if let connID = selectedConnectionID, let conn = connection(for: connID) {
                Task { await connect(conn, openDefaultTab: false) }
            }
            return
        }

        Task {
            switch tab.kind {
            case .objects(_, let db, let sc):
                try? await loadObjects(connection: conn, database: db, schema: sc)
            case .relationshipDiagram(_, let db, let sc):
                loadRelationshipDiagram(tabID: tab.id, connection: conn, database: db, schema: sc)
            case .tableData(_, let db, let sc, let tbl):
                await loadTableData(tabID: tab.id, connection: conn, database: db, schema: sc, table: tbl)
            case .tableDesign(_, let db, let sc, let tbl):
                if let tbl {
                    await loadTableDesign(tabID: tab.id, connection: conn, database: db, schema: sc, table: tbl)
                }
            case .redisWorkspace:
                await reloadRedisWorkspace(tabID: tab.id, connection: conn)
            case .sqlQuery, .console:
                await connect(conn, openDefaultTab: false)
            }
        }
    }

    public func openTerminalCLI(for connection: DatabaseConnectionConfig) {
        if let svcID = connection.managedServiceID,
           let inst = appViewModel?.managedServices.first(where: { $0.id == svcID }) {
            appViewModel?.openServiceCLI(inst)
            return
        }
        if connection.usesSSHTunnel {
            statusMessage = "Opening SSH tunnel for CLI..."
            Task {
                do {
                    let resolved = try await openTunnelForCLI(connection)
                    launchCLIInTerminal(for: resolved)
                    statusMessage = "Opened CLI via SSH tunnel (:\(resolved.port))"
                } catch {
                    errorBanner = error.localizedDescription
                    statusMessage = "SSH tunnel failed"
                }
            }
            return
        }
        launchCLIInTerminal(for: connection)
    }

    private func launchCLIInTerminal(for connection: DatabaseConnectionConfig) {
        if let appViewModel {
            appViewModel.openDatabaseConnectionCLI(connection)
            return
        }
        let cmd = ServiceCatalog.cliCommand(for: connection)
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\" to activate\ntell application \"Terminal\" to do script \"\(escaped)\""
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try? proc.run()
    }
}
