import Foundation

public struct CodeGraphTable: Equatable, Hashable, Identifiable, Sendable {
    public let name: String
    public let connection: String?
    public var id: Self { self }
}

public struct CodeGraphTableReference: Equatable, Sendable {
    public let symbolID: String
    public let table: CodeGraphTable
}

enum CodeGraphDatabase {
    private static let identifier = #"[a-zA-Z_][a-zA-Z_0-9$]*"#
    static let literal = #"(?:"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*')"#
    private static let sourceComments = #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
    static let phpTrivia = sourceComments + #"|#(?!\[)[^\r\n]*|"# + literal + #"|\x60(?:\\[\s\S]|[^\x60\\])*\x60"#
    private static let methods = "table|select|selectOne|selectFromWriteConnection|selectResultSets|scalar|cursor|insert|update|delete|statement|affectingStatement|unprepared"

    private static let phpCalls = try! NSRegularExpression(pattern:
        #"\bDB\s*::\s*(?:connection\s*\(\s*("# + literal + #")?\s*\)\s*->\s*)?"#
        + "(" + methods + #")\s*\(\s*("# + literal + #")\s*(?=[,)])"#
        + #"|->\s*(query|exec|prepare|execute)\s*\(\s*("# + literal + #")\s*(?=[,)])"#
        + "|" + phpTrivia,
        options: .caseInsensitive
    )

    private static let scriptLiteral = literal + #"|\x60(?:\\[\s\S]|[^\x60\\])*\x60"#
    private static let scriptCalls = try! NSRegularExpression(pattern:
        #"\bsupabase\s*\.\s*(from)\s*\(\s*("# + scriptLiteral + #")\s*\)\s*\.\s*(?:select|insert|update|delete|upsert)\s*\("#
        + #"|\.\s*(query|exec|prepare|execute)\s*\(\s*("# + scriptLiteral + #")\s*(?=[,)])"#
        + "|" + sourceComments + "|" + scriptLiteral
    )

    private static let tableName = try! NSRegularExpression(
        pattern: #"^\s*("# + identifier + "(?:\\." + identifier + #")*)(?:\s+(?:as\s+)?"# + identifier + #")?\s*$"#,
        options: .caseInsensitive
    )

    private static let sqlTokens = try! NSRegularExpression(pattern:
        #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)|'(?:''|\\[\s\S]|[^'\\])*'|"#
        + "\"(?:\"\"|[^\"])+\"|\\x60(?:\\x60\\x60|[^\\x60])+\\x60|" + identifier + #"|[^\s]"#
    )

    static func references(in rows: [CodeGraphQuery.IndexedSymbol], root: URL) -> [CodeGraphTableReference] {
        var files: [String: [String]] = [:]
        var eloquent = CodeGraphEloquent(root: root)
        return rows.flatMap { row -> [CodeGraphTableReference] in
            let symbol = row.symbol
            guard let start = symbol.line, let end = row.endLine, start <= end,
                  let content = row.content, !content.isEmpty else { return [] }
            if files[symbol.path] == nil {
                files[symbol.path] = sourceText(for: symbol.path, root: root)?.components(separatedBy: "\n") ?? []
            }
            guard let lines = files[symbol.path], end <= lines.count else { return [] }
            let source = lines[(start - 1)..<end].joined(separator: "\n")

            // GitNexus flattens snippets for search. Use the original newlines
            // to parse comments and verify the span still matches the index.
            let normalized = source.replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            let truncated = " ... [truncated]"
            let matchesIndex = content.hasSuffix(truncated)
                ? normalized.hasPrefix(content.dropLast(truncated.count))
                : normalized == content
            guard matchesIndex else { return [] }
            var tables = tables(in: source, path: symbol.path)
            if symbol.path.lowercased().hasSuffix(".php") {
                tables += eloquent.tables(in: source, path: symbol.path, lines: lines)
            }
            var seen: Set<CodeGraphTable> = []
            return tables.filter { seen.insert($0).inserted }.map {
                CodeGraphTableReference(symbolID: symbol.id, table: $0)
            }
        }
    }

