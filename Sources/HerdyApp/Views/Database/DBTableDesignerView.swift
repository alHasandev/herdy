import HerdyCore
import SwiftUI

struct DBTableDesignerView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var state: TableDesignTabState
    let tabID: UUID
    let connection: DatabaseConnectionConfig
    let database: String
    let schema: String?

    @State private var selectedSubtab: Int = 0 // 0=Fields, 1=Indexes, 2=Foreign Keys, 3=SQL Preview

    private var typePresets: [String] {
        switch connection.engine {
        case .mysql:
            return ["BIGINT", "INT", "VARCHAR", "TEXT", "LONGTEXT", "BOOLEAN", "DECIMAL", "DATETIME", "TIMESTAMP", "JSON"]
        case .postgresql:
            return ["BIGINT", "INTEGER", "VARCHAR", "TEXT", "BOOLEAN", "NUMERIC", "TIMESTAMPTZ", "TIMESTAMP", "JSONB", "UUID"]
        case .redis:
            return []
        }
    }

    private var generatedDDL: String {
        if !state.isNewTable, let existing = state.existingStructure, !existing.createDDL.isEmpty {
            return existing.createDDL
        }
        return SQLDialectHelper.buildCreateTableDDL(
            table: state.tableNameInput,
            schema: schema,
            engine: connection.engine,
            columns: state.drafts
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Designer Header Toolbar
            HStack(spacing: 10) {
                Text(state.isNewTable ? "Create Table:" : "Table Structure:")
                    .font(.callout.weight(.semibold))
                TextField("table_name", text: $state.tableNameInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .frame(width: 220)
                    .disabled(!state.isNewTable)

                Picker("Section", selection: $selectedSubtab) {
                    Text("Fields").tag(0)
                    Text("Indexes").tag(1)
                    Text("Foreign Keys").tag(2)
                    Text("SQL Preview").tag(3)
                }
                .pickerStyle(.segmented)
                .frame(width: 340)

                Spacer()

                if state.isNewTable {
                    Button {
                        Task {
                            await dbViewModel.applyNewTableDesign(
                                tabID: tabID,
                                connection: connection,
                                database: database,
                                schema: schema
                            )
                        }
                    } label: {
                        Label("Create Table", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.isApplying || state.tableNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button {
                        Task {
                            await dbViewModel.loadTableDesign(
                                tabID: tabID,
                                connection: connection,
                                database: database,
                                schema: schema,
                                table: state.tableNameInput
                            )
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let err = state.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            } else if let msg = state.statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            Divider()

            switch selectedSubtab {
            case 0:
                fieldsEditor
            case 1:
                indexesList
            case 2:
                foreignKeysList
            default:
                sqlPreviewPane
            }
        }
    }

    private var fieldsEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Name").frame(width: 170, alignment: .leading)
                Text("Type").frame(width: 130, alignment: .leading)
                Text("Len").frame(width: 60, alignment: .leading)
                Text("Null").frame(width: 45, alignment: .center)
                Text("PK").frame(width: 38, alignment: .center)
                Text("AI").frame(width: 38, alignment: .center)
                Text("Default").frame(width: 130, alignment: .leading)
                Spacer()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach($state.drafts) { $col in
                        HStack(spacing: 8) {
                            TextField("column_name", text: $col.name)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(width: 170)

                            Picker("", selection: $col.dataType) {
                                ForEach(Array(Set(typePresets + [col.dataType])).sorted(), id: \.self) { t in
                                    Text(t).tag(t)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 130)

                            TextField("", text: $col.length)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(width: 60)

                            Toggle("", isOn: $col.nullable)
                                .labelsHidden()
                                .frame(width: 45)

                            Toggle("", isOn: $col.isPrimaryKey)
                                .labelsHidden()
                                .frame(width: 38)

                            Toggle("", isOn: $col.isAutoIncrement)
                                .labelsHidden()
                                .frame(width: 38)

                            TextField("NULL", text: $col.defaultValue)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(width: 130)

                            Spacer()

                            if state.isNewTable {
                                Button(role: .destructive) {
                                    state.drafts.removeAll { $0.id == col.id }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 8)
            }

            if state.isNewTable {
                Divider()
                HStack {
                    Button {
                        state.drafts.append(TableColumnDraft(name: "col_\(state.drafts.count + 1)"))
                    } label: {
                        Label("Add Field", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
                .padding(10)
            }
        }
    }

    private var indexesList: some View {
        let indexes = state.existingStructure?.indexes ?? []
        return List(indexes) { idx in
            HStack {
                Image(systemName: idx.isPrimary ? "key.fill" : "list.bullet.indent")
                    .foregroundStyle(idx.isPrimary ? .orange : .secondary)
                VStack(alignment: .leading) {
                    Text(idx.name).font(.callout.monospaced())
                    Text("Columns: \(idx.columns.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if idx.isUnique {
                    Text("UNIQUE")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15))
                        .clipShape(Capsule())
                }
                if let type = idx.indexType {
                    Text(type).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var foreignKeysList: some View {
        let fks = state.existingStructure?.foreignKeys ?? []
        return Group {
            if fks.isEmpty {
                Text("No foreign keys defined.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(fks) { fk in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fk.name).font(.callout.monospaced())
                        Text("(\(fk.columns.joined(separator: ", "))) -> \(fk.referencedTable)(\(fk.referencedColumns.joined(separator: ", ")))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            if let d = fk.onDelete { Text("ON DELETE \(d)").font(.caption2).foregroundStyle(.secondary) }
                            if let u = fk.onUpdate { Text("ON UPDATE \(u)").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
    }

    private var sqlPreviewPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("DDL Preview")
                    .font(.headline)
                Spacer()
                Button("Copy DDL") {
                    dbViewModel.appViewModel?.copyToClipboard(generatedDDL)
                    dbViewModel.statusMessage = "Copied DDL to clipboard"
                }
                .controlSize(.small)
            }
            ScrollView {
                Text(generatedDDL)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color.black.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(14)
    }
}
