import Foundation

public enum SQLDialectHelper {
    public static func quoteIdentifier(_ identifier: String, engine: DatabaseEngine) -> String {
        switch engine {
        case .mysql:
            let escaped = identifier.replacingOccurrences(of: "`", with: "``")
            return "`\(escaped)`"
        case .postgresql, .redis:
            let escaped = identifier.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
    }

    public static func qualifiedTableName(
        table: String,
        schema: String?,
        engine: DatabaseEngine
    ) -> String {
        if engine == .postgresql, let schema, !schema.isEmpty {
            return "\(quoteIdentifier(schema, engine: engine)).\(quoteIdentifier(table, engine: engine))"
        }
        return quoteIdentifier(table, engine: engine)
    }

    public static func sqlLiteral(_ value: SQLCellValue) -> String {
        switch value {
        case .null:
            return "NULL"
        case .text(let raw):
            let escaped = raw.replacingOccurrences(of: "'", with: "''")
            return "'\(escaped)'"
        }
    }

    public static func buildWhereClause(
        filters: [QueryFilterRule],
        engine: DatabaseEngine
    ) -> String {
        let active = filters.filter { $0.enabled && !$0.column.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !active.isEmpty else { return "" }

        let parts: [String] = active.compactMap { rule in
            let col = quoteIdentifier(rule.column, engine: engine)
            switch rule.op {
            case .isNull:
                return "\(col) IS NULL"
            case .isNotNull:
                return "\(col) IS NOT NULL"
            case .in:
                let items = rule.value
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !items.isEmpty else { return nil }
                let literals = items.map { sqlLiteral(.text($0)) }.joined(separator: ", ")
                return "\(col) IN (\(literals))"
            case .ilike:
                let val = sqlLiteral(.text(rule.value))
                if engine == .postgresql {
                    return "CAST(\(col) AS TEXT) ILIKE \(val)"
                }
                return "LOWER(CAST(\(col) AS CHAR)) LIKE LOWER(\(val))"
            case .like:
                let val = sqlLiteral(.text(rule.value))
                if engine == .postgresql {
                    return "CAST(\(col) AS TEXT) LIKE \(val)"
                }
                return "\(col) LIKE \(val)"
            case .equals, .notEquals, .greaterThan, .greaterOrEqual, .lessThan, .lessOrEqual:
                return "\(col) \(rule.op.rawValue) \(sqlLiteral(.text(rule.value)))"
            }
        }

        guard !parts.isEmpty else { return "" }
        return "WHERE " + parts.joined(separator: " AND ")
    }

    public static func buildSelectQuery(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        filters: [QueryFilterRule] = [],
        sorts: [QuerySortRule] = [],
        limit: Int = 100,
        offset: Int = 0
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        var clauses = ["SELECT * FROM \(target)"]

        let whereClause = buildWhereClause(filters: filters, engine: engine)
        if !whereClause.isEmpty {
            clauses.append(whereClause)
        }

        let orderParts = sorts.compactMap { sort -> String? in
            let trimmed = sort.column.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let dir = sort.ascending ? "ASC" : "DESC"
            return "\(quoteIdentifier(trimmed, engine: engine)) \(dir)"
        }
        if !orderParts.isEmpty {
            clauses.append("ORDER BY " + orderParts.joined(separator: ", "))
        }

        let safeLimit = max(1, limit)
        let safeOffset = max(0, offset)
        clauses.append("LIMIT \(safeLimit) OFFSET \(safeOffset)")
        return clauses.joined(separator: " ") + ";"
    }

    public static func buildCountQuery(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        filters: [QueryFilterRule] = []
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        let whereClause = buildWhereClause(filters: filters, engine: engine)
        if whereClause.isEmpty {
            return "SELECT COUNT(*) AS total_count FROM \(target);"
        }
        return "SELECT COUNT(*) AS total_count FROM \(target) \(whereClause);"
    }

    public static func buildInsertStatement(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        values: [String: SQLCellValue]
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        let orderedKeys = values.keys.sorted()
        let colsSQL = orderedKeys.map { quoteIdentifier($0, engine: engine) }.joined(separator: ", ")
        let valsSQL = orderedKeys.map { sqlLiteral(values[$0] ?? .null) }.joined(separator: ", ")
        return "INSERT INTO \(target) (\(colsSQL)) VALUES (\(valsSQL));"
    }

    public static func buildUpdateStatement(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        whereColumns: [String: SQLCellValue],
        setValues: [String: SQLCellValue]
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        let setSQL = setValues.keys.sorted().map { col in
            "\(quoteIdentifier(col, engine: engine)) = \(sqlLiteral(setValues[col] ?? .null))"
        }.joined(separator: ", ")
        let whereSQL = buildEqualityWhere(whereColumns: whereColumns, engine: engine)
        let limitSuffix = engine == .mysql ? " LIMIT 1" : ""
        return "UPDATE \(target) SET \(setSQL) WHERE \(whereSQL)\(limitSuffix);"
    }

    public static func buildDeleteStatement(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        whereColumns: [String: SQLCellValue]
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        let whereSQL = buildEqualityWhere(whereColumns: whereColumns, engine: engine)
        let limitSuffix = engine == .mysql ? " LIMIT 1" : ""
        return "DELETE FROM \(target) WHERE \(whereSQL)\(limitSuffix);"
    }

    private static func buildEqualityWhere(
        whereColumns: [String: SQLCellValue],
        engine: DatabaseEngine
    ) -> String {
        let keys = whereColumns.keys.sorted()
        guard !keys.isEmpty else { return "1 = 0" }
        return keys.map { col in
            let q = quoteIdentifier(col, engine: engine)
            let val = whereColumns[col] ?? .null
            if val.isNull {
                return "\(q) IS NULL"
            }
            return "\(q) = \(sqlLiteral(val))"
        }.joined(separator: " AND ")
    }

    public static func buildCreateTableDDL(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        columns: [TableColumnDraft]
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        let validColumns = columns.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !validColumns.isEmpty else {
            return "-- Add at least one column"
        }

        var defs: [String] = []
        var pkCols: [String] = []

        for col in validColumns {
            let qName = quoteIdentifier(col.name.trimmingCharacters(in: .whitespacesAndNewlines), engine: engine)
            if col.isPrimaryKey {
                pkCols.append(qName)
            }

            let trimmedType = col.dataType.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedLen = col.length.trimmingCharacters(in: .whitespacesAndNewlines)

            var typeClause: String
            if engine == .postgresql && col.isAutoIncrement {
                let upper = trimmedType.uppercased()
                typeClause = upper.contains("BIG") ? "BIGSERIAL" : "SERIAL"
            } else if !trimmedLen.isEmpty && !trimmedType.contains("(") {
                typeClause = "\(trimmedType)(\(trimmedLen))"
            } else {
                typeClause = trimmedType
            }

            var parts = ["  \(qName) \(typeClause)"]
            if !col.nullable || col.isPrimaryKey {
                parts.append("NOT NULL")
            }
            if engine == .mysql && col.isAutoIncrement {
                parts.append("AUTO_INCREMENT")
            }
            let defVal = col.defaultValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !defVal.isEmpty {
                parts.append("DEFAULT \(defVal)")
            }
            if engine == .mysql && !col.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let escapedComment = col.comment.replacingOccurrences(of: "'", with: "''")
                parts.append("COMMENT '\(escapedComment)'")
            }
            defs.append(parts.joined(separator: " "))
        }

        if !pkCols.isEmpty {
            defs.append("  PRIMARY KEY (\(pkCols.joined(separator: ", ")))")
        }

        return "CREATE TABLE \(target) (\n\(defs.joined(separator: ",\n"))\n);"
    }

    // MARK: - Exporters

    public static func buildExportCSV(columns: [String], rows: [[SQLCellValue]]) -> String {
        func escapeCSV(_ field: String) -> String {
            if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
                return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return field
        }

        var lines: [String] = []
        lines.append(columns.map(escapeCSV).joined(separator: ","))
        for row in rows {
            let fields = (0..<columns.count).map { idx -> String in
                guard idx < row.count else { return "" }
                switch row[idx] {
                case .null: return ""
                case .text(let s): return escapeCSV(s)
                }
            }
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    public static func buildExportJSON(columns: [String], rows: [[SQLCellValue]]) -> String {
        let objects: [[String: Any]] = rows.map { row in
            var dict: [String: Any] = [:]
            for (idx, col) in columns.enumerated() {
                if idx < row.count {
                    switch row[idx] {
                    case .null:
                        dict[col] = NSNull()
                    case .text(let val):
                        dict[col] = val
                    }
                } else {
                    dict[col] = NSNull()
                }
            }
            return dict
        }
        guard let data = try? JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    public static func buildExportSQLInserts(
        table: String,
        schema: String? = nil,
        engine: DatabaseEngine,
        columns: [String],
        rows: [[SQLCellValue]]
    ) -> String {
        let target = qualifiedTableName(table: table, schema: schema, engine: engine)
        let colsSQL = columns.map { quoteIdentifier($0, engine: engine) }.joined(separator: ", ")
        return rows.map { row in
            let vals = (0..<columns.count).map { idx -> String in
                let cell = idx < row.count ? row[idx] : .null
                return sqlLiteral(cell)
            }.joined(separator: ", ")
            return "INSERT INTO \(target) (\(colsSQL)) VALUES (\(vals));"
        }.joined(separator: "\n")
    }

    // MARK: - MySQL XML Parser (`mysql --xml`)

    public static func parseMySQLXML(_ data: Data) throws -> [(columns: [String], rows: [[SQLCellValue]])] {
        guard !data.isEmpty else {
            return []
        }

        // Lossy UTF-8 decode prevents BLOB/BINARY bytes from dropping the entire output.
        let raw = String(decoding: data, as: UTF8.self)

        // `mysql --xml` emits `<?xml version="1.0"?>` before EVERY <resultset> in multi-statement batches.
        // Strip all XML declarations (safe because mysql escapes `<` and `>` inside attributes and field text)
        // and replace disallowed XML 1.0 control characters so XMLParser handles 1..N resultsets uniformly.
        let withoutXMLDecls = raw.replacingOccurrences(
            of: #"<\?xml[^>]*\?>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        var sanitizedScalars = String.UnicodeScalarView()
        sanitizedScalars.reserveCapacity(withoutXMLDecls.unicodeScalars.count)
        let replacementScalar = UnicodeScalar(0xFFFD)!
        for scalar in withoutXMLDecls.unicodeScalars {
            let v = scalar.value
            let isValidXML10 =
                v == 0x09 || v == 0x0A || v == 0x0D ||
                (v >= 0x20 && v <= 0xD7FF) ||
                (v >= 0xE000 && v <= 0xFFFD) ||
                (v >= 0x10000 && v <= 0x10FFFF)
            sanitizedScalars.append(isValidXML10 ? scalar : replacementScalar)
        }

        let sanitizedBody = String(sanitizedScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitizedBody.isEmpty {
            return []
        }

        let wrapped = "<herdy_results>\(sanitizedBody)</herdy_results>"
        guard let wrappedData = wrapped.data(using: .utf8) else {
            throw DatabaseClientError.protocolError("Invalid UTF-8 XML payload from mysql.")
        }

        let delegate = MySQLXMLParserDelegate()
        let parser = XMLParser(data: wrappedData)
        parser.delegate = delegate
        guard parser.parse() else {
            let msg = parser.parserError?.localizedDescription ?? "Unknown XML error"
            let location = parser.lineNumber > 0 ? " (line \(parser.lineNumber), col \(parser.columnNumber))" : ""
            throw DatabaseClientError.protocolError("Failed to parse mysql XML output\(location): \(msg)")
        }
        return delegate.resultSets
    }

    // MARK: - PostgreSQL CSV Parser (`psql --csv -P null='...'`)

    public static func parsePostgreSQLCSV(
        _ text: String,
        nullSentinel: String = "__HERDY_SQL_NULL__"
    ) -> (columns: [String], rows: [[SQLCellValue]]) {
        guard !text.isEmpty else { return ([], []) }

        var records: [[(value: String, wasQuoted: Bool)]] = []
        var currentRecord: [(value: String, wasQuoted: Bool)] = []
        var currentField = ""
        var inQuotes = false
        var fieldWasQuoted = false
        var startedField = false

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]

            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                        i += 1
                        continue
                    }
                } else {
                    currentField.append(ch)
                    i += 1
                    continue
                }
            } else {
                if !startedField && ch == "\"" {
                    inQuotes = true
                    fieldWasQuoted = true
                    startedField = true
                    i += 1
                    continue
                }
                if ch == "," {
                    currentRecord.append((currentField, fieldWasQuoted))
                    currentField = ""
                    fieldWasQuoted = false
                    startedField = false
                    i += 1
                    continue
                }
                if ch == "\r" {
                    if i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRecord.append((currentField, fieldWasQuoted))
                    records.append(currentRecord)
                    currentRecord = []
                    currentField = ""
                    fieldWasQuoted = false
                    startedField = false
                    i += 1
                    continue
                }
                if ch == "\n" {
                    currentRecord.append((currentField, fieldWasQuoted))
                    records.append(currentRecord)
                    currentRecord = []
                    currentField = ""
                    fieldWasQuoted = false
                    startedField = false
                    i += 1
                    continue
                }
                startedField = true
                currentField.append(ch)
                i += 1
            }
        }

        if startedField || !currentRecord.isEmpty {
            currentRecord.append((currentField, fieldWasQuoted))
            records.append(currentRecord)
        }

        // Remove trailing empty record caused by final newline
        while let last = records.last, last.count == 1 && last[0].value.isEmpty && !last[0].wasQuoted {
            records.removeLast()
        }

        guard let headerRecord = records.first else {
            return ([], [])
        }
        let columns = headerRecord.map(\.value)
        let dataRows: [[SQLCellValue]] = records.dropFirst().map { rec in
            (0..<columns.count).map { idx in
                guard idx < rec.count else { return .null }
                let item = rec[idx]
                if !item.wasQuoted && item.value == nullSentinel {
                    return .null
                }
                return .text(item.value)
            }
        }
        return (columns, dataRows)
    }

    // MARK: - SQL Statement Splitting & Formatting

    public static func splitSQLStatements(_ sql: String) -> [String] {
        var statements: [String] = []
        var current = ""
        let chars = Array(sql)
        var i = 0
        var inSingleQuote = false
        var inDoubleQuote = false
        var inBacktick = false
        var inLineComment = false
        var inBlockComment = false

        while i < chars.count {
            let ch = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if inLineComment {
                current.append(ch)
                if ch == "\n" {
                    inLineComment = false
                }
                i += 1
                continue
            }

            if inBlockComment {
                current.append(ch)
                if ch == "*" && next == "/" {
                    current.append("/")
                    inBlockComment = false
                    i += 2
                    continue
                }
                i += 1
                continue
            }

            if inSingleQuote {
                current.append(ch)
                if ch == "\\" && next != nil {
                    current.append(next!)
                    i += 2
                    continue
                }
                if ch == "'" {
                    if next == "'" {
                        current.append("'")
                        i += 2
                        continue
                    }
                    inSingleQuote = false
                }
                i += 1
                continue
            }

            if inDoubleQuote {
                current.append(ch)
                if ch == "\"" {
                    if next == "\"" {
                        current.append("\"")
                        i += 2
                        continue
                    }
                    inDoubleQuote = false
                }
                i += 1
                continue
            }

            if inBacktick {
                current.append(ch)
                if ch == "`" {
                    inBacktick = false
                }
                i += 1
                continue
            }

            if ch == "-" && next == "-" {
                inLineComment = true
                current.append(ch)
                current.append("-")
                i += 2
                continue
            }
            if ch == "/" && next == "*" {
                inBlockComment = true
                current.append(ch)
                current.append("*")
                i += 2
                continue
            }
            if ch == "'" {
                inSingleQuote = true
                current.append(ch)
                i += 1
                continue
            }
            if ch == "\"" {
                inDoubleQuote = true
                current.append(ch)
                i += 1
                continue
            }
            if ch == "`" {
                inBacktick = true
                current.append(ch)
                i += 1
                continue
            }

            if ch == ";" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    statements.append(trimmed)
                }
                current = ""
                i += 1
                continue
            }

            current.append(ch)
            i += 1
        }

        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            statements.append(tail)
        }
        return statements
    }

    public static func formatSQL(_ sql: String) -> String {
        let keywords: Set<String> = [
            "SELECT", "FROM", "WHERE", "AND", "OR", "NOT", "IN", "IS", "NULL",
            "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL", "CROSS", "ON",
            "GROUP", "BY", "HAVING", "ORDER", "ASC", "DESC", "LIMIT", "OFFSET",
            "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
            "CREATE", "TABLE", "ALTER", "DROP", "TRUNCATE", "INDEX", "PRIMARY",
            "KEY", "FOREIGN", "REFERENCES", "UNIQUE", "DEFAULT", "AS", "DISTINCT",
            "UNION", "ALL", "CASE", "WHEN", "THEN", "ELSE", "END", "EXPLAIN"
        ]
        let newlinePhrases = [
            "LEFT JOIN", "RIGHT JOIN", "INNER JOIN", "OUTER JOIN", "CROSS JOIN",
            "GROUP BY", "ORDER BY", "SELECT", "FROM", "WHERE", "HAVING", "LIMIT",
            "OFFSET", "VALUES", "SET", "UNION ALL", "UNION"
        ]

        // Tokenize preserving quoted literals & identifiers
        var tokens: [(text: String, isLiteralOrIdent: Bool)] = []
        let chars = Array(sql)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace {
                i += 1
                continue
            }
            if ch == "'" || ch == "\"" || ch == "`" {
                let quote = ch
                var buf = String(ch)
                i += 1
                while i < chars.count {
                    let c = chars[i]
                    buf.append(c)
                    if c == quote {
                        if i + 1 < chars.count && chars[i + 1] == quote {
                            buf.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                tokens.append((buf, true))
                continue
            }
            if ch.isLetter || ch == "_" {
                var buf = String(ch)
                i += 1
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    buf.append(chars[i])
                    i += 1
                }
                let upper = buf.uppercased()
                tokens.append((keywords.contains(upper) ? upper : buf, false))
                continue
            }
            if ch.isNumber {
                var buf = String(ch)
                i += 1
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") {
                    buf.append(chars[i])
                    i += 1
                }
                tokens.append((buf, false))
                continue
            }
            if i + 1 < chars.count {
                let two = "\(ch)\(chars[i + 1])"
                if ["!=", "<>", "<=", ">="].contains(two) {
                    tokens.append((two, false))
                    i += 2
                    continue
                }
            }
            tokens.append((String(ch), false))
            i += 1
        }

        var output = ""
        var idx = 0
        while idx < tokens.count {
            let tok = tokens[idx]
            var matchedPhrase: String?
            if !tok.isLiteralOrIdent && idx + 1 < tokens.count && !tokens[idx + 1].isLiteralOrIdent {
                let pair = "\(tok.text) \(tokens[idx + 1].text)"
                if newlinePhrases.contains(pair) {
                    matchedPhrase = pair
                }
            }
            if let phrase = matchedPhrase {
                if !output.isEmpty && !output.hasSuffix("\n") {
                    output += "\n"
                }
                output += phrase
                idx += 2
                continue
            }

            if !tok.isLiteralOrIdent && newlinePhrases.contains(tok.text) {
                if !output.isEmpty && !output.hasSuffix("\n") {
                    output += "\n"
                }
                output += tok.text
                idx += 1
                continue
            }

            if tok.text == "," || tok.text == ";" || tok.text == ")" {
                output += tok.text
                if tok.text == ";" && idx + 1 < tokens.count {
                    output += "\n\n"
                }
            } else if output.isEmpty || output.hasSuffix("\n") || output.hasSuffix("(") {
                output += tok.text
            } else if tok.text == "(" {
                output += " ("
            } else {
                output += " " + tok.text
            }
            idx += 1
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class MySQLXMLParserDelegate: NSObject, XMLParserDelegate {
    var resultSets: [(columns: [String], rows: [[SQLCellValue]])] = []

    private var currentColumns: [String] = []
    private var currentRows: [[SQLCellValue]] = []
    private var currentRowFields: [(name: String, value: SQLCellValue)] = []
    private var currentFieldName: String?
    private var currentFieldIsNil = false
    private var currentFieldText = ""
    private var inRow = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "resultset":
            currentColumns = []
            currentRows = []
        case "row":
            inRow = true
            currentRowFields = []
        case "field" where inRow:
            currentFieldName = attributeDict["name"] ?? ""
            currentFieldIsNil = (attributeDict["xsi:nil"] == "true")
            currentFieldText = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentFieldName != nil {
            currentFieldText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "field" where inRow:
            if let name = currentFieldName {
                let value: SQLCellValue = currentFieldIsNil ? .null : .text(currentFieldText)
                currentRowFields.append((name: name, value: value))
            }
            currentFieldName = nil
            currentFieldIsNil = false
            currentFieldText = ""
        case "row":
            if currentColumns.isEmpty {
                currentColumns = currentRowFields.map(\.name)
            }
            currentRows.append(currentRowFields.map(\.value))
            inRow = false
        case "resultset":
            resultSets.append((currentColumns, currentRows))
        default:
            break
        }
    }
}
