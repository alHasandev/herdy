import Foundation

public struct CodeGraphSymbol: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let kind: String
    public let line: Int?

    public var displayName: String {
        guard ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "fallback"].contains(name),
              let routes = path.range(of: "src/routes/", options: .backwards),
              routes.lowerBound == path.startIndex || path[path.index(before: routes.lowerBound)] == "/",
              let filename = path.split(separator: "/").last,
              filename == "+server.ts" || filename == "+server.js" else { return name }
        let route = path[routes.upperBound...].split(separator: "/").dropLast()
            .filter { !($0.hasPrefix("(") && $0.hasSuffix(")")) }
        return "\(name) /\(route.joined(separator: "/"))"
    }

    public var hasIndexLocalID: Bool { id.hasPrefix(CodeGraphQuery.indexLocalIDPrefix) }
}

public struct CodeGraphResults: Equatable, Sendable {
    public let symbols: [CodeGraphSymbol]
    public let isTruncated: Bool

    init(_ symbols: [CodeGraphSymbol], limit: Int) {
        self.symbols = Array(symbols.prefix(limit))
        isTruncated = symbols.count > limit
    }
}

public struct CodeCallGraph: Equatable, Sendable {
    public static let diagramTableLimit = 20

    public let focus: CodeGraphSymbol
    public let callers: CodeGraphResults
    public let callees: CodeGraphResults
    public let tableReferences: [CodeGraphTableReference]

    public var diagramTables: [CodeGraphTable] {
        var seen: Set<CodeGraphTable> = []
        return tableReferences.map(\.table).filter { seen.insert($0).inserted }
    }
}

public struct CodeGraphIndexStatus: Equatable, Sendable {
    public let storage: URL
    public let isAvailable: Bool
    public let indexedAt: Date?
    public let headDiffers: Bool
    public let hasLocalChanges: Bool?
}

public enum CodeGraphError: LocalizedError {
    case projectUnavailable
    case notGitWorktree
    case gitNexusUnavailable
    case invalidResponse
    case commandFailed(String)
    case symbolNotFound

    public var errorDescription: String? {
        switch self {
        case .projectUnavailable: return "The site folder is unavailable."
        case .notGitWorktree: return "Code Graph requires a Git worktree and a working Git installation."
        case .gitNexusUnavailable: return "Install GitNexus and its required Node.js runtime separately, then try again."
        case .invalidResponse: return "This GitNexus response could not be read. Code Graph was tested with GitNexus 1.6.12."
        case .commandFailed(let message): return message
        case .symbolNotFound: return "This symbol is no longer in the index. Search for it again."
        }
    }
}

