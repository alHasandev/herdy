import AppKit
import HerdyCore
import SwiftUI

struct DBQueryEditorView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var state: SQLQueryTabState
    let tabID: UUID

    @State private var showHistoryPopover = false

    private var availableDatabases: [String] {
        dbViewModel.databasesByConnection[state.selectedConnectionID] ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            // Query Editor Toolbar (Navicat QueryDesignViewController)
            HStack(spacing: 8) {
                Picker("Connection", selection: $state.selectedConnectionID) {
                    ForEach(dbViewModel.allConnections.filter { $0.engine.isRelational }) { conn in
                        Text(conn.name).tag(conn.id)
                    }
                }
                .frame(width: 170)

                if !availableDatabases.isEmpty {
                    Picker("Database", selection: $state.selectedDatabase) {
                        ForEach(availableDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                    .frame(width: 150)
                }

                Divider().frame(height: 18)

                Button {
                    Task { await dbViewModel.runQuery(tabID: tabID, selectedOnly: false, explain: false) }
                } label: {
                    Label(state.isRunning ? "Running…" : "Run", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isRunning)
                .keyboardShortcut(.return, modifiers: .command)

                Button {
                    Task { await dbViewModel.runQuery(tabID: tabID, selectedOnly: true, explain: false) }
                } label: {
                    Label("Run Selected", systemImage: "play.rectangle")
                }
                .disabled(state.isRunning || state.selectedSQLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    Task { await dbViewModel.runQuery(tabID: tabID, selectedOnly: false, explain: true) }
                } label: {
                    Label("Explain", systemImage: "wand.and.stars")
                }
                .disabled(state.isRunning)

                Button {
                    state.sqlText = SQLDialectHelper.formatSQL(state.sqlText)
                } label: {
                    Label("Beautify", systemImage: "text.alignleft")
                }

                Spacer()

                Button {
                    showHistoryPopover.toggle()
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .popover(isPresented: $showHistoryPopover) {
                    historyPopover
                }

                Picker("Layout", selection: $state.resultLayout) {
                    ForEach(QueryResultLayout.allCases) { layout in
                        Text(layout.rawValue).tag(layout)
                    }
                }
                .frame(width: 115)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            // Split Editor & Results
            switch state.resultLayout {
            case .bottom:
                VSplitView {
                    SQLCodeEditorView(text: $state.sqlText, selectedText: $state.selectedSQLText)
                        .frame(minHeight: 160)
                    resultsSection
                        .frame(minHeight: 160)
                }
            case .right:
                HSplitView {
                    SQLCodeEditorView(text: $state.sqlText, selectedText: $state.selectedSQLText)
                        .frame(minWidth: 260)
                    resultsSection
                        .frame(minWidth: 280)
                }
            case .full:
                resultsSection
            }
        }
    }

    private var resultsSection: some View {
        VStack(spacing: 0) {
            // Subtab Bar: Result 1..N (pinnable) + Messages + Explain
            HStack(spacing: 6) {
                ForEach(state.resultTabs) { resTab in
                    let isSelected = state.activeBottomSubtab == 0 && (state.activeResultID == resTab.id || (state.activeResultID == nil && state.resultTabs.first?.id == resTab.id))
                    HStack(spacing: 4) {
                        Button {
                            if let idx = state.resultTabs.firstIndex(where: { $0.id == resTab.id }) {
                                state.resultTabs[idx].isPinned.toggle()
                            }
                        } label: {
                            Image(systemName: resTab.isPinned ? "pin.fill" : "pin")
                                .font(.system(size: 9))
                                .foregroundStyle(resTab.isPinned ? .orange : .secondary)
                        }
                        .buttonStyle(.plain)

                        Text(resTab.title)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .onTapGesture {
                        state.activeResultID = resTab.id
                        state.activeBottomSubtab = 0
                    }
                }

                Button("Messages (\(state.messages.count))") {
                    state.activeBottomSubtab = 1
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(state.activeBottomSubtab == 1 ? .accentColor : nil)

                if state.explainResult != nil {
                    Button("Explain") {
                        state.activeBottomSubtab = 2
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(state.activeBottomSubtab == 2 ? .accentColor : nil)
                }

                Spacer()

                if state.activeBottomSubtab == 0, let activeRes = currentResultTab?.result {
                    Text("\(activeRes.rows.count) rows · \(String(format: "%.1f", activeRes.durationMs)) ms")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)

                    Menu("Export") {
                        Button("Copy CSV") {
                            dbViewModel.appViewModel?.copyToClipboard(
                                SQLDialectHelper.buildExportCSV(columns: activeRes.columns, rows: activeRes.rows)
                            )
                        }
                        Button("Copy JSON") {
                            dbViewModel.appViewModel?.copyToClipboard(
                                SQLDialectHelper.buildExportJSON(columns: activeRes.columns, rows: activeRes.rows)
                            )
                        }
                    }
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if state.activeBottomSubtab == 1 {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(state.messages.enumerated()), id: \.offset) { _, msg in
                            Text(msg)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .foregroundStyle(msg.contains("ERROR:") ? .red : .primary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }
            } else if state.activeBottomSubtab == 2, let exp = state.explainResult {
                resultGrid(columns: exp.columns, rows: exp.rows)
            } else if let res = currentResultTab?.result {
                resultGrid(columns: res.columns, rows: res.rows)
            } else {
                Text("Run a SQL statement (⌘↵) to see results here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var currentResultTab: QueryResultTabItem? {
        if let id = state.activeResultID, let found = state.resultTabs.first(where: { $0.id == id }) {
            return found
        }
        return state.resultTabs.first
    }

    private func resultGrid(columns: [String], rows: [[SQLCellValue]]) -> some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                        HStack(spacing: 0) {
                            Text("\(rowIdx + 1)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .center)
                                .padding(.vertical, 5)
                                .background(Color(nsColor: .controlBackgroundColor))

                            ForEach(0..<columns.count, id: \.self) { colIdx in
                                let val = colIdx < row.count ? row[colIdx] : .null
                                Text(val.displayText)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(val.isNull ? .secondary : .primary)
                                    .lineLimit(1)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(width: 165, alignment: .leading)
                                    .overlay(Rectangle().frame(width: 1).foregroundStyle(Color.secondary.opacity(0.14)), alignment: .trailing)
                            }
                        }
                        .background(rowIdx % 2 == 1 ? Color.secondary.opacity(0.03) : Color.clear)
                        Divider()
                    }
                } header: {
                    HStack(spacing: 0) {
                        Text("#")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .center)
                            .padding(.vertical, 6)
                        ForEach(columns, id: \.self) { col in
                            Text(col)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(width: 165, alignment: .leading)
                                .overlay(Rectangle().frame(width: 1).foregroundStyle(Color.secondary.opacity(0.2)), alignment: .trailing)
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(Divider(), alignment: .bottom)
                }
            }
        }
    }

    private var historyPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Query History")
                .font(.headline)
            if dbViewModel.queryHistory.isEmpty {
                Text("No queries executed yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 360, height: 140)
            } else {
                List(dbViewModel.queryHistory) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Circle()
                                .fill(entry.succeeded ? Color.green : Color.red)
                                .frame(width: 6, height: 6)
                            Text(entry.connectionName)
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Text(String(format: "%.1f ms", entry.durationMs))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.sql)
                            .font(.caption2.monospaced())
                            .lineLimit(2)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        state.sqlText = entry.sql
                        showHistoryPopover = false
                    }
                }
                .frame(width: 400, height: 260)
            }
        }
        .padding(12)
    }
}

// MARK: - NSTextView SQL Code Editor with Syntax Highlighting

struct SQLCodeEditorView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedText: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.autoresizingMask = [.width]
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        textView.string = text
        context.coordinator.applyHighlighting(to: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            context.coordinator.applyHighlighting(to: textView)
            let safeLoc = min(selected.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SQLCodeEditorView

        private let keywordPattern = #"\b(SELECT|FROM|WHERE|AND|OR|NOT|IN|IS|NULL|AS|JOIN|LEFT|RIGHT|INNER|OUTER|ON|GROUP|BY|HAVING|ORDER|ASC|DESC|LIMIT|OFFSET|INSERT|INTO|VALUES|UPDATE|SET|DELETE|CREATE|TABLE|DATABASE|SCHEMA|ALTER|DROP|TRUNCATE|INDEX|PRIMARY|KEY|FOREIGN|REFERENCES|UNIQUE|DEFAULT|DISTINCT|UNION|ALL|CASE|WHEN|THEN|ELSE|END|EXPLAIN|SHOW|DESCRIBE|BEGIN|COMMIT|ROLLBACK|START|TRANSACTION)\b"#

        init(_ parent: SQLCodeEditorView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            applyHighlighting(to: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let range = textView.selectedRange()
            if range.length > 0, let swiftRange = Range(range, in: textView.string) {
                parent.selectedText = String(textView.string[swiftRange])
            } else {
                parent.selectedText = ""
            }
        }

        func applyHighlighting(to textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let fullRange = NSRange(location: 0, length: storage.length)
            let selected = textView.selectedRange()

            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: fullRange)
            storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), range: fullRange)

            let str = storage.string
            if let kwRegex = try? NSRegularExpression(pattern: keywordPattern, options: [.caseInsensitive]) {
                for match in kwRegex.matches(in: str, range: fullRange) {
                    storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: match.range)
                    storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold), range: match.range)
                }
            }
            if let numRegex = try? NSRegularExpression(pattern: #"\b\d+(\.\d+)?\b"#) {
                for match in numRegex.matches(in: str, range: fullRange) {
                    storage.addAttribute(.foregroundColor, value: NSColor.systemPurple, range: match.range)
                }
            }
            if let strRegex = try? NSRegularExpression(pattern: #"'([^'\\]|\\.|'')*'"#) {
                for match in strRegex.matches(in: str, range: fullRange) {
                    storage.addAttribute(.foregroundColor, value: NSColor.systemRed, range: match.range)
                }
            }
            if let commentRegex = try? NSRegularExpression(pattern: #"(--[^\n]*|/\*[\s\S]*?\*/)"#) {
                for match in commentRegex.matches(in: str, range: fullRange) {
                    storage.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: match.range)
                }
            }
            storage.endEditing()
            textView.setSelectedRange(selected)
        }
    }
}
