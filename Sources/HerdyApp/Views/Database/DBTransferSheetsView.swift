import AppKit
import HerdyCore
import SwiftUI
import UniformTypeIdentifiers

struct DBExportSheetView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let request: DBTransferRequest
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDatabase: String = ""
    @State private var selectedSchema: String = "" // "" means all schemas in PostgreSQL
    @State private var exportAllTables: Bool = true
    @State private var selectedTables: Set<String> = []
    @State private var format: DatabaseExportFormat = .sql
    @State private var mode: DatabaseExportMode = .structureAndData
    @State private var includeDropStatements: Bool = true
    @State private var singleTransaction: Bool = true
    @State private var includeRoutinesAndTriggers: Bool = true
    @State private var noOwnerAndPrivileges: Bool = true
    @State private var outputPath: String = ""

    @State private var isExporting: Bool = false
    @State private var errorMessage: String?
    @State private var result: DatabaseTransferResult?

    private var connection: DatabaseConnectionConfig {
        request.connection
    }

    private var availableDatabases: [String] {
        dbViewModel.databasesByConnection[connection.id] ?? []
    }

    private var availableSchemas: [String] {
        guard connection.engine == .postgresql, !selectedDatabase.isEmpty else { return [] }
        return dbViewModel.schemasByConnDB["\(connection.id)::\(selectedDatabase)"] ?? []
    }

    private var availableTables: [String] {
        guard !selectedDatabase.isEmpty else { return [] }
        let targetSchema: String? = connection.engine == .postgresql
            ? (selectedSchema.isEmpty ? "public" : selectedSchema)
            : nil
        return dbViewModel.objects(for: connection.id, database: selectedDatabase, schema: targetSchema)
            .filter { $0.kind == .table }
            .map(\.name)
    }

    private var supportedFormats: [DatabaseExportFormat] {
        DatabaseExportFormat.supportedFormats(for: connection.engine)
    }

    private var canExport: Bool {
        if isExporting { return false }
        if selectedDatabase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if outputPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if !exportAllTables && selectedTables.isEmpty { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "square.and.arrow.up")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export Database")
                        .font(.title3.bold())
                    Text("\(connection.name) · \(connection.engine.displayName) (\(connection.host):\(String(connection.port)))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Form {
                if availableDatabases.isEmpty {
                    TextField("Database Name", text: $selectedDatabase)
                } else {
                    Picker("Database", selection: $selectedDatabase) {
                        ForEach(availableDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                }

                if connection.engine == .postgresql {
                    Picker("Schema", selection: $selectedSchema) {
                        Text("All Schemas").tag("")
                        ForEach(availableSchemas, id: \.self) { sc in
                            Text(sc).tag(sc)
                        }
                    }
                }

                Picker("Tables", selection: $exportAllTables) {
                    Text("All Tables").tag(true)
                    Text("Selected Tables (\(selectedTables.count))").tag(false)
                }
                .pickerStyle(.radioGroup)

                if !exportAllTables {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Choose tables from \(selectedSchema.isEmpty ? selectedDatabase : selectedSchema):")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Select All") {
                                selectedTables = Set(availableTables)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            Button("Clear") {
                                selectedTables.removeAll()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }

                        if availableTables.isEmpty {
                            Text("No tables loaded yet for this database/schema.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(availableTables, id: \.self) { tbl in
                                        Toggle(tbl, isOn: Binding(
                                            get: { selectedTables.contains(tbl) },
                                            set: { isOn in
                                                if isOn { selectedTables.insert(tbl) }
                                                else { selectedTables.remove(tbl) }
                                            }
                                        ))
                                        .toggleStyle(.checkbox)
                                        .font(.caption.monospaced())
                                    }
                                }
                                .padding(6)
                            }
                            .frame(height: 110)
                            .background(Color.secondary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }

                Picker("Format", selection: $format) {
                    ForEach(supportedFormats) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .onChange(of: format) { _, newFormat in
                    if !outputPath.isEmpty {
                        outputPath = DatabaseDumpManager.replaceFileExtension(in: outputPath, with: newFormat)
                    }
                }

                Picker("Contents", selection: $mode) {
                    ForEach(DatabaseExportMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }

                if mode != .dataOnly && !(connection.engine == .postgresql && format == .pgCustom) {
                    Toggle("Include DROP statements", isOn: $includeDropStatements)
                }

                if connection.engine == .mysql {
                    if mode != .structureOnly {
                        Toggle("Single transaction (consistent InnoDB snapshot)", isOn: $singleTransaction)
                    }
                    if mode != .dataOnly {
                        Toggle("Include routines & triggers", isOn: $includeRoutinesAndTriggers)
                    }
                }

                if connection.engine == .postgresql {
                    Toggle("Omit owner & privileges (--no-owner --no-privileges)", isOn: $noOwnerAndPrivileges)
                }

                HStack(spacing: 8) {
                    TextField("Output file path", text: $outputPath)
                        .font(.caption.monospaced())
                    Button("Choose…") {
                        chooseOutputFile()
                    }
                }
            }
            .formStyle(.grouped)

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(result.summary)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.filePath)])
                        }
                        .controlSize(.small)
                    }
                    if !result.warnings.isEmpty {
                        Text(result.warnings.joined(separator: "\n"))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.orange)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            HStack {
                if isExporting {
                    ProgressView().controlSize(.small)
                    Text("Exporting \(selectedDatabase)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(result == nil ? "Cancel" : "Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Export") {
                    runExport()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canExport)
            }
        }
        .padding(20)
        .frame(width: 560, height: 590)
        .onAppear {
            initializeState()
        }
        .onChange(of: selectedDatabase) { _, newDB in
            loadMetadataForDatabase(newDB)
        }
        .onChange(of: selectedSchema) { _, newSchema in
            guard !selectedDatabase.isEmpty else { return }
            Task {
                try? await dbViewModel.loadObjects(
                    connection: connection,
                    database: selectedDatabase,
                    schema: newSchema.isEmpty ? "public" : newSchema
                )
            }
        }
    }

    private func initializeState() {
        selectedDatabase = request.database
            ?? availableDatabases.first(where: { $0 == connection.defaultDatabase })
            ?? availableDatabases.first
            ?? connection.defaultDatabase

        selectedSchema = request.schema ?? ""
        if !request.tables.isEmpty {
            exportAllTables = false
            selectedTables = Set(request.tables)
        }
        format = supportedFormats.first ?? .sql

        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
        let defaultName = DatabaseDumpManager.suggestedExportFilename(
            database: selectedDatabase,
            tables: request.tables,
            format: format
        )
        outputPath = downloads.appendingPathComponent(defaultName).path

        Task {
            if availableDatabases.isEmpty {
                await dbViewModel.connect(connection, openDefaultTab: false)
                if selectedDatabase.isEmpty {
                    selectedDatabase = (dbViewModel.databasesByConnection[connection.id] ?? []).first ?? ""
                }
            }
            if !selectedDatabase.isEmpty {
                loadMetadataForDatabase(selectedDatabase)
            }
        }
    }

    private func loadMetadataForDatabase(_ db: String) {
        guard !db.isEmpty else { return }
        Task {
            if connection.engine == .postgresql {
                try? await dbViewModel.loadSchemas(connection: connection, database: db)
                let targetSchema = selectedSchema.isEmpty ? "public" : selectedSchema
                try? await dbViewModel.loadObjects(connection: connection, database: db, schema: targetSchema)
            } else {
                try? await dbViewModel.loadObjects(connection: connection, database: db, schema: nil)
            }
        }
    }

    private func chooseOutputFile() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let fallbackName = DatabaseDumpManager.suggestedExportFilename(
            database: selectedDatabase,
            tables: exportAllTables ? [] : Array(selectedTables).sorted(),
            format: format
        )
        if !outputPath.isEmpty {
            let url = URL(fileURLWithPath: outputPath)
            panel.directoryURL = url.deletingLastPathComponent()
            panel.nameFieldStringValue = url.lastPathComponent
        } else {
            panel.nameFieldStringValue = fallbackName
        }

        if panel.runModal() == .OK, let url = panel.url {
            outputPath = DatabaseDumpManager.replaceFileExtension(in: url.path, with: format)
        }
    }

    private func runExport() {
        isExporting = true
        errorMessage = nil
        result = nil

        let chosenTables = exportAllTables ? [] : Array(selectedTables).sorted()
        let opts = DatabaseExportOptions(
            database: selectedDatabase.trimmingCharacters(in: .whitespacesAndNewlines),
            schema: (connection.engine == .postgresql && !selectedSchema.isEmpty) ? selectedSchema : nil,
            tables: chosenTables,
            mode: mode,
            format: format,
            includeDropStatements: includeDropStatements,
            singleTransaction: singleTransaction,
            includeRoutinesAndTriggers: includeRoutinesAndTriggers,
            noOwnerAndPrivileges: noOwnerAndPrivileges,
            outputPath: outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        Task {
            do {
                let res = try await dbViewModel.performExport(connection: connection, options: opts)
                result = res
                isExporting = false
            } catch {
                errorMessage = error.localizedDescription
                isExporting = false
            }
        }
    }
}

