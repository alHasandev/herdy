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
            dataToolbar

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
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .sheet(item: $editingCellTarget) { target in
            cellEditorSheet(target: target)
        }
    }

    private var dataToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                filterSortButton(compact: false)
                columnsButton(compact: false)
                sqlPreviewButton(compact: false)
                exportMenu(compact: false)
                designButton(compact: false)
                Spacer(minLength: 8)
                viewModePicker(compact: false)
            }

            HStack(spacing: 6) {
                filterSortButton(compact: true)
                columnsButton(compact: true)
                sqlPreviewButton(compact: true)
                exportMenu(compact: true)
                designButton(compact: true)
                Spacer(minLength: 6)
                viewModePicker(compact: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterSortButton(compact: true)
                    columnsButton(compact: true)
                    sqlPreviewButton(compact: true)
                    exportMenu(compact: true)
                    designButton(compact: true)
                    viewModePicker(compact: true)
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
    private func filterSortButton(compact: Bool) -> some View {
        let btn = Button {
            state.showFilterBar.toggle()
            if state.showFilterBar && state.filters.isEmpty, let firstCol = state.page?.columns.first {
                state.filters.append(QueryFilterRule(column: firstCol))
            }
        } label: {
            Label("Filter & Sort", systemImage: "line.3.horizontal.decrease.circle")
        }
        .tint(state.filters.contains(where: \.enabled) ? .accentColor : nil)
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Filter & Sort")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func columnsButton(compact: Bool) -> some View {
        let btn = Button {
            showColumnsPopover.toggle()
        } label: {
            Label("Columns", systemImage: "rectangle.split.3x1")
        }
        .fixedSize(horizontal: true, vertical: false)
        .popover(isPresented: $showColumnsPopover) {
            columnsVisibilityPopover
        }
        if compact {
            btn.labelStyle(.iconOnly).help("Visible Columns")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func sqlPreviewButton(compact: Bool) -> some View {
        let btn = Button {
            showSQLPreviewPopover.toggle()
        } label: {
            Label("SQL", systemImage: "curlybraces")
        }
        .fixedSize(horizontal: true, vertical: false)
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
        if compact {
            btn.labelStyle(.iconOnly).help("Executed SQL")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func exportMenu(compact: Bool) -> some View {
        let menu = Menu {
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
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            menu.labelStyle(.iconOnly).help("Export")
        } else {
            menu
        }
    }

    @ViewBuilder
    private func designButton(compact: Bool) -> some View {
        let btn = Button {
            dbViewModel.openTableDesigner(connection: connection, database: database, schema: schema, table: table)
        } label: {
            Label("Design", systemImage: "slider.horizontal.3")
        }
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Design Table")
        } else {
            btn
        }
    }

    @ViewBuilder
    private func viewModePicker(compact: Bool) -> some View {
        let picker = Picker("View", selection: $state.isFormView) {
            if compact {
                Image(systemName: "tablecells").tag(false)
                Image(systemName: "list.bullet.rectangle").tag(true)
            } else {
                Label("Grid", systemImage: "tablecells").tag(false)
                Label("Form", systemImage: "list.bullet.rectangle").tag(true)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        if compact {
            picker.frame(width: 72).help("Grid / Form View")
        } else {
            picker.frame(width: 130).help("Grid / Form View")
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
                    .labelsHidden()
                    .frame(width: 130)
                    .help("Column")

                    Picker("Operator", selection: $rule.op) {
                        ForEach(QueryFilterOperator.allCases) { op in
                            Text(op.rawValue).tag(op)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                    .help("Operator")

                    if rule.op.requiresValue {
                        TextField("Value", text: $rule.value)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 80, maxWidth: .infinity)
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
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    // MARK: - Grid View

    private func gridView(page: TableDataPage) -> some View {
        GeometryReader { viewport in
            scrollableGrid(page: page, viewportHeight: viewport.size.height)
        }
    }

    private func scrollableGrid(page: TableDataPage, viewportHeight: CGFloat) -> some View {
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
            .frame(minHeight: viewportHeight, alignment: .topLeading)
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
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(width: 150, alignment: .trailing)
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                bottomMutationControls(compact: false)
                Divider().frame(height: 16)
                bottomRefreshButton
                Spacer(minLength: 8)
                bottomPaginationControls(limitWidth: 96)
            }

            HStack(spacing: 6) {
                bottomMutationControls(compact: true)
                Divider().frame(height: 16)
                bottomRefreshButton
                Spacer(minLength: 6)
                bottomPaginationControls(limitWidth: 88)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    bottomMutationControls(compact: true)
                    Divider().frame(height: 16)
                    bottomRefreshButton
                    bottomPaginationControls(limitWidth: 88)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func bottomMutationControls(compact: Bool) -> some View {
        Button {
            guard let page = state.page else { return }
            let blank = Array(repeating: SQLCellValue.null, count: page.columns.count)
            state.insertedRows.append(blank)
        } label: {
            Image(systemName: "plus")
        }
        .fixedSize(horizontal: true, vertical: false)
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
        .fixedSize(horizontal: true, vertical: false)
        .help("Mark / Unmark Selected Record for Deletion")

        if state.hasPendingChanges {
            let applyBtn = Button {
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
            .fixedSize(horizontal: true, vertical: false)

            if compact {
                applyBtn.labelStyle(.iconOnly).help("Apply Changes")
            } else {
                applyBtn
            }

            let discardBtn = Button {
                state.clearPendingChanges()
            } label: {
                Label("Discard", systemImage: "xmark")
            }
            .fixedSize(horizontal: true, vertical: false)

            if compact {
                discardBtn.labelStyle(.iconOnly).help("Discard Changes")
            } else {
                discardBtn
            }
        }
    }

    private var bottomRefreshButton: some View {
        Button {
            reload()
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .fixedSize(horizontal: true, vertical: false)
        .help("Refresh Data")
    }

    @ViewBuilder
    private func bottomPaginationControls(limitWidth: CGFloat) -> some View {
        if let page = state.page {
            let totalPages = max(1, Int(ceil(Double(page.totalCount) / Double(max(1, state.limit)))))
            let currentPage = (state.offset / max(1, state.limit)) + 1

            Text("\(page.totalCount) rows")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Button {
                state.offset = 0
                reload()
            } label: { Image(systemName: "backward.end.fill") }
            .disabled(state.offset == 0)
            .fixedSize(horizontal: true, vertical: false)

            Button {
                state.offset = max(0, state.offset - state.limit)
                reload()
            } label: { Image(systemName: "chevron.left") }
            .disabled(state.offset == 0)
            .fixedSize(horizontal: true, vertical: false)

            Text("Page \(currentPage) / \(totalPages)")
                .font(.caption.monospaced())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Button {
                state.offset += state.limit
                reload()
            } label: { Image(systemName: "chevron.right") }
            .disabled(Int64(state.offset + state.limit) >= page.totalCount)
            .fixedSize(horizontal: true, vertical: false)

            Button {
                state.offset = max(0, (totalPages - 1) * state.limit)
                reload()
            } label: { Image(systemName: "forward.end.fill") }
            .disabled(Int64(state.offset + state.limit) >= page.totalCount)
            .fixedSize(horizontal: true, vertical: false)

            Picker("Limit", selection: $state.limit) {
                ForEach([50, 100, 250, 500, 1000], id: \.self) { lim in
                    Text("\(lim) / page").tag(lim)
                }
            }
            .labelsHidden()
            .frame(width: limitWidth)
            .help("Rows per page")
            .onChange(of: state.limit) { _, _ in
                state.offset = 0
                reload()
            }
        }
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
