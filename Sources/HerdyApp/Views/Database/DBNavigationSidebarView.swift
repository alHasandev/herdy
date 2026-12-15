import HerdyCore
import SwiftUI

struct DBNavigationSidebarView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel

    private var filteredManaged: [DatabaseConnectionConfig] {
        filterConnections(dbViewModel.managedConnections)
    }

    private var filteredDetected: [DatabaseConnectionConfig] {
        filterConnections(dbViewModel.detectedConnections)
    }

    private var filteredCustom: [DatabaseConnectionConfig] {
        filterConnections(dbViewModel.customConnections)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Engine Filter Pills + Collapse All
            HStack(spacing: 4) {
                EngineFilterPill(label: "All", selected: dbViewModel.engineFilter == nil) {
                    dbViewModel.engineFilter = nil
                }
                ForEach(DatabaseEngine.allCases) { eng in
                    EngineFilterPill(label: eng.shortName, selected: dbViewModel.engineFilter == eng) {
                        dbViewModel.engineFilter = eng
                    }
                }
                Spacer()
                Button {
                    dbViewModel.expandedNodeIDs.removeAll()
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Collapse All")
            }
            .padding(.horizontal, 10)
            .frame(height: DBPaneLayout.headerHeight)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    // Section 1: Herdy Managed Services
                    SectionHeaderRow(title: "HERDY SERVICES", trailingIcon: nil, trailingAction: nil)
                    if filteredManaged.isEmpty {
                        Text("No MySQL, PostgreSQL, or Redis services added in Herdy yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(filteredManaged) { conn in
                            ConnectionTreeNodeView(dbViewModel: dbViewModel, connection: conn)
                        }
                    }

                    Divider().padding(.vertical, 6)

                    // Section 2: Active Local Databases Detected on Host
                    SectionHeaderRow(
                        title: "DETECTED LOCAL",
                        trailingIcon: "arrow.clockwise",
                        trailingAction: {
                            dbViewModel.appViewModel?.refreshDetectedLocalDatabases()
                        }
                    )
                    if filteredDetected.isEmpty {
                        Text("No external MySQL, PostgreSQL, or Redis listeners detected.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(filteredDetected) { conn in
                            ConnectionTreeNodeView(dbViewModel: dbViewModel, connection: conn)
                        }
                    }

                    Divider().padding(.vertical, 6)

                    // Section 3: Custom Connections
                    SectionHeaderRow(
                        title: "SAVED CONNECTIONS",
                        trailingIcon: "plus",
                        trailingAction: {
                            dbViewModel.editingConnection = nil
                            dbViewModel.showConnectionSheet = true
                        }
                    )
                    if filteredCustom.isEmpty {
                        Text("Click + to save an external MySQL, PostgreSQL, or Redis connection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(filteredCustom) { conn in
                            ConnectionTreeNodeView(dbViewModel: dbViewModel, connection: conn)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Divider()

            // Bottom Filter Box (Navicat Filter Navigation Pane)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter connections & tables", text: $dbViewModel.sidebarFilterText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !dbViewModel.sidebarFilterText.isEmpty {
                    Button {
                        dbViewModel.sidebarFilterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private func filterConnections(_ items: [DatabaseConnectionConfig]) -> [DatabaseConnectionConfig] {
        items.filter { conn in
            if let filter = dbViewModel.engineFilter, conn.engine != filter {
                return false
            }
            let q = dbViewModel.sidebarFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            if conn.name.lowercased().contains(q) || conn.engine.displayName.lowercased().contains(q) {
                return true
            }
            if let dbs = dbViewModel.databasesByConnection[conn.id], dbs.contains(where: { $0.lowercased().contains(q) }) {
                return true
            }
            return false
        }
    }
}

private struct ConnectionTreeNodeView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig

    private var nodeID: String { "conn:\(connection.id)" }
    private var isExpanded: Bool { dbViewModel.expandedNodeIDs.contains(nodeID) }
    private var isConnected: Bool { dbViewModel.connectedIDs.contains(connection.id) }
    private var isConnecting: Bool { dbViewModel.connectingIDs.contains(connection.id) }
    private var isRunningManaged: Bool? { dbViewModel.isServiceRunning(for: connection) }

    private var engineTint: Color {
        switch connection.engine {
        case .mysql: return .blue
        case .postgresql: return .indigo
        case .redis: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(action: selectAndToggle) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)

                    Image(systemName: connection.engine.symbolName)
                        .font(.caption)
                        .foregroundStyle(isConnected ? engineTint : .secondary)

                    Text(connection.name)
                        .font(.callout.weight(isConnected ? .semibold : .regular))
                        .lineLimit(1)

                    if let ssh = connection.sshTunnel, ssh.isActive {
                        let activePort = dbViewModel.activeSSHTunnelPorts[connection.id]
                        Text("SSH")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.teal.opacity(0.16))
                            .foregroundStyle(.teal)
                            .clipShape(Capsule())
                            .help(
                                activePort.map { "SSH tunnel active via \(ssh.summaryLabel) (127.0.0.1:\($0))" }
                                    ?? "SSH tunnel via \(ssh.summaryLabel)"
                            )
                    }

                    Spacer()

                    ZStack {
                        if isConnecting {
                            ProgressView().controlSize(.mini)
                        } else if let running = isRunningManaged {
                            Circle()
                                .fill(isConnected ? Color.green : (running ? Color.mint : Color.secondary.opacity(0.35)))
                                .frame(width: 7, height: 7)
                                .help(isConnected ? "Connected" : (running ? "Service Running (click to connect)" : "Service Stopped"))
                        } else if isConnected {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7, height: 7)
                        }
                    }
                    .frame(width: 14, height: 14)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    dbViewModel.selectedConnectionID == connection.id ? Color.accentColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sidebarClick(single: selectAndToggle, double: selectAndToggle)
            .contextMenu {
                connectionContextMenu
            }

            if isExpanded && isConnected {
                expandedChildren
                    .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var expandedChildren: some View {
        switch connection.engine {
        case .mysql:
            let dbs = dbViewModel.databasesByConnection[connection.id] ?? []
            ForEach(dbs, id: \.self) { db in
                MySQLDatabaseNodeView(dbViewModel: dbViewModel, connection: connection, database: db)
            }

        case .postgresql:
            let dbs = dbViewModel.databasesByConnection[connection.id] ?? []
            ForEach(dbs, id: \.self) { db in
                PostgresDatabaseNodeView(dbViewModel: dbViewModel, connection: connection, database: db)
            }

        case .redis:
            VStack(alignment: .leading, spacing: 2) {
                SidebarQuickButton(title: "All Keys", systemImage: "key.fill", tint: .red) {
                    dbViewModel.openRedisWorkspace(connection: connection, dbIndex: connection.redisDB, mode: .allKeys)
                }
                SidebarQuickButton(title: "Cache Inspector", systemImage: "bolt.shield.fill", tint: .orange) {
                    dbViewModel.openRedisWorkspace(connection: connection, dbIndex: connection.redisDB, mode: .cache)
                }
                SidebarQuickButton(title: "Queue Inspector", systemImage: "tray.2.fill", tint: .purple) {
                    dbViewModel.openRedisWorkspace(connection: connection, dbIndex: connection.redisDB, mode: .queues)
                }

                let dbs = (dbViewModel.redisDatabasesByConnection[connection.id] ?? [])
                    .filter { dbViewModel.showEmptyRedisDBs || $0.keyCount > 0 || $0.dbIndex == 0 }
                ForEach(dbs) { db in
                    HStack(spacing: 6) {
                        Image(systemName: "cylinder")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("db\(db.dbIndex)")
                            .font(.caption.monospaced())
                        Spacer()
                        Text("\(db.keyCount)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dbViewModel.openRedisWorkspace(connection: connection, dbIndex: db.dbIndex, mode: .allKeys)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var connectionContextMenu: some View {
        if let running = isRunningManaged {
            if running {
                Button("Stop Herdy Service") {
                    dbViewModel.stopManagedService(connection)
                }
            } else {
                Button("Start Service & Connect") {
                    dbViewModel.startAndConnectManagedService(connection)
                }
            }
            Divider()
        }

        if isConnected {
            Button("Refresh") {
                Task { await dbViewModel.connect(connection, openDefaultTab: false) }
            }
            Button("Disconnect") {
                dbViewModel.disconnect(connection.id)
            }
        } else {
            Button("Connect") {
                Task { await dbViewModel.connect(connection, openDefaultTab: true) }
            }
        }

        if connection.engine.isRelational {
            Button("New Query") {
                dbViewModel.openNewQuery(connection: connection)
            }
            if isConnected {
                Button("New Database…") {
                    dbViewModel.createDatabaseConnection = connection
                }
                Divider()
                Button("Export Database…") {
                    dbViewModel.openExportSheet(connection: connection)
                }
                Button("Import SQL / Dump…") {
                    dbViewModel.openImportSheet(connection: connection)
                }
            }
        } else {
            Toggle("Show Empty Databases", isOn: $dbViewModel.showEmptyRedisDBs)
        }

        Button("Open Console") {
            dbViewModel.openConsole(connection: connection)
        }

        if dbViewModel.isDetectedConnection(connection),
           let det = dbViewModel.detectedService(for: connection.id) {
            Divider()
            Button("Save to Saved Connections…") {
                dbViewModel.prepareSaveDetectedConnection(det)
            }
        } else if !connection.isManagedByHerdy {
            Divider()
            Button("Edit Connection…") {
                dbViewModel.editingConnection = connection
                dbViewModel.showConnectionSheet = true
            }
            Button("Delete Connection", role: .destructive) {
                dbViewModel.disconnect(connection.id)
                dbViewModel.deleteSSHCredentials(for: connection.id)
                dbViewModel.appViewModel?.deleteDatabaseConnection(id: connection.id)
            }
        }
    }

    private func selectAndToggle() {
        dbViewModel.selectedConnectionID = connection.id
        dbViewModel.inspectorTarget = .connection(connection.id)
        dbViewModel.clickedSidebarObject = nil

        if isConnected && isExpanded {
            dbViewModel.expandedNodeIDs.remove(nodeID)
        } else {
            dbViewModel.expandedNodeIDs.insert(nodeID)
            if !isConnected && !isConnecting {
                if isRunningManaged == false {
                    dbViewModel.startAndConnectManagedService(connection)
                } else {
                    Task { await dbViewModel.connect(connection, openDefaultTab: true) }
                }
            }
        }
    }
}

private struct MySQLDatabaseNodeView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let database: String

    private var nodeID: String { "db:\(connection.id)::\(database)" }
    private var isExpanded: Bool { dbViewModel.expandedNodeIDs.contains(nodeID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            DatabaseDisclosureRow(
                title: database,
                systemImage: "cylinder.split.1x2",
                tint: .blue,
                isExpanded: isExpanded,
                isHighlighted: dbViewModel.isShowingObjects(connectionID: connection.id, database: database),
                toggle: toggleExpand
            ) {
                dbViewModel.expandedNodeIDs.insert(nodeID)
                dbViewModel.openObjectsTab(connection: connection, database: database, schema: nil)
            }
            .contextMenu {
                Button("Open Objects") {
                    dbViewModel.openObjectsTab(connection: connection, database: database, schema: nil)
                }
                Button("ER Diagram") {
                    dbViewModel.openRelationshipDiagram(connection: connection, database: database, schema: nil)
                }
                Button("New Query in \(database)") {
                    dbViewModel.openNewQuery(connection: connection, database: database)
                }
                Button("New Table…") {
                    dbViewModel.openTableDesigner(connection: connection, database: database, schema: nil, table: nil)
                }
                Divider()
                Button("Export Database…") {
                    dbViewModel.openExportSheet(connection: connection, database: database)
                }
                Button("Import SQL…") {
                    dbViewModel.openImportSheet(connection: connection, database: database)
                }
                Divider()
                Button("Refresh") {
                    Task { try? await dbViewModel.loadObjects(connection: connection, database: database, schema: nil) }
                }
            }

            if isExpanded {
                ObjectListSubtreeView(
                    dbViewModel: dbViewModel,
                    connection: connection,
                    database: database,
                    schema: nil
                )
                .padding(.leading, 16)
            }
        }
    }

    private func toggleExpand() {
        if isExpanded {
            dbViewModel.expandedNodeIDs.remove(nodeID)
        } else {
            dbViewModel.expandedNodeIDs.insert(nodeID)
            Task { try? await dbViewModel.loadObjects(connection: connection, database: database, schema: nil) }
        }
    }
}

private struct PostgresDatabaseNodeView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let database: String

    private var nodeID: String { "db:\(connection.id)::\(database)" }
    private var isExpanded: Bool { dbViewModel.expandedNodeIDs.contains(nodeID) }
    private var schemas: [String] {
        dbViewModel.schemasByConnDB["\(connection.id)::\(database)"] ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            DatabaseDisclosureRow(
                title: database,
                systemImage: "cylinder",
                tint: .indigo,
                isExpanded: isExpanded,
                isHighlighted: dbViewModel.isShowingObjects(connectionID: connection.id, database: database),
                toggle: toggleExpand
            ) {
                dbViewModel.expandedNodeIDs.insert(nodeID)
                Task {
                    try? await dbViewModel.loadSchemas(connection: connection, database: database)
                    let targetSchema = schemas.first(where: { $0 == "public" }) ?? schemas.first ?? "public"
                    dbViewModel.openObjectsTab(connection: connection, database: database, schema: targetSchema)
                }
            }
            .contextMenu {
                Button("Open Objects") {
                    Task {
                        try? await dbViewModel.loadSchemas(connection: connection, database: database)
                        let targetSchema = schemas.first(where: { $0 == "public" }) ?? schemas.first ?? "public"
                        dbViewModel.openObjectsTab(connection: connection, database: database, schema: targetSchema)
                    }
                }
                Button("New Query in \(database)") {
                    dbViewModel.openNewQuery(connection: connection, database: database)
                }
                Divider()
                Button("Export Database…") {
                    dbViewModel.openExportSheet(connection: connection, database: database)
                }
                Button("Import SQL / Dump…") {
                    dbViewModel.openImportSheet(connection: connection, database: database)
                }
            }

            if isExpanded {
                ForEach(schemas, id: \.self) { schema in
                    PostgresSchemaNodeView(
                        dbViewModel: dbViewModel,
                        connection: connection,
                        database: database,
                        schema: schema
                    )
                    .padding(.leading, 14)
                }
            }
        }
    }

    private func toggleExpand() {
        if isExpanded {
            dbViewModel.expandedNodeIDs.remove(nodeID)
        } else {
            dbViewModel.expandedNodeIDs.insert(nodeID)
            Task { try? await dbViewModel.loadSchemas(connection: connection, database: database) }
        }
    }
}

private struct PostgresSchemaNodeView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let database: String
    let schema: String

    private var nodeID: String { "schema:\(connection.id)::\(database)::\(schema)" }
    private var isExpanded: Bool { dbViewModel.expandedNodeIDs.contains(nodeID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            DatabaseDisclosureRow(
                title: schema,
                systemImage: "folder",
                tint: .secondary,
                isExpanded: isExpanded,
                verticalPadding: 2,
                toggle: toggleExpand
            ) {
                dbViewModel.expandedNodeIDs.insert(nodeID)
                dbViewModel.openObjectsTab(connection: connection, database: database, schema: schema)
            }
            .contextMenu {
                Button("Open Objects") {
                    dbViewModel.openObjectsTab(connection: connection, database: database, schema: schema)
                }
                Button("ER Diagram") {
                    dbViewModel.openRelationshipDiagram(connection: connection, database: database, schema: schema)
                }
                Button("New Query") {
                    dbViewModel.openNewQuery(connection: connection, database: database, schema: schema)
                }
                Button("New Table…") {
                    dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: nil)
                }
                Divider()
                Button("Export Schema…") {
                    dbViewModel.openExportSheet(connection: connection, database: database, schema: schema)
                }
            }

            if isExpanded {
                ObjectListSubtreeView(
                    dbViewModel: dbViewModel,
                    connection: connection,
                    database: database,
                    schema: schema
                )
                .padding(.leading, 14)
            }
        }
    }

    private func toggleExpand() {
        if isExpanded {
            dbViewModel.expandedNodeIDs.remove(nodeID)
        } else {
            dbViewModel.expandedNodeIDs.insert(nodeID)
            Task { try? await dbViewModel.loadObjects(connection: connection, database: database, schema: schema) }
        }
    }
}

private struct DatabaseDisclosureRow: View {
    let title: String
    let systemImage: String
    let tint: Color
    let isExpanded: Bool
    var isHighlighted = false
    var verticalPadding: CGFloat = 3
    let toggle: () -> Void
    let openObjects: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Image(systemName: systemImage)
                    .font(.caption2)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, verticalPadding)
            .background(
                isHighlighted ? Color.accentColor.opacity(0.22) : Color.clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sidebarClick(single: toggle, double: openObjects)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}

private extension View {
    func sidebarClick(single: @escaping () -> Void, double: @escaping () -> Void) -> some View {
        highPriorityGesture(
            TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { click in
                switch click {
                case .first: double()
                case .second: single()
                }
            }
        )
    }
}

private struct ObjectListSubtreeView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let database: String
    let schema: String?

    private var objects: [DatabaseObjectSummary] {
        let all = dbViewModel.objects(for: connection.id, database: database, schema: schema)
        let q = dbViewModel.sidebarFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(q) }
    }

    private var activeDiagram: DBRelationshipDiagramState? {
        guard let tab = dbViewModel.activeTab,
              case .relationshipDiagram(let connectionID, let tabDatabase, let tabSchema) = tab.kind,
              connectionID == connection.id, tabDatabase == database, tabSchema == schema else { return nil }
        return dbViewModel.relationshipDiagramState(for: tab.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            let highlightedObject = dbViewModel.highlightedSidebarObject
            let activeDiagram = activeDiagram
            ForEach(objects) { obj in
                let selection = HerdyDBViewModel.SidebarObject(
                    connectionID: connection.id, database: database, schema: schema, name: obj.name
                )
                let canOpen = obj.kind == .table || obj.kind == .view
                let diagram = obj.kind == .table ? activeDiagram : nil
                let isHighlighted = diagram.map { $0.selectedTable == obj.name } ?? (canOpen && highlightedObject == selection)
                let openTable = {
                    dbViewModel.openTableData(connection: connection, database: database, schema: schema, table: obj.name)
                }
                HStack(spacing: 6) {
                    if let diagram {
                        let isHidden = diagram.hiddenTables.contains(obj.name)
                        let visibilityLabel = isHidden ? "Show \(obj.name) in ER Diagram" : "Hide \(obj.name) in ER Diagram"
                        Button {
                            diagram.focusTable(obj.name)
                        } label: {
                            objectLabel(obj)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isHidden ? .secondary : .primary)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { openTable() })

                        Button {
                            diagram.toggleTableVisibility(obj.name)
                        } label: {
                            Image(systemName: isHidden ? "eye.slash" : "eye")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(visibilityLabel)
                        .help(visibilityLabel)
                    } else if canOpen {
                        Button {
                            if dbViewModel.clickedSidebarObject != selection {
                                dbViewModel.clickedSidebarObject = selection
                            }
                            if obj.kind == .table {
                                dbViewModel.inspectTable(connection: connection, database: database, schema: schema, table: obj.name)
                            }
                        } label: {
                            objectLabel(obj)
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { openTable() })
                    } else {
                        objectLabel(obj)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    isHighlighted ? Color.accentColor.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
                .accessibilityAddTraits(isHighlighted ? .isSelected : [])
                .contextMenu {
                    if canOpen {
                        Button("Open Table", action: openTable)
                    }
                    if obj.kind == .table {
                        Button("Design Table") {
                            dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: obj.name)
                        }
                        Button("Export Table…") {
                            dbViewModel.openExportSheet(connection: connection, database: database, schema: schema, tables: [obj.name])
                        }
                    }
                    Button("New Query") {
                        let qName = SQLDialectHelper.qualifiedTableName(table: obj.name, schema: schema, engine: connection.engine)
                        dbViewModel.openNewQuery(
                            connection: connection,
                            database: database,
                            schema: schema,
                            initialSQL: "SELECT * FROM \(qName) LIMIT 100;\n"
                        )
                    }
                }
            }
        }
    }

    private func objectLabel(_ object: DatabaseObjectSummary) -> some View {
        HStack(spacing: 6) {
            Image(systemName: object.kind.symbolName)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(object.name)
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private struct SidebarQuickButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SectionHeaderRow: View {
    let title: String
    let trailingIcon: String?
    let trailingAction: (() -> Void)?

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if let trailingIcon, let trailingAction {
                Button(action: trailingAction) {
                    Image(systemName: trailingIcon)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
    }
}

private struct EngineFilterPill: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.12))
                .foregroundStyle(selected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
