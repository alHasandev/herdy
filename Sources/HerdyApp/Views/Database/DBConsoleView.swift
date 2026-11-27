import HerdyCore
import SwiftUI

struct DBConsoleView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var state: ConsoleTabState
    let connection: DatabaseConnectionConfig

    var body: some View {
        VStack(spacing: 0) {
            // Header
            consoleHeader

            Divider()

            // Output Transcript
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if state.entries.isEmpty {
                            Text(placeholderHint)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        ForEach(state.entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("> \(entry.command)")
                                    .font(.caption.monospaced().bold())
                                    .foregroundStyle(Color.accentColor)
                                Text(entry.output)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(entry.isError ? .red : .primary)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(entry.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: state.entries.count) { _, _ in
                    if let last = state.entries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .background(Color.black.opacity(0.03))

            Divider()

            // Command Input Bar
            HStack(spacing: 8) {
                Text(connection.engine == .redis ? "redis:\(state.selectedRedisDB)>" : "sql>")
                    .font(.callout.monospaced().bold())
                    .foregroundStyle(.secondary)

                TextField(
                    connection.engine == .redis ? "Enter Redis command (e.g. GET mykey, SCAN 0 COUNT 50)" : "Enter SQL statement...",
                    text: $state.inputText
                )
                .textFieldStyle(.plain)
                .font(.callout.monospaced())
                .onSubmit {
                    let cmd = state.inputText
                    state.inputText = ""
                    runCommand(cmd)
                }

                Button("Execute") {
                    let cmd = state.inputText
                    state.inputText = ""
                    runCommand(cmd)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isRunning || state.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var consoleHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                consoleTitleLabel
                consoleTargetPicker(compact: false)
                Spacer(minLength: 8)
                redisQuickButtons(compact: false)
                clearButton
            }

            HStack(spacing: 6) {
                consoleTitleLabel
                consoleTargetPicker(compact: true)
                Spacer(minLength: 6)
                redisQuickButtons(compact: true)
                clearButton
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    consoleTitleLabel
                    consoleTargetPicker(compact: true)
                    redisQuickButtons(compact: true)
                    clearButton
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var consoleTitleLabel: some View {
        Label("Interactive Console · \(connection.name)", systemImage: "terminal")
            .font(.headline)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private func consoleTargetPicker(compact: Bool) -> some View {
        if connection.engine == .redis {
            let picker = Picker("DB", selection: $state.selectedRedisDB) {
                ForEach(0..<16, id: \.self) { idx in
                    Text("db\(idx)").tag(idx)
                }
            }
            if compact {
                picker.labelsHidden().frame(width: 80).help("Redis DB")
            } else {
                picker.frame(width: 90)
            }
        } else {
            let dbs = dbViewModel.databasesByConnection[connection.id] ?? []
            if !dbs.isEmpty {
                let picker = Picker("Database", selection: $state.selectedDatabase) {
                    ForEach(dbs, id: \.self) { db in
                        Text(db).tag(db)
                    }
                }
                if compact {
                    picker.labelsHidden().frame(width: 120).help("Database")
                } else {
                    picker.frame(width: 160)
                }
            }
        }
    }

    @ViewBuilder
    private func redisQuickButtons(compact: Bool) -> some View {
        if connection.engine == .redis {
            Button("PING") { runCommand("PING") }
                .fixedSize(horizontal: true, vertical: false)
            Button("DBSIZE") { runCommand("DBSIZE") }
                .fixedSize(horizontal: true, vertical: false)
            Button(compact ? "INFO" : "INFO keyspace") { runCommand("INFO keyspace") }
                .fixedSize(horizontal: true, vertical: false)
                .help("INFO keyspace")
        }
    }

    private var clearButton: some View {
        Button("Clear") {
            state.entries.removeAll()
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var placeholderHint: String {
        switch connection.engine {
        case .redis:
            return "Redis Interactive Console — examples: PING, DBSIZE, KEYS *, GET key, HGETALL hashkey"
        case .mysql:
            return "MySQL Interactive Console — examples: SHOW TABLES;, SELECT VERSION();"
        case .postgresql:
            return "PostgreSQL Interactive Console — examples: SELECT version();, SELECT tablename FROM pg_tables WHERE schemaname='public';"
        }
    }

    private func runCommand(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.commandHistory.append(trimmed)
        state.isRunning = true

        Task {
            do {
                let output: String
                switch connection.engine {
                case .redis:
                    output = try await dbViewModel.dbManager.redis.executeRawCommand(
                        connection,
                        db: state.selectedRedisDB,
                        commandLine: trimmed
                    )
                case .mysql:
                    let db = state.selectedDatabase.isEmpty ? nil : state.selectedDatabase
                    let results = try await dbViewModel.dbManager.mysql.executeSQL(connection, database: db, sql: trimmed)
                    output = formatSQLConsoleResults(results)
                case .postgresql:
                    let db = state.selectedDatabase.isEmpty ? nil : state.selectedDatabase
                    let results = try await dbViewModel.dbManager.postgresql.executeSQL(connection, database: db, sql: trimmed)
                    output = formatSQLConsoleResults(results)
                }
                state.entries.append(ConsoleEntry(command: trimmed, output: output, isError: false))
                state.isRunning = false
            } catch {
                state.entries.append(ConsoleEntry(command: trimmed, output: error.localizedDescription, isError: true))
                state.isRunning = false
            }
        }
    }

    private func formatSQLConsoleResults(_ results: [QueryExecutionResult]) -> String {
        results.map { res in
            if res.columns.isEmpty {
                return res.message ?? "OK"
            }
            let header = res.columns.joined(separator: " | ")
            let lines = res.rows.prefix(50).map { row in
                row.map(\.displayText).joined(separator: " | ")
            }
            return ([header, String(repeating: "-", count: min(80, header.count))] + lines).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
