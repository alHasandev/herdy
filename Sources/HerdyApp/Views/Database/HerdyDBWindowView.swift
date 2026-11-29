import HerdyCore
import SwiftUI

enum DBPaneLayout {
    static let headerHeight: CGFloat = 44
}

struct HerdyDBWindowView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var appViewModel: AppViewModel

    @State private var newDatabaseName: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // Zone 1: Navicat-style Main Toolbar
            mainToolbar

            Divider()

            if let err = dbViewModel.errorBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    if let connID = dbViewModel.selectedConnectionID,
                       let det = dbViewModel.detectedService(for: connID) {
                        Button("Configure Credentials…") {
                            dbViewModel.prepareSaveDetectedConnection(det)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Button("Dismiss") {
                        dbViewModel.errorBanner = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.10))
                Divider()
            }

            if let stoppedSvc = dbViewModel.focusedStoppedService {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text("\(stoppedSvc.name) (127.0.0.1:\(String(stoppedSvc.port))) is currently stopped.")
                        .font(.callout)
                    Spacer()
                    Button("Start & Connect") {
                        if let conn = dbViewModel.managedConnections.first(where: { $0.managedServiceID == stoppedSvc.id }) {
                            dbViewModel.startAndConnectManagedService(conn)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Dismiss") {
                        dbViewModel.focusedStoppedService = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            // Zone 2 + Zone 3 + Zone 4: Navigation Pane | Workspace | Inspector Pane
            HSplitView {
                if dbViewModel.showNavigationPane {
                    DBNavigationSidebarView(dbViewModel: dbViewModel)
                        .frame(minWidth: 230, idealWidth: 265, maxWidth: 340)
                        .clipped()
                }

                centerWorkspace
                    .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                if dbViewModel.showInspectorPane {
                    DBInspectorPaneView(dbViewModel: dbViewModel)
                        .frame(minWidth: 240, idealWidth: 290, maxWidth: 380)
                        .clipped()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Zone 5: Bottom Status Bar
            statusBar
        }
        .sheet(isPresented: $dbViewModel.showConnectionSheet, onDismiss: {
            dbViewModel.prefillConnection = nil
            dbViewModel.editingConnection = nil
        }) {
            DBConnectionSheetView(
                dbViewModel: dbViewModel,
                appViewModel: appViewModel,
                existing: dbViewModel.editingConnection,
                prefill: dbViewModel.prefillConnection
            )
        }
        .sheet(item: $dbViewModel.createDatabaseConnection) { conn in
            CreateDatabaseSheet(
                connection: conn,
                databaseName: $newDatabaseName,
                onCreate: { name in
                    Task { await dbViewModel.createDatabase(connection: conn, name: name) }
                }
            )
        }
        .sheet(item: $dbViewModel.exportRequest) { req in
            DBExportSheetView(dbViewModel: dbViewModel, request: req)
        }
        .sheet(item: $dbViewModel.importRequest) { req in
            DBImportSheetView(dbViewModel: dbViewModel, request: req)
        }
    }

    // MARK: - Main Toolbar

    private var mainToolbar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ToolbarIconButton(title: "New Connection", systemImage: "plus.circle") {
                        dbViewModel.editingConnection = nil
                        dbViewModel.showConnectionSheet = true
                    }

                    Divider().frame(height: 20)

                    ToolbarIconButton(title: "New Query", systemImage: "doc.text.magnifyingglass") {
                        dbViewModel.openNewQuery()
                    }
                    .help("New SQL Query (⌘Y)")

                    ToolbarIconButton(title: "New Table", systemImage: "tablecells.badge.ellipsis") {
                        dbViewModel.openCreateTableForCurrentContext()
                    }

                    ToolbarIconButton(title: "Console", systemImage: "terminal") {
                        dbViewModel.openConsole()
                    }
                    .help("Open Interactive Console (⌘⇧C)")

                    Divider().frame(height: 20)

                    ToolbarIconButton(title: "Export DB", systemImage: "square.and.arrow.up") {
                        dbViewModel.openExportSheet()
                    }
                    .help("Export Database to SQL / Dump")

                    ToolbarIconButton(title: "Import DB", systemImage: "square.and.arrow.down") {
                        dbViewModel.openImportSheet()
                    }
                    .help("Import SQL / Dump into Database")

                    ToolbarIconButton(title: "Refresh", systemImage: "arrow.clockwise") {
                        dbViewModel.refreshActive()
                    }
                    .help("Refresh Active View (⌘R)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Button {
                    dbViewModel.showNavigationPane.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .foregroundStyle(dbViewModel.showNavigationPane ? Color.accentColor : .secondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Toggle Navigation Pane (⌘1)")

                Button {
                    dbViewModel.showInspectorPane.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                        .foregroundStyle(dbViewModel.showInspectorPane ? Color.accentColor : .secondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Toggle Information Pane (⌘2)")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Center Workspace & Tab Bar

    private var centerWorkspace: some View {
        VStack(spacing: 0) {
            if !dbViewModel.tabs.isEmpty || dbViewModel.showNavigationPane || dbViewModel.showInspectorPane {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(dbViewModel.tabs) { tab in
                            DBTabPill(
                                tab: tab,
                                isActive: dbViewModel.activeTab?.id == tab.id,
                                onSelect: { dbViewModel.activeTabID = tab.id },
                                onClose: { dbViewModel.closeTab(tab.id) }
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: DBPaneLayout.headerHeight)
                }
                .frame(height: DBPaneLayout.headerHeight)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }

            if let tab = dbViewModel.activeTab {
                activeTabView(for: tab)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            } else {
                welcomeView
            }
        }
    }

    @ViewBuilder
    private func activeTabView(for tab: HerdyDBTab) -> some View {
        if let conn = dbViewModel.connection(for: tab.connectionID) {
            switch tab.kind {
            case .objects(_, let db, let schema):
                DBObjectsBrowserView(dbViewModel: dbViewModel, connection: conn, database: db, schema: schema)
            case .relationshipDiagram(_, let db, let schema):
                if let state = dbViewModel.relationshipDiagramState(for: tab.id) {
                    DBRelationshipDiagramView(state: state) {
                        dbViewModel.loadRelationshipDiagram(tabID: tab.id, connection: conn, database: db, schema: schema)
                    }
                    .id(tab.id)
                }
            case .tableData(_, let db, let schema, let table):
                DBDataGridView(
                    dbViewModel: dbViewModel,
                    state: dbViewModel.tableDataState(for: tab.id),
                    tabID: tab.id,
                    connection: conn,
                    database: db,
                    schema: schema,
                    table: table
                )
            case .tableDesign(_, let db, let schema, let table):
                DBTableDesignerView(
                    dbViewModel: dbViewModel,
                    state: dbViewModel.tableDesignState(for: tab.id, tableName: table),
                    tabID: tab.id,
                    connection: conn,
                    database: db,
                    schema: schema
                )
            case .sqlQuery(_, let db, let schema):
                DBQueryEditorView(
                    dbViewModel: dbViewModel,
                    state: dbViewModel.sqlQueryState(for: tab.id, connectionID: conn.id, database: db, schema: schema),
                    tabID: tab.id
                )
            case .redisWorkspace(_, let dbIndex):
                DBRedisWorkspaceView(
                    dbViewModel: dbViewModel,
                    state: dbViewModel.redisWorkspaceState(for: tab.id, dbIndex: dbIndex),
                    tabID: tab.id,
                    connection: conn
                )
            case .console(_, let db, let redisDB):
                DBConsoleView(
                    dbViewModel: dbViewModel,
                    state: dbViewModel.consoleState(for: tab.id, database: db, redisDB: redisDB),
                    connection: conn
                )
            }
        } else {
            Text("Connection is no longer available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Welcome State

    private var welcomeView: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "cylinder.split.1x2.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 36)

                VStack(spacing: 6) {
                    Text("Herdy DB")
                        .font(.title.bold())
                    Text("Browse tables, run SQL queries, design schemas, and inspect Redis Cache & Queues directly inside Herdy.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }

                if !dbViewModel.managedConnections.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Herdy Managed Database Services")
                            .font(.headline)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                            ForEach(dbViewModel.managedConnections) { conn in
                                let isRunning = dbViewModel.isServiceRunning(for: conn) == true
                                GroupBox {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Image(systemName: conn.engine.symbolName)
                                                .foregroundStyle(engineColor(conn.engine))
                                            Text(conn.name)
                                                .font(.headline)
                                                .lineLimit(1)
                                            Spacer()
                                            Circle()
                                                .fill(isRunning ? Color.green : Color.secondary.opacity(0.4))
                                                .frame(width: 8, height: 8)
                                        }
                                        Text("\(conn.engine.displayName) · \(conn.host):\(String(conn.port))")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        HStack {
                                            if isRunning {
                                                Button("Connect") {
                                                    Task { await dbViewModel.connect(conn, openDefaultTab: true) }
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .controlSize(.small)
                                            } else {
                                                Button("Start & Connect") {
                                                    dbViewModel.startAndConnectManagedService(conn)
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .tint(.orange)
                                                .controlSize(.small)
                                            }
                                            Spacer()
                                        }
                                    }
                                    .padding(4)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 780)
                    .padding(.horizontal, 24)
                }

                if !dbViewModel.detectedLocalDatabases.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Detected Active Local Databases")
                                .font(.headline)
                            Spacer()
                            Button {
                                dbViewModel.appViewModel?.refreshDetectedLocalDatabases()
                            } label: {
                                Label("Scan", systemImage: "arrow.clockwise")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                            ForEach(dbViewModel.detectedLocalDatabases) { det in
                                GroupBox {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Image(systemName: det.engine.symbolName)
                                                .foregroundStyle(engineColor(det.engine))
                                            Text("\(det.engine.displayName) · \(det.source)")
                                                .font(.headline)
                                                .lineLimit(1)
                                            Spacer()
                                            Circle()
                                                .fill(Color.mint)
                                                .frame(width: 8, height: 8)
                                        }
                                        Text("\(det.host):\(String(det.port)) · PID \(det.pid)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        if let dir = det.dataDirectory {
                                            Text(dir)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        HStack {
                                            Button("Connect") {
                                                dbViewModel.openDetectedLocalDatabase(det)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)

                                            Button("Configure…") {
                                                dbViewModel.prepareSaveDetectedConnection(det)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            Spacer()
                                        }
                                    }
                                    .padding(4)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 780)
                    .padding(.horizontal, 24)
                }

                HStack(spacing: 12) {
                    Button {
                        dbViewModel.editingConnection = nil
                        dbViewModel.prefillConnection = nil
                        dbViewModel.showConnectionSheet = true
                    } label: {
                        Label("Add Custom Connection", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 32)
        }
    }

    // MARK: - Status Bar

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let connID = dbViewModel.activeTab?.connectionID ?? dbViewModel.selectedConnectionID,
               let conn = dbViewModel.connection(for: connID) {
                let connected = dbViewModel.connectedIDs.contains(conn.id)
                HStack(spacing: 6) {
                    Circle()
                        .fill(connected ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(conn.name)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Text("\(conn.host):\(String(conn.port))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Divider().frame(height: 12)

            Text(dbViewModel.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if let ms = dbViewModel.lastDurationMs {
                Text(String(format: "%.1f ms", ms))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let connID = dbViewModel.activeTab?.connectionID ?? dbViewModel.selectedConnectionID,
               let conn = dbViewModel.connection(for: connID) {
                Button {
                    dbViewModel.openTerminalCLI(for: conn)
                } label: {
                    Label("Terminal CLI", systemImage: "terminal")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipped()
    }

    private func engineColor(_ engine: DatabaseEngine) -> Color {
        switch engine {
        case .mysql: return .blue
        case .postgresql: return .indigo
        case .redis: return .red
        }
    }
}

private struct ToolbarIconButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.callout)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

private struct DBTabPill: View {
    let tab: HerdyDBTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    private var accent: Color {
        switch tab.engine {
        case .mysql: return .blue
        case .postgresql: return .indigo
        case .redis: return .red
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
            Image(systemName: tab.symbolName)
                .font(.caption2)
                .foregroundStyle(isActive ? accent : .secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(tab.title)
                    .font(.caption.weight(isActive ? .semibold : .regular))
                    .lineLimit(1)
                if !tab.subtitle.isEmpty {
                    Text(tab.subtitle)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(isActive ? Color(nsColor: .windowBackgroundColor) : Color.secondary.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isActive ? accent.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}

private struct CreateDatabaseSheet: View {
    let connection: DatabaseConnectionConfig
    @Binding var databaseName: String
    let onCreate: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Database — \(connection.name)")
                .font(.headline)
            TextField("Database name", text: $databaseName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    let name = databaseName
                    databaseName = ""
                    onCreate(name)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(databaseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear { databaseName = "" }
    }
}