    static func sourceText(for path: String, root: URL) -> String? {
        let limit = 4 * 1024 * 1024
        guard let url = CodeGraphIndex.sourceURL(for: path, in: root),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func tables(in source: String, path: String) -> [CodeGraphTable] {
        let regex: NSRegularExpression
        let isPHP: Bool
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "php":
            regex = phpCalls
            isPHP = true
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts":
            regex = scriptCalls
            isPHP = false
        default:
            return []
        }

        var seen: Set<CodeGraphTable> = []
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).flatMap { match -> [CodeGraphTable] in
            let method = capture(isPHP ? 2 : 1, in: match, source: source)
            let argument = capture(isPHP ? 3 : 2, in: match, source: source) ?? capture(isPHP ? 5 : 4, in: match, source: source)
            guard let argument, let value = literalValue(argument, isPHP: isPHP) else { return [] }
            let connection = isPHP ? capture(1, in: match, source: source) : nil
            let connectionName = connection.flatMap { literalValue($0, isPHP: true) }
            guard connection == nil || connectionName != nil else { return [] }
            let names: [String]
            if method?.lowercased() == "table" || method == "from" {
                guard let match = tableName.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                      let name = capture(1, in: match, source: value) else { return [] }
                names = [name]
            } else {
                names = sqlTables(in: value)
            }
            return names.map { CodeGraphTable(name: $0, connection: connectionName) }.filter { seen.insert($0).inserted }
        }
    }

    static func literalValue(_ literal: String, isPHP: Bool) -> String? {
        let value = String(literal.dropFirst().dropLast())
        // Require a literal value. SQL bindings such as ? and $1 are allowed.
        let quote = literal.first
        if isPHP && quote == "\"" && value.range(of: #"\$(?:[a-zA-Z_]|\{)"#, options: .regularExpression) != nil {
            return nil
        }
        if !isPHP && quote == "\u{60}" && value.contains("${") { return nil }
        guard let quote else { return nil }
        return value.replacingOccurrences(of: "\\\(quote)", with: String(quote))
    }

    private static func sqlTables(in sql: String) -> [String] {
        let tokens = sqlTokens.matches(in: sql, range: NSRange(sql.startIndex..., in: sql))
            .compactMap { capture(0, in: $0, source: sql) }
            .filter { !$0.hasPrefix("--") && !$0.hasPrefix("/*") }
        let operations: Set<String> = ["SELECT", "INSERT", "UPDATE", "DELETE", "REPLACE"]
        guard let first = tokens.first?.uppercased(), operations.contains(first) else { return [] }
        var operationAtDepth: [String] = [first]
        var names: [String] = []

        for index in tokens.indices {
            let token = tokens[index].uppercased()
            if token == ";" { break }
            if token == "(" {
                operationAtDepth.append("")
                continue
            }
            if token == ")" {
                if operationAtDepth.count > 1 { operationAtDepth.removeLast() }
                continue
            }
            if token == "SELECT" { operationAtDepth[operationAtDepth.count - 1] = token }
            guard let operation = operationAtDepth.last, !operation.isEmpty else { continue }
            let reads = token == "FROM" && ["SELECT", "DELETE"].contains(operation)
            let joins = token == "JOIN"
            let writes = token == "INTO" && ["INSERT", "REPLACE"].contains(operation)
            let updates = index == 0 && token == "UPDATE"
            guard reads || joins || writes || updates else { continue }

            var next = index + 1
            guard next < tokens.count, let firstPart = sqlIdentifier(tokens[next]) else { continue }
            var parts = [firstPart]
            next += 1
            while next + 1 < tokens.count, tokens[next] == ".", let part = sqlIdentifier(tokens[next + 1]) {
                parts.append(part)
                next += 2
            }
            if (reads || joins) && next < tokens.count && tokens[next] == "(" { continue }
            names.append(parts.joined(separator: "."))
        }
        return names
    }

    private static func sqlIdentifier(_ token: String) -> String? {
        guard !["SELECT", "LATERAL", "ONLY", "IGNORE", "LOW_PRIORITY", "HIGH_PRIORITY"].contains(token.uppercased()) else { return nil }
        if let quote = token.first, quote == "\"" || quote == "\u{60}" {
            return String(token.dropFirst().dropLast())
                .replacingOccurrences(of: String(repeating: quote, count: 2), with: String(quote))
        }
        return token.range(of: "^" + identifier + "$", options: .regularExpression) != nil ? token : nil
    }

    static func capture(_ group: Int, in match: NSTextCheckingResult, source: String) -> String? {
        Range(match.range(at: group), in: source).map { String(source[$0]) }
    }
}