struct DBImportSheetView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let request: DBTransferRequest
    @Environment(\.dismiss) private var dismiss

    @State private var createNewDatabase: Bool = false
    @State private var selectedDatabase: String = ""
    @State private var newDatabaseName: String = ""
    @State private var inputPath: String = ""
    @State private var detectedFormat: DatabaseImportDetectedFormat?
    @State private var inputFileSizeText: String?

    @State private var stopOnError: Bool = true
    @State private var cleanBeforeRestore: Bool = false
    @State private var disableForeignKeyChecks: Bool = false
    @State private var convertMariaDBDump: Bool = false

    @State private var pendingFix: DatabaseImportOptions?
    @State private var isImporting: Bool = false
    @State private var errorMessage: String?
    @State private var result: DatabaseTransferResult?

    private var connection: DatabaseConnectionConfig {
        request.connection
    }

    private var availableDatabases: [String] {
        dbViewModel.databasesByConnection[connection.id] ?? []
    }

    private var resolvedTargetDatabase: String {
        createNewDatabase
            ? newDatabaseName.trimmingCharacters(in: .whitespacesAndNewlines)
            : selectedDatabase.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isUnsupportedFormatForMySQL: Bool {
        connection.engine == .mysql && detectedFormat == .pgCustomArchive
    }

    private var canImport: Bool {
        if isImporting { return false }
        if resolvedTargetDatabase.isEmpty { return false }
        if inputPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if isUnsupportedFormatForMySQL { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "square.and.arrow.down")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Database")
                        .font(.title3.bold())
                    Text("\(connection.name) · \(connection.engine.displayName) (\(connection.host):\(String(connection.port)))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Form {
                Picker("Target", selection: $createNewDatabase) {
                    Text("Existing Database").tag(false)
                    Text("Create New Database").tag(true)
                }
                .pickerStyle(.segmented)

                if createNewDatabase {
                    TextField("New Database Name", text: $newDatabaseName)
                } else if availableDatabases.isEmpty {
                    TextField("Database Name", text: $selectedDatabase)
                } else {
                    Picker("Database", selection: $selectedDatabase) {
                        ForEach(availableDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Source SQL or dump file", text: $inputPath)
                            .font(.caption.monospaced())
                            .onChange(of: inputPath) { _, newPath in
                                updateFileInspection(path: newPath)
                            }
                        Button("Choose File…") {
                            chooseInputFile()
                        }
                    }

                    if let fmt = detectedFormat {
                        HStack(spacing: 8) {
                            Text("Detected: \(fmt.displayName)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(isUnsupportedFormatForMySQL ? Color.red.opacity(0.15) : Color.accentColor.opacity(0.14))
                                .foregroundStyle(isUnsupportedFormatForMySQL ? .red : Color.accentColor)
                                .clipShape(Capsule())
                            if let size = inputFileSizeText {
                                Text(size)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if isUnsupportedFormatForMySQL {
                                Text("PostgreSQL custom dump cannot be imported into MySQL.")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }

                Toggle("Stop on first error", isOn: $stopOnError)

                if connection.engine == .mysql {
                    Toggle("Convert MariaDB dump for MySQL", isOn: $convertMariaDBDump)
                        .help("Adjust MariaDB-specific SQL to match the destination MySQL version before importing.")
                    Toggle("Disable foreign key checks during import", isOn: $disableForeignKeyChecks)
                }

                if connection.engine == .postgresql && detectedFormat == .pgCustomArchive {
                    Toggle("Clean (DROP) existing objects before restore", isOn: $cleanBeforeRestore)
                }
            }
            .formStyle(.grouped)

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(result.summary)
                            .font(.callout.weight(.medium))
                    }
                    if !result.warnings.isEmpty {
                        Text(result.warnings.joined(separator: "\n"))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.orange)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            HStack {
                if isImporting {
                    ProgressView().controlSize(.small)
                    Text("Importing into \(resolvedTargetDatabase)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(result == nil ? "Cancel" : "Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Import") {
                    runImport()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canImport)
            }
        }
        .padding(20)
        .frame(width: 540, height: 470)
        .alert("Unsupported MySQL collation", isPresented: Binding(
            get: { pendingFix != nil },
            set: { if !$0 { pendingFix = nil } }
        ), presenting: pendingFix) { options in
            Button("Fix & Import") {
                var fixed = options
                fixed.fixUnsupportedCollation = true
                performImport(fixed)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This server does not support utf8mb4_0900_ai_ci. Herdy can use utf8mb4_unicode_ci in a temporary copy. Sorting and unique key comparisons may change. The original file stays unchanged.")
        }
        .onAppear {
            selectedDatabase = request.database
                ?? availableDatabases.first(where: { $0 == connection.defaultDatabase })
                ?? availableDatabases.first
                ?? connection.defaultDatabase

            Task {
                if availableDatabases.isEmpty {
                    await dbViewModel.connect(connection, openDefaultTab: false)
                    if selectedDatabase.isEmpty {
                        selectedDatabase = (dbViewModel.databasesByConnection[connection.id] ?? []).first ?? ""
                    }
                }
            }
        }
    }

    private func chooseInputFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = []
        for ext in ["sql", "gz", "dump", "dmp", "backup"] {
            if let ut = UTType(filenameExtension: ext) {
                types.append(ut)
            }
        }
        if !types.isEmpty {
            panel.allowedContentTypes = types
        }
        if panel.runModal() == .OK, let url = panel.url {
            inputPath = url.path
            updateFileInspection(path: url.path)
        }
    }

    private func updateFileInspection(path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.fileExists(atPath: trimmed) else {
            detectedFormat = nil
            inputFileSizeText = nil
            return
        }
        detectedFormat = DatabaseDumpManager.detectImportFormat(atPath: trimmed)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: trimmed),
           let size = (attrs[.size] as? NSNumber)?.int64Value {
            inputFileSizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        } else {
            inputFileSizeText = nil
        }
    }

    private func runImport() {
        errorMessage = nil
        result = nil

        let opts = DatabaseImportOptions(
            database: resolvedTargetDatabase,
            inputPath: inputPath.trimmingCharacters(in: .whitespacesAndNewlines),
            createDatabaseIfMissing: createNewDatabase,
            stopOnError: stopOnError,
            cleanBeforeRestore: cleanBeforeRestore,
            disableForeignKeyChecks: disableForeignKeyChecks,
            convertMariaDBDump: convertMariaDBDump
        )

        performImport(opts)
    }

    private func performImport(_ opts: DatabaseImportOptions) {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let res = try await dbViewModel.performImport(connection: connection, options: opts)
                result = res
            } catch is UnsupportedImportCollation {
                pendingFix = opts
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
