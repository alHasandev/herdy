import AppKit
import HerdyCore
import SwiftUI

struct DBDataGridView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var state: TableDataTabState
    let tabID: UUID
    let connection: DatabaseConnectionConfig
    let database: String
    let schema: String?
    let table: String

    @State private var showColumnsPopover = false
    @State private var showSQLPreviewPopover = false
    @State private var editingCellTarget: CellEditTarget?
    @State private var cellDraftText: String = ""
    @State private var cellDraftIsNull: Bool = false

    struct CellEditTarget: Identifiable {
        let id = UUID()
        let isInsertedRow: Bool
        let rowIndex: Int
        let colIndex: Int
        let columnName: String
    }

    private var visibleColumnIndices: [Int] {
        guard let page = state.page else { return [] }
        return page.columns.indices.filter { !state.hiddenColumns.contains(page.columns[$0]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Data Editor Toolbar (Navicat GridViewController)
            HStack(spacing: 8) {
                Button {
                    state.showFilterBar.toggle()
                    if state.showFilterBar && state.filters.isEmpty, let firstCol = state.page?.columns.first {
                        state.filters.append(QueryFilterRule(column: firstCol))
                    }
                } label: {
                    Label("Filter & Sort", systemImage: "line.3.horizontal.decrease.circle")
                }
                .tint(state.filters.contains(where: \.enabled) ? .accentColor : nil)

                Button {
                    showColumnsPopover.toggle()
                } label: {
                    Label("Columns", systemImage: "rectangle.split.3x1")
                }
                .popover(isPresented: $showColumnsPopover) {
                    columnsVisibilityPopover
                }

                Button {
                    showSQLPreviewPopover.toggle()
                } label: {
                    Label("SQL", systemImage: "curlybraces")
                }
                .popover(isPresented: $showSQLPreviewPopover) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Executed Query")
                            .font(.headline)
                        Text(state.page?.executedSQL ?? "")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(width: 420, alignment: .leading)
                    }
                    .padding(14)
                }

                Menu {
                    Button("Copy as CSV") { exportCSV(toFile: false) }
                    Button("Copy as JSON") { exportJSON(toFile: false) }
                    Button("Copy as SQL INSERTs") { exportSQL(toFile: false) }
                    Divider()
                    Button("Save CSV File…") { exportCSV(toFile: true) }
                    Button("Save JSON File…") { exportJSON(toFile: true) }
                    Button("Save SQL File…") { exportSQL(toFile: true) }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }

                Button {
                    dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: table)
                } label: {
                    Label("Design", systemImage: "slider.horizontal.3")
                }

                Spacer()

                Picker("View", selection: $state.isFormView) {
                    Label("Grid", systemImage: "tablecells").tag(false)
                    Label("Form", systemImage: "list.bullet.rectangle").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if state.showFilterBar {
                Divider()
                filterBar
            }

            Divider()

            if state.isLoading && state.page == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading \(table)…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let page = state.page {
                if state.isFormView {
                    formView(page: page)
                } else {
                    gridView(page: page)
                }
            } else if let err = state.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title)
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    Button("Retry") { reload() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            // Bottom Navigation Bar (Navicat RDBMS Data Editor)
            bottomNavigationBar
        }
        .sheet(item: $editingCellTarget) { target in
            cellEditorSheet(target: target)
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($state.filters) { $rule in
                HStack(spacing: 6) {
                    Toggle("", isOn: $rule.enabled)
                        .labelsHidden()
                    Picker("Column", selection: $rule.column) {
                        ForEach(state.page?.columns ?? [], id: \.self) { col in
                            Text(col).tag(col)
                        }
                    }
                    .frame(width: 160)

                    Picker("Operator", selection: $rule.op) {
                        ForEach(QueryFilterOperator.allCases) { op in
                            Text(op.rawValue).tag(op)
                        }
                    }
                    .frame(width: 120)

                    if rule.op.requiresValue {
                        TextField("Value", text: $rule.value)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 160)
                    }

                    Button {
                        state.filters.removeAll { $0.id == rule.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button("+ Add Condition") {
                    if let firstCol = state.page?.columns.first {
                        state.filters.append(QueryFilterRule(column: firstCol))
                    }
                }
                .controlSize(.small)

                Button("Apply Filter") {
                    state.offset = 0
                    reload()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Clear") {
                    state.filters.removeAll()
                    state.sorts.removeAll()
                    state.offset = 0
                    reload()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    // MARK: - Grid View

    private func gridView(page: TableDataPage) -> some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    // Existing rows
                    ForEach(Array(page.rows.enumerated()), id: \.offset) { rowIdx, row in
                        let isDeleted = state.deletedRowIndices.contains(rowIdx)
                        let isSelected = state.selectedRowIndex == rowIdx
                        HStack(spacing: 0) {
                            Text("\(state.offset + rowIdx + 1)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .center)
                                .padding(.vertical, 6)
                                .background(Color(nsColor: .controlBackgroundColor))

                            ForEach(visibleColumnIndices, id: \.self) { colIdx in
                                let edited = state.modifiedCells[rowIdx]?[colIdx]
                                let value = edited ?? (colIdx < row.count ? row[colIdx] : .null)
                                let isModified = edited != nil
                                gridCellView(
                                    value: value,
                                    isModified: isModified,
                                    isDeleted: isDeleted,
                                    isInserted: false
                                )
                                .onTapGesture(count: 2) {
                                    beginEditingCell(isInserted: false, rowIdx: rowIdx, colIdx: colIdx, current: value, columns: page.columns)
                                }
                                .onTapGesture(count: 1) {
                                    state.selectedRowIndex = rowIdx
                                    state.selectedColumnIndex = colIdx
                                }
                            }
                        }
                        .background(
                            isDeleted ? Color.red.opacity(0.16) :
                            (isSelected ? Color.accentColor.opacity(0.10) : (rowIdx % 2 == 1 ? Color.secondary.opacity(0.03) : Color.clear))
                        )
                        Divider()
                    }

                    // Newly inserted rows
                    ForEach(Array(state.insertedRows.enumerated()), id: \.offset) { insIdx, newRow in
                        HStack(spacing: 0) {
                            Text("+")
                                .font(.caption.bold())
                                .foregroundStyle(.green)
                                .frame(width: 46, alignment: .center)
                                .padding(.vertical, 6)
                                .background(Color.green.opacity(0.12))

                            ForEach(visibleColumnIndices, id: \.self) { colIdx in
                                let value = colIdx < newRow.count ? newRow[colIdx] : .null
                                gridCellView(
                                    value: value,
                                    isModified: false,
                                    isDeleted: false,
                                    isInserted: true
                                )
                                .onTapGesture(count: 2) {
                                    beginEditingCell(isInserted: true, rowIdx: insIdx, colIdx: colIdx, current: value, columns: page.columns)
                                }
                            }
                        }
                        .background(Color.green.opacity(0.09))
                        Divider()
                    }
                } header: {
                    HStack(spacing: 0) {
                        Text("#")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .center)
                            .padding(.vertical, 7)

                        ForEach(visibleColumnIndices, id: \.self) { colIdx in
                            let colName = page.columns[colIdx]
                            let schemaCol = page.columnSchemas.first(where: { $0.name == colName })
                            let activeSort = state.sorts.first(where: { $0.column == colName })

                            HStack(spacing: 4) {
                                if schemaCol?.isPrimaryKey == true {
                                    Image(systemName: "key.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.orange)
                                }
                                Text(colName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                if let activeSort {
                                    Image(systemName: activeSort.ascending ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .frame(width: 155, alignment: .leading)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .overlay(Rectangle().frame(width: 1).foregroundStyle(Color.secondary.opacity(0.2)), alignment: .trailing)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                toggleSort(column: colName)
                            }
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(Divider(), alignment: .bottom)
                }
            }
        }
    }

    private func gridCellView(value: SQLCellValue, isModified: Bool, isDeleted: Bool, isInserted: Bool) -> some View {
        HStack {
            if value.isNull {
                Text("NULL")
                    .font(.caption.italic())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Text(value.displayText)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .strikethrough(isDeleted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: 155, alignment: .leading)
        .background(isModified ? Color.yellow.opacity(0.20) : (isInserted ? Color.green.opacity(0.10) : Color.clear))
        .overlay(Rectangle().frame(width: 1).foregroundStyle(Color.secondary.opacity(0.15)), alignment: .trailing)
        .contentShape(Rectangle())
    }

    // MARK: - Form View (Navicat Record Form View)

    private func formView(page: TableDataPage) -> some View {
        let idx = min(max(0, state.selectedRowIndex ?? 0), max(0, page.rows.count - 1))
        return VStack(alignment: .leading, spacing: 0) {
            if page.rows.isEmpty {
                Text("No records on this page.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Button {
                        state.selectedRowIndex = max(0, idx - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(idx == 0)

                    Text("Record \(idx + 1) of \(page.rows.count)")
                        .font(.callout.monospaced())

                    Button {
                        state.selectedRowIndex = min(page.rows.count - 1, idx + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(idx >= page.rows.count - 1)
                    Spacer()
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        let row = page.rows[idx]
                        ForEach(Array(page.columns.enumerated()), id: \.offset) { colIdx, colName in
                            let val = state.modifiedCells[idx]?[colIdx] ?? (colIdx < row.count ? row[colIdx] : .null)
                            HStack(alignment: .top, spacing: 12) {
                                Text(colName)
                                    .font(.callout.weight(.medium))
                                    .frame(width: 180, alignment: .trailing)
                                Text(val.displayText)
                                    .font(.callout.monospaced())
                                    .foregroundStyle(val.isNull ? .secondary : .primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                    .background(Color.secondary.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .onTapGesture {
                                        beginEditingCell(isInserted: false, rowIdx: idx, colIdx: colIdx, current: val, columns: page.columns)
                                    }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    // MARK: - Bottom Navigation Bar

    private var bottomNavigationBar: some View {
        HStack(spacing: 8) {
            Button {
                guard let page = state.page else { return }
                let blank = Array(repeating: SQLCellValue.null, count: page.columns.count)
                state.insertedRows.append(blank)
            } label: {
                Image(systemName: "plus")
            }
            .help("Add Record")

            Button {
                if let rowIdx = state.selectedRowIndex {
                    if state.deletedRowIndices.contains(rowIdx) {
                        state.deletedRowIndices.remove(rowIdx)
                    } else {
                        state.deletedRowIndices.insert(rowIdx)
                    }
                }
            } label: {
                Image(systemName: "minus")
            }
            .disabled(state.selectedRowIndex == nil)
            .help("Mark / Unmark Selected Record for Deletion")

            if state.hasPendingChanges {
                Button {
                    Task {
                        await dbViewModel.applyTableMutations(
                            tabID: tabID,
                            connection: connection,
                            database: database,
                            schema: schema,
                            table: table
                        )
                    }
                } label: {
                    Label("Apply", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(state.isApplying)

                Button {
                    state.clearPendingChanges()
                } label: {
                    Label("Discard", systemImage: "xmark")
                }
            }

            Divider().frame(height: 16)

            Button {
                reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh Data")

            Spacer()

            if let page = state.page {
                let totalPages = max(1, Int(ceil(Double(page.totalCount) / Double(max(1, state.limit)))))
                let currentPage = (state.offset / max(1, state.limit)) + 1

                Text("\(page.totalCount) rows")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Button {
                    state.offset = 0
                    reload()
                } label: { Image(systemName: "backward.end.fill") }
                .disabled(state.offset == 0)

                Button {
                    state.offset = max(0, state.offset - state.limit)
                    reload()
                } label: { Image(systemName: "chevron.left") }
                .disabled(state.offset == 0)

                Text("Page \(currentPage) / \(totalPages)")
                    .font(.caption.monospaced())

                Button {
                    state.offset += state.limit
                    reload()
                } label: { Image(systemName: "chevron.right") }
                .disabled(Int64(state.offset + state.limit) >= page.totalCount)

                Button {
                    state.offset = max(0, (totalPages - 1) * state.limit)
                    reload()
                } label: { Image(systemName: "forward.end.fill") }
                .disabled(Int64(state.offset + state.limit) >= page.totalCount)

                Picker("Limit", selection: $state.limit) {
                    ForEach([50, 100, 250, 500, 1000], id: \.self) { lim in
                        Text("\(lim) / page").tag(lim)
                    }
                }
                .frame(width: 105)
                .onChange(of: state.limit) { _, _ in
                    state.offset = 0
                    reload()
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Helpers & Popovers

    private var columnsVisibilityPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Visible Columns")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(state.page?.columns ?? [], id: \.self) { col in
                        Toggle(col, isOn: Binding(
                            get: { !state.hiddenColumns.contains(col) },
                            set: { visible in
                                if visible { state.hiddenColumns.remove(col) }
                                else { state.hiddenColumns.insert(col) }
                            }
                        ))
                    }
                }
            }
            .frame(width: 240, height: 220)
        }
        .padding(12)
    }

    private func cellEditorSheet(target: CellEditTarget) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Cell: \(target.columnName)")
                .font(.headline)

            Toggle("Set value to NULL", isOn: $cellDraftIsNull)

            TextEditor(text: $cellDraftText)
                .font(.body.monospaced())
                .disabled(cellDraftIsNull)
                .frame(height: 180)
                .border(Color.secondary.opacity(0.3))

            HStack {
                Spacer()
                Button("Cancel") { editingCellTarget = nil }
                Button("Save Cell") {
                    let val: SQLCellValue = cellDraftIsNull ? .null : .text(cellDraftText)
                    if target.isInsertedRow {
                        if target.rowIndex < state.insertedRows.count && target.colIndex < state.insertedRows[target.rowIndex].count {
                            state.insertedRows[target.rowIndex][target.colIndex] = val
                        }
                    } else {
                        var rowMap = state.modifiedCells[target.rowIndex] ?? [:]
                        rowMap[target.colIndex] = val
                        state.modifiedCells[target.rowIndex] = rowMap
                    }
                    editingCellTarget = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    private func beginEditingCell(isInserted: Bool, rowIdx: Int, colIdx: Int, current: SQLCellValue, columns: [String]) {
        cellDraftIsNull = current.isNull
        cellDraftText = current.rawText ?? ""
        editingCellTarget = CellEditTarget(
            isInsertedRow: isInserted,
            rowIndex: rowIdx,
            colIndex: colIdx,
            columnName: colIdx < columns.count ? columns[colIdx] : "Column"
        )
    }

    private func toggleSort(column: String) {
        if let existing = state.sorts.first, existing.column == column {
            if existing.ascending {
                state.sorts = [QuerySortRule(column: column, ascending: false)]
            } else {
                state.sorts = []
            }
        } else {
            state.sorts = [QuerySortRule(column: column, ascending: true)]
        }
        state.offset = 0
        reload()
    }

    private func reload() {
        Task {
            await dbViewModel.loadTableData(
                tabID: tabID,
                connection: connection,
                database: database,
                schema: schema,
                table: table
            )
        }
    }

    private func exportCSV(toFile: Bool) {
        guard let page = state.page else { return }
        let out = SQLDialectHelper.buildExportCSV(columns: page.columns, rows: page.rows)
        deliverExport(out, defaultFilename: "\(table).csv", toFile: toFile)
    }

    private func exportJSON(toFile: Bool) {
        guard let page = state.page else { return }
        let out = SQLDialectHelper.buildExportJSON(columns: page.columns, rows: page.rows)
        deliverExport(out, defaultFilename: "\(table).json", toFile: toFile)
    }

    private func exportSQL(toFile: Bool) {
        guard let page = state.page else { return }
        let out = SQLDialectHelper.buildExportSQLInserts(
            table: table,
            schema: schema,
            engine: connection.engine,
            columns: page.columns,
            rows: page.rows
        )
        deliverExport(out, defaultFilename: "\(table).sql", toFile: toFile)
    }

    private func deliverExport(_ content: String, defaultFilename: String, toFile: Bool) {
        if !toFile {
            dbViewModel.appViewModel?.copyToClipboard(content)
            dbViewModel.statusMessage = "Copied \(defaultFilename) to clipboard"
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultFilename
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
            dbViewModel.statusMessage = "Saved \(url.lastPathComponent)"
        }
    }
}