public actor CodeGraphIndex {
    private static let symbolLimit = 50

    private struct IndexMetadata: Decodable {
        let indexedAt: String?
        let lastCommit: String?
    }

    private struct RegistryEntry: Decodable {
        let path: String
        let storagePath: String
    }

    private var refreshJobs: [URL: Task<Void, Error>] = [:]
    private let registryHome: URL

    public init() {
        let configuredHome = ProcessInfo.processInfo.environment["GITNEXUS_HOME"]
        registryHome = configuredHome.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".gitnexus", isDirectory: true)
    }

    init(registryHome: URL) {
        self.registryHome = registryHome
    }

    public func worktree(for sitePath: String) async throws -> URL {
        let site = URL(fileURLWithPath: sitePath, isDirectory: true)
        guard (try? site.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw CodeGraphError.projectUnavailable
        }
        guard let root = try await git(["rev-parse", "--show-toplevel"], in: site), !root.isEmpty else {
            throw CodeGraphError.notGitWorktree
        }
        return URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
    }

    public func status(in root: URL) async throws -> CodeGraphIndexStatus {
        try await waitForRefresh(in: root)
        let storage = storageDirectory(in: root)
        let decoder = JSONDecoder()
        let meta = ["gitnexus.json", "meta.json"].lazy.compactMap { name in
            (try? Data(contentsOf: storage.appendingPathComponent(name))).flatMap {
                try? decoder.decode(IndexMetadata.self, from: $0)
            }
        }.first
        async let head = git(["rev-parse", "HEAD"], in: root)
        async let changes = git(["status", "--porcelain", "--untracked-files=normal"], in: root)
        let currentCommit = try await head
        let changedFiles = try await changes
        let indexedCommit = meta?.lastCommit
        return CodeGraphIndexStatus(
            storage: storage,
            isAvailable: meta != nil && FileManager.default.fileExists(atPath: storage.appendingPathComponent("lbug").path),
            indexedAt: meta?.indexedAt.flatMap(Self.indexDate),
            headDiffers: currentCommit != nil && indexedCommit != nil && currentCommit != indexedCommit,
            hasLocalChanges: changedFiles.map { !$0.isEmpty }
        )
    }

    public func checkAvailability() async throws {
        _ = try await runGitNexus(["--version"], timeout: 10)
    }

    public func refresh(in root: URL) async throws {
        if let job = refreshJobs[root] {
            return try await job.value
        }
        let storage = storageDirectory(in: root)
        let job = Task {
            _ = try await runGitNexus(
                ["analyze", "--index-only", "--allow-duplicate-name", root.path],
                timeout: 900,
                storage: storage
            )
        }
        refreshJobs[root] = job
        defer { refreshJobs[root] = nil }
        try await job.value
    }

    public func browseSymbols(in root: URL) async throws -> CodeGraphResults {
        let limit = Self.symbolLimit
        let rows = try await query("""
            MATCH (n) WHERE \(CodeGraphQuery.callable())
            OPTIONAL MATCH (n)-[r:CodeRelation]->(callee)
            WHERE r.type = "CALLS" AND \(CodeGraphQuery.callable("callee"))
            WITH n, count(callee) AS outgoing
            \(CodeGraphQuery.sourcePath(preserving: ", outgoing"))
            \(CodeGraphQuery.projection())
            ORDER BY CASE WHEN outgoing > 0 THEN 0 ELSE 1 END, lower(n.name), sourcePath, symbol.id
            LIMIT \(limit + 1)
            """, in: root)
        return CodeGraphResults(rows, limit: limit)
    }

    public func search(_ term: String, in root: URL) async throws -> CodeGraphResults {
        let term = String(term.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
        let limit = Self.symbolLimit
        guard !term.isEmpty else { return CodeGraphResults([], limit: limit) }
        let rows = try await query(CodeGraphQuery.search(term, limit: limit + 1), in: root)
        return CodeGraphResults(rows, limit: limit)
    }

    public func featureSymbols(
        in root: URL, site: URL, search: String = "", relatedTo ids: [String] = []
    ) async throws -> CodeGraphResults {
        let scope = try CodeGraphQuery.featureScope(site: site, root: root)
        let term = String(search.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
        let limit = Self.symbolLimit
        let statement: String
        if !ids.isEmpty {
            let values = try ids.prefix(16).map(CodeGraphQuery.literal).joined(separator: ", ")
            statement = """
                MATCH (focus)-[r:CodeRelation]-(n)
                WHERE \(CodeGraphQuery.symbolID("focus")) IN [\(values)] AND r.type = "CALLS" AND \(CodeGraphQuery.callable())
                WITH DISTINCT n
                \(CodeGraphQuery.sourcePath())
                WITH n, sourcePath WHERE true\(scope)
                \(CodeGraphQuery.projection())
                ORDER BY sourcePath, n.startLine, symbol.id LIMIT \(limit + 1)
                """
        } else if !term.isEmpty {
            statement = try CodeGraphQuery.search(term, limit: limit + 1, scope: scope)
        } else {
            statement = """
                MATCH (n)
                WHERE \(CodeGraphQuery.callable())
                \(CodeGraphQuery.sourcePath())
                WITH n, sourcePath WHERE true\(scope)
                OPTIONAL MATCH (n)-[r:CodeRelation]->(callee)
                WHERE r.type = "CALLS" AND \(CodeGraphQuery.callable("callee"))
                WITH n, sourcePath, count(callee) AS outgoing
                \(CodeGraphQuery.projection())
                ORDER BY CASE
                    WHEN lower(sourcePath) CONTAINS "route" OR lower(sourcePath) CONTAINS "controller" THEN 0
                    WHEN lower(n.name) IN ["main", "init", "start", "run", "body"] THEN 1
                    WHEN outgoing > 0 THEN 2 ELSE 3 END,
                    sourcePath, n.startLine, symbol.id LIMIT \(limit + 1)
                """
        }
        return CodeGraphResults(try await query(statement, in: root), limit: limit)
    }

    public func calls(for id: String, in root: URL) async throws -> CodeCallGraph {
        let value = try CodeGraphQuery.literal(id)
        let limit = 20
        async let focus = indexedQuery("""
            MATCH (n) WHERE \(CodeGraphQuery.symbolID("n")) = \(value) AND \(CodeGraphQuery.callable())
            \(CodeGraphQuery.sourcePath())
            \(CodeGraphQuery.projection(includeContent: true)) LIMIT 1
            """, in: root)
        async let callers = neighbors(pattern: "(n)-[r:CodeRelation]->(focus)", focus: value, limit: limit, in: root)
        async let callees = neighbors(
            pattern: "(focus)-[r:CodeRelation]->(n)", focus: value, limit: limit, includeContent: true, in: root
        )
        guard let indexedFocus = try await focus.first else { throw CodeGraphError.symbolNotFound }
        let (incoming, outgoing) = try await (callers, callees)
        let visibleCallees = outgoing.prefix(limit).filter { $0.symbol.id != id }
        let references = CodeGraphDatabase.references(in: [indexedFocus] + visibleCallees, root: root)
        return CodeCallGraph(
            focus: indexedFocus.symbol,
            callers: CodeGraphResults(incoming.map(\.symbol), limit: limit),
            callees: CodeGraphResults(outgoing.map(\.symbol), limit: limit),
            tableReferences: references
        )
    }

    public nonisolated static func sourceURL(for relativePath: String, in root: URL) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let source = root.appendingPathComponent(relativePath).resolvingSymlinksInPath().standardizedFileURL
        guard source.pathComponents.starts(with: root.pathComponents),
              source.pathComponents.count > root.pathComponents.count,
              (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return nil
        }
        return source
    }

    private func neighbors(
        pattern: String, focus: String, limit: Int, includeContent: Bool = false, in root: URL
    ) async throws -> [CodeGraphQuery.IndexedSymbol] {
        try await indexedQuery("""
            MATCH \(pattern)
            WHERE \(CodeGraphQuery.symbolID("focus")) = \(focus) AND r.type = "CALLS" AND \(CodeGraphQuery.callable())
            WITH DISTINCT n
            \(CodeGraphQuery.sourcePath())
            \(CodeGraphQuery.projection(includeContent: includeContent))
            ORDER BY n.name, sourcePath, symbol.id LIMIT \(limit + 1)
            """, in: root)
    }

    private func query(_ statement: String, in root: URL) async throws -> [CodeGraphSymbol] {
        try await indexedQuery(statement, in: root).map(\.symbol)
    }

    private func indexedQuery(_ statement: String, in root: URL) async throws -> [CodeGraphQuery.IndexedSymbol] {
        try await waitForRefresh(in: root)
        try Task.checkCancellation()
        let output = try await runGitNexus(["cypher", "--repo", root.path, statement], timeout: 30)
        try Task.checkCancellation()
        return try CodeGraphQuery.decodeRows(output)
    }

    private func waitForRefresh(in root: URL) async throws {
        try await refreshJobs[root]?.value
    }

    private func git(_ arguments: [String], in root: URL) async throws -> String? {
        let result = try await DatabaseClientLocator.runProcessAsync(
            executable: "/usr/bin/git",
            arguments: ["-C", root.path, "-c", "core.fsmonitor=false"] + arguments,
            extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0"],
            timeoutSeconds: 10
        )
        guard result.exitCode == 0 else { return nil }
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func storageDirectory(in root: URL) -> URL {
        if let data = try? Data(contentsOf: registryHome.appendingPathComponent("registry.json")),
           let registry = try? JSONDecoder().decode([RegistryEntry].self, from: data),
           let entry = registry.first(where: {
               URL(fileURLWithPath: $0.path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL == root
           }) {
            return URL(fileURLWithPath: entry.storagePath, isDirectory: true)
        }
        return root.appendingPathComponent(".gitnexus", isDirectory: true)
    }

    private static func indexDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private nonisolated func runGitNexus(
        _ arguments: [String], timeout: TimeInterval, storage: URL? = nil
    ) async throws -> Data {
        let home = NSHomeDirectory()
        let environment = ProcessInfo.processInfo.environment
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let directories = path.filter { $0.hasPrefix("/") } + [
            "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin",
            "\(home)/.npm-global/bin", "\(home)/.npm/bin", "\(home)/.bun/bin", "/usr/bin", "/bin"
        ]
        guard let executable = directories.lazy.map({ "\($0)/gitnexus" })
            .first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw CodeGraphError.gitNexusUnavailable
        }
        var overrides = [
            "PATH": directories.joined(separator: ":"),
            "GITNEXUS_HOME": registryHome.path,
            "GITNEXUS_NO_UPDATE_NOTIFIER": "1"
        ]
        if let storage {
            // Scope any globally configured index directory to this specific worktree.
            overrides["GITNEXUS_STORAGE_PATH"] = storage.path
        }
        let result = try await DatabaseClientLocator.runProcessAsync(
            executable: executable,
            arguments: arguments,
            extraEnvironment: overrides,
            timeoutSeconds: timeout
        )
        guard result.exitCode == 0 else {
            let details = [result.stdout, result.stderr]
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if details.contains("env: node:") { throw CodeGraphError.gitNexusUnavailable }
            let summary = details.isEmpty ? "" : " " + String(details.suffix(800))
            throw CodeGraphError.commandFailed("GitNexus exited with status \(result.exitCode).\(summary)")
        }
        return result.stdout
    }
}

enum CodeGraphQuery {
    static let indexLocalIDPrefix = "lbug:"

    static func symbolID(_ node: String) -> String {
        // Some GitNexus indexes omit the external ID even though the graph edges still resolve.
        #"coalesce(nullif(\#(node).id, ""), "\#(indexLocalIDPrefix)" + CAST(id(\#(node)) AS STRING))"#
    }

    static func sourcePath(preserving columns: String = "") -> String {
        """
        OPTIONAL MATCH (source:File)-[definition:CodeRelation]->(n)
        WHERE definition.type = "DEFINES" AND (n.filePath = "" OR n.filePath IS NULL)
        WITH n\(columns), coalesce(nullif(n.filePath, ""), min(source.filePath), "") AS sourcePath
        """
    }

    struct IndexedSymbol {
        let symbol: CodeGraphSymbol
        let content: String?
        let endLine: Int?
    }

    static func projection(includeContent: Bool = false) -> String {
        let content = includeContent ? ", content: n.content, endLine: n.endLine" : ""
        return "RETURN {id: \(symbolID("n")), name: n.name, path: sourcePath, kind: labels(n), line: n.startLine\(content)} AS symbol"
    }

    private static let ignoredSearchWords: Set<String> = [
        "cara", "dan", "dengan", "di", "fitur", "untuk", "yang",
        "and", "feature", "for", "how", "the", "to", "with"
    ]

    private static let searchAliases: [String: [String]] = [
        "ai": ["artificial intelligence", "artificialintelligence", "kecerdasan buatan"],
        "aksi": ["action"],
        "akun": ["account"],
        "analisa": ["analis", "analy"],
        "analisis": ["analis", "analy"],
        "analysis": ["analis", "analy"],
        "analyze": ["analis", "analy"],
        "laporan": ["report"],
        "masuk": ["login", "signin", "sign_in"],
        "menganalisis": ["analis", "analy"],
        "notifikasi": ["notification", "notify"],
        "pembayaran": ["payment"],
        "pengaturan": ["setting"],
        "pengguna": ["user"],
        "pencarian": ["search"],
        "persetujuan": ["approv"],
        "rencana": ["plan"],
        "unduh": ["download"],
        "unggah": ["upload"]
    ]

    static func featureScope(site: URL, root: URL) throws -> String {
        let siteComponents = site.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let rootComponents = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard siteComponents.starts(with: rootComponents) else { throw CodeGraphError.projectUnavailable }
        let relative = siteComponents.dropFirst(rootComponents.count).joined(separator: "/")
        guard !relative.isEmpty else { return "" }
        return " AND sourcePath STARTS WITH \(try literal(relative + "/"))"
    }

    static func search(_ term: String, limit: Int, scope: String = "") throws -> String {
        let term = term.lowercased()
        let value = try literal(term)
        let directRank = """
            CASE WHEN lower(n.name) = \(value) THEN 0
                 WHEN lower(n.name) CONTAINS \(value) OR lower(sourcePath) CONTAINS \(value) THEN 1
                 ELSE 2 END
            """

        var seen: Set<String> = []
        let keywords = term.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { word in
            (word.count >= 3 || word == "ai") && !ignoredSearchWords.contains(word) && seen.insert(word).inserted
        }
        let isPath = term.contains("/") || term.contains("\\")
        let isFeatureQuery = term.contains(where: \.isWhitespace) || searchAliases[term] != nil
        guard !isPath, isFeatureQuery, !keywords.isEmpty else {
            return """
                MATCH (n)
                WHERE \(callable())
                \(sourcePath())
                WITH n, sourcePath
                WHERE (lower(n.name) CONTAINS \(value) OR lower(sourcePath) CONTAINS \(value))\(scope)
                \(projection())
                ORDER BY CASE WHEN lower(n.name) = \(value) THEN 0 ELSE 1 END, n.name, sourcePath, symbol.id
                LIMIT \(limit)
                """
        }

        // Matching more terms takes priority over where they occur.
        let scorePerMatch = 100
        // Recognize a standalone acronym or a camel-case segment such as analyzeAIActionPlan.
        let aiAcronym = try literal("(^|[^A-Za-z0-9])[Aa][Ii]($|[^A-Za-z0-9])|(AI|Ai)($|[^A-Za-z0-9]|[A-Z][a-z])")
        let scores = try keywords.prefix(8).map { word in
            let spellings = (word == "ai" ? [] : [word]) + (searchAliases[word] ?? [])
            let variants = try spellings.map(literal)
            func matches(_ field: String, caseSensitive original: String) -> String {
                var predicates = variants.map { "\(field) CONTAINS \($0)" }
                if word == "ai" {
                    predicates.append("regexp_matches(\(original), \(aiAcronym))")
                }
                return predicates.joined(separator: " OR ")
            }
            return """
                CASE WHEN \(matches("symbolName", caseSensitive: "n.name")) THEN \(scorePerMatch + 3)
                     WHEN \(matches("filePath", caseSensitive: "sourcePath")) THEN \(scorePerMatch + 2)
                     WHEN \(matches("description", caseSensitive: "n.description"))
                          OR \(matches("content", caseSensitive: "n.content")) THEN \(scorePerMatch + 1)
                     ELSE 0 END
                """
        }
        let minimumScore = scorePerMatch * min(keywords.count, 2)
        return """
            MATCH (n) WHERE \(callable())
            \(sourcePath())
            WITH n, sourcePath WHERE true\(scope)
            WITH n, sourcePath, \(directRank) AS directRank,
                 lower(n.name) AS symbolName, lower(sourcePath) AS filePath,
                 lower(n.description) AS description, lower(n.content) AS content
            WITH n, sourcePath, directRank, CASE WHEN directRank < 2 THEN 0 ELSE \(scores.joined(separator: " + ")) END AS featureScore
            WHERE directRank < 2 OR featureScore >= \(minimumScore)
            \(projection())
            ORDER BY directRank, featureScore DESC, n.name, sourcePath, symbol.id
            LIMIT \(limit)
            """
    }

    static func callable(_ node: String = "n") -> String {
        #"labels(\#(node)) IN ["Function", "Method", "Constructor"]"#
    }

    static func literal(_ value: String) throws -> String {
        // Cypher accepts JSON-style escapes in a double-quoted string literal.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func decodeRows(_ data: Data) throws -> [IndexedSymbol] {
        struct Table: Decodable {
            let markdown: String
            let row_count: Int
        }
        struct Row: Decodable {
            let id: String
            let name: String
            let path: String
            let kind: String
            let line: Int?
            let content: String?
            let endLine: Int?
        }

        let decoder = JSONDecoder()
        if let rows = try? decoder.decode([Row].self, from: data), rows.isEmpty { return [] }
        guard let table = try? decoder.decode(Table.self, from: data) else {
            throw CodeGraphError.invalidResponse
        }
        // GitNexus serializes a projected Cypher map as JSON in one Markdown cell.
        // Strip the outer delimiters without splitting on pipes inside a name or path.
        let lines = table.markdown.split(separator: "\n").dropFirst(2)
        guard lines.count == table.row_count else { throw CodeGraphError.invalidResponse }
        return try lines.map { line in
            guard line.hasPrefix("| "), line.hasSuffix(" |"),
                  let row = try? decoder.decode(Row.self, from: Data(line.dropFirst(2).dropLast(2).utf8)) else {
                throw CodeGraphError.invalidResponse
            }
            return IndexedSymbol(
                symbol: CodeGraphSymbol(
                    id: row.id, name: row.name, path: row.path, kind: row.kind,
                    line: row.line.flatMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }
                ),
                content: row.content,
                endLine: row.endLine.flatMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }
            )
        }
    }
}
