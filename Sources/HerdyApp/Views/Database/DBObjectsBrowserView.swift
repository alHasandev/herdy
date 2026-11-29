import HerdyCore
import SwiftUI

struct DBObjectsBrowserView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let database: String
    let schema: String?

    @State private var filterText: String = ""
    @State private var selectedObjectID: String?
    @State private var pendingActionObject: DatabaseObjectSummary?
    @State private var pendingActionKind: ObjectDestructiveAction?

    enum ObjectDestructiveAction: String {
        case empty = "Empty Table (DELETE)"
        case truncate = "Truncate Table"
        case drop = "Drop Object"
    }

    private var objects: [DatabaseObjectSummary] {
        let all = dbViewModel.objects(for: connection.id, database: database, schema: schema)
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(q) }
    }

    private var selectedObject: DatabaseObjectSummary? {
        objects.first(where: { $0.id == selectedObjectID })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Object Toolbar (Navicat MainObjectViewController style)
            objectsToolbar

            Divider()

            if objects.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No objects found in \(schema ?? database)")
                        .font(.headline)
                    Button("Create New Table") {
                        dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: nil)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            Section {
                                ForEach(objects) { obj in
                                    let isSelected = selectedObjectID == obj.id
                                    HStack(spacing: 8) {
                                        HStack(spacing: 6) {
                                            Image(systemName: obj.kind.symbolName)
                                                .foregroundStyle(obj.kind == .table ? Color.accentColor : .secondary)
                                            Text(obj.name)
                                                .font(.callout.weight(isSelected ? .semibold : .regular))
                                                .lineLimit(1)
                                        }
                                        .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)

                                        Text(obj.kind.displayName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 72, alignment: .leading)

                                        Text(obj.rowCount.map(String.init) ?? "-")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 70, alignment: .trailing)

                                        Text(obj.engine ?? (obj.schema ?? "-"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .frame(width: 110, alignment: .leading)

                                        Text(obj.dataBytes.map(formatBytes) ?? "-")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 80, alignment: .trailing)

                                        Text(obj.comment ?? "")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .frame(width: 160, alignment: .leading)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) {
                                        if obj.kind != .sequence {
                                            dbViewModel.openTableData(connection: connection, database: database, schema: schema, table: obj.name)
                                        }
                                    }
                                    .onTapGesture(count: 1) {
                                        selectedObjectID = obj.id
                                        if obj.kind == .table {
                                            dbViewModel.inspectTable(connection: connection, database: database, schema: schema, table: obj.name)
                                        }
                                    }
                                    .contextMenu {
                                        if obj.kind != .sequence {
                                            Button("Open Table") {
                                                dbViewModel.openTableData(connection: connection, database: database, schema: schema, table: obj.name)
                                            }
                                        }
                                        if obj.kind == .table {
                                            Button("Design Table") {
                                                dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: obj.name)
                                            }
                                            Button("Export Table…") {
                                                dbViewModel.openExportSheet(connection: connection, database: database, schema: schema, tables: [obj.name])
                                            }
                                            Divider()
                                            Button("Empty Table (DELETE)…") {
                                                pendingActionObject = obj
                                                pendingActionKind = .empty
                                            }
                                            Button("Truncate Table…") {
                                                pendingActionObject = obj
                                                pendingActionKind = .truncate
                                            }
                                        }
                                        Button("Drop \(obj.kind.displayName)…", role: .destructive) {
                                            pendingActionObject = obj
                                            pendingActionKind = .drop
                                        }
                                    }
                                    Divider()
                                }
                            } header: {
                                HStack(spacing: 8) {
                                    Text("Name").frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                                    Text("Type").frame(width: 72, alignment: .leading)
                                    Text("Rows").frame(width: 70, alignment: .trailing)
                                    Text("Engine / Kind").frame(width: 110, alignment: .leading)
                                    Text("Size").frame(width: 80, alignment: .trailing)
                                    Text("Comment").frame(width: 160, alignment: .leading)
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Color(nsColor: .controlBackgroundColor))
                                .overlay(Divider(), alignment: .bottom)
                            }
                        }
                        .frame(minWidth: max(geo.size.width, 740), alignment: .leading)
                    }
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .confirmationDialog(
            "\(pendingActionKind?.rawValue ?? "Action"): \(pendingActionObject?.name ?? "")?",
            isPresented: Binding(
                get: { pendingActionObject != nil && pendingActionKind != nil },
                set: { if !$0 { pendingActionObject = nil; pendingActionKind = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let obj = pendingActionObject, let action = pendingActionKind {
                Button(action.rawValue, role: .destructive) {
                    Task { await performDestructiveAction(action, on: obj) }
                    pendingActionObject = nil
                    pendingActionKind = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingActionObject = nil
                    pendingActionKind = nil
                }
            }
        } message: {
            Text("This operation modifies data or schema in \(database).")
        }
    }

    private var objectsToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                openTableButton(compact: false)
                designTableButton(compact: false)
                newTableButton(compact: false)
                newQueryButton(compact: false)
                relationshipDiagramButton(compact: false)
                Divider().frame(height: 16)
                exportDBButton(compact: false)
                importDBButton(compact: false)
                Spacer(minLength: 8)
                filterField(width: 160)
                refreshButton
            }

            HStack(spacing: 6) {
                openTableButton(compact: true)
                designTableButton(compact: true)
                newTableButton(compact: true)
                newQueryButton(compact: true)
                relationshipDiagramButton(compact: true)
                Divider().frame(height: 16)
                exportDBButton(compact: true)
                importDBButton(compact: true)
                Spacer(minLength: 6)
                filterField(width: 130)
                refreshButton
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    openTableButton(compact: true)
                    designTableButton(compact: true)
                    newTableButton(compact: true)
                    newQueryButton(compact: true)
                    relationshipDiagramButton(compact: true)
                    Divider().frame(height: 16)
                    exportDBButton(compact: true)
                    importDBButton(compact: true)
                    filterField(width: 130)
                    refreshButton
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func relationshipDiagramButton(compact: Bool) -> some View {
        if connection.engine.isRelational {
            let button = Button {
                dbViewModel.openRelationshipDiagram(connection: connection, database: database, schema: schema)
            } label: {
                Label("ER Diagram", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .help("ER Diagram")
            if compact {
                button.labelStyle(.iconOnly)
            } else {
                button
            }
        }
    }

    @ViewBuilder
    private func openTableButton(compact: Bool) -> some View {
        let btn = Button {
            if let obj = selectedObject, obj.kind != .sequence {
                dbViewModel.openTableData(connection: connection, database: database, schema: schema, table: obj.name)
            }
        } label: {
            Label("Open Table", systemImage: "tablecells")
        }
        .disabled(selectedObject == nil || selectedObject?.kind == .sequence)
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Open Table")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func designTableButton(compact: Bool) -> some View {
        let btn = Button {
            if let obj = selectedObject, obj.kind == .table {
                dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: obj.name)
            }
        } label: {
            Label("Design Table", systemImage: "slider.horizontal.3")
        }
        .disabled(selectedObject?.kind != .table)
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Design Table")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func newTableButton(compact: Bool) -> some View {
        let btn = Button {
            dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: nil)
        } label: {
            Label("New Table", systemImage: "plus")
        }
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("New Table")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func newQueryButton(compact: Bool) -> some View {
        let btn = Button {
            let qName = selectedObject.map {
                SQLDialectHelper.qualifiedTableName(table: $0.name, schema: schema, engine: connection.engine)
            }
            let sql = qName.map { "SELECT * FROM \($0) LIMIT 100;\n" } ?? ""
            dbViewModel.openNewQuery(connection: connection, database: database, schema: schema, initialSQL: sql)
        } label: {
            Label("New Query", systemImage: "doc.text.magnifyingglass")
        }
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("New Query")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func exportDBButton(compact: Bool) -> some View {
        let btn = Button {
            dbViewModel.openExportSheet(connection: connection, database: database, schema: schema)
        } label: {
            Label("Export DB", systemImage: "square.and.arrow.up")
        }
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Export DB")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func importDBButton(compact: Bool) -> some View {
        let btn = Button {
            dbViewModel.openImportSheet(connection: connection, database: database)
        } label: {
            Label("Import DB", systemImage: "square.and.arrow.down")
        }
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Import DB")
        } else {
            btn
        }
    }

    private func filterField(width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Filter objects", text: $filterText)
                .textFieldStyle(.plain)
                .frame(width: width)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var refreshButton: some View {
        Button {
            Task { try? await dbViewModel.loadObjects(connection: connection, database: database, schema: schema) }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .fixedSize(horizontal: true, vertical: false)
        .help("Refresh Objects")
    }

    private func performDestructiveAction(_ action: ObjectDestructiveAction, on obj: DatabaseObjectSummary) async {
        do {
            switch (connection.engine, action) {
            case (.mysql, .empty):
                try await dbViewModel.dbManager.mysql.emptyTable(connection, database: database, table: obj.name)
            case (.mysql, .truncate):
                try await dbViewModel.dbManager.mysql.truncateTable(connection, database: database, table: obj.name)
            case (.mysql, .drop):
                try await dbViewModel.dbManager.mysql.dropTable(connection, database: database, table: obj.name, isView: obj.kind == .view)
            case (.postgresql, .empty):
                try await dbViewModel.dbManager.postgresql.emptyTable(connection, database: database, schema: schema ?? "public", table: obj.name)
            case (.postgresql, .truncate):
                try await dbViewModel.dbManager.postgresql.truncateTable(connection, database: database, schema: schema ?? "public", table: obj.name)
            case (.postgresql, .drop):
                try await dbViewModel.dbManager.postgresql.dropTable(connection, database: database, schema: schema ?? "public", table: obj.name, isView: obj.kind == .view)
            case (.redis, _):
                return
            }
            try? await dbViewModel.loadObjects(connection: connection, database: database, schema: schema)
        } catch {
            dbViewModel.errorBanner = error.localizedDescription
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
