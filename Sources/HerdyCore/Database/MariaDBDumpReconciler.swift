import Darwin
import Foundation

public struct UnsupportedImportCollation: LocalizedError, Sendable {
    public var errorDescription: String? {
        "This server does not support utf8mb4_0900_ai_ci."
    }
}

struct MariaDBDumpReconciler: Sendable {
    private static let sandboxDirective = #"^(?:\uFEFF)?/\*(?:M!|!)999999[ \t]*\\-[ \t]+enable the sandbox mode[ \t]*\*/"#
    private static let createTable = #"^CREATE[ \t]+(?:TEMPORARY[ \t]+)?TABLE\b.*\([ \t]*\r?\n?$"#
    private static let column = #"[ \t]*\x60(?:[^\x60]|\x60\x60)+\x60[ \t]+"#
    private static let uuidType = "^(" + column + #")uuid\b"#
    private static let literalType = column
        + #"(?:(?:tiny|medium|long)?(?:text|blob)|json|geometry)\b"#
        + #"(?:[ \t]+CHARACTER[ \t]+SET[ \t]+\w+)?(?:[ \t]+COLLATE[ \t]+\w+)?"#
        + #"(?:[ \t]+(?:NOT[ \t]+)?NULL)?"#
    private static let nullDefault = "^(" + literalType + #")[ \t]+DEFAULT[ \t]+NULL\b"#
    private static let literalDefault = "^(" + literalType + #")[ \t]+DEFAULT[ \t]+('(?:[^'\\]|\\.|'')*')"#
    private static let viewDefiner = #"^([ \t]*/\*!50013[ \t]+)DEFINER[ \t]*=[ \t]*\x60(?:[^\x60]|\x60\x60)*\x60[ \t]*@[ \t]*\x60(?:[^\x60]|\x60\x60)*\x60[ \t]+"#
    private static let collation = try! NSRegularExpression(
        pattern: #"'(?:[^'\\]|\\.|'')*'|"(?:[^"\\]|\\.|"")*"|\x60(?:[^\x60]|\x60\x60)*\x60|\bCOLLATE(?:[ \t]*=[ \t]*|[ \t]+)(utf8mb4_uca1400_ai_ci|utf8mb4_0900_ai_ci)\b"#,
        options: [.caseInsensitive]
    )
    private static let collationStatement = #"^[ \t]*(?:/\*!\d+[ \t]+)?(?:CREATE[ \t]+DATABASE|SET)\b"#

    private let supportsExpressionDefaults: Bool
    private let mysqlCollation: String?
    private let fix0900: Bool

    init(fix0900: Bool) {
        self.fix0900 = fix0900
        mysqlCollation = nil
        supportsExpressionDefaults = false
    }

    init(mysqlVersion: String, fix0900: Bool = false) throws {
        self.fix0900 = fix0900
        let components = mysqlVersion.prefix(while: { $0.isASCII && ($0.isNumber || $0 == ".") })
            .split(separator: ".", omittingEmptySubsequences: false)
            .compactMap { Int($0) }
        guard components.count >= 3 else {
            throw DatabaseClientError.queryFailed("Could not determine the MySQL version for MariaDB dump conversion: \(mysqlVersion)")
        }
        supportsExpressionDefaults = components.prefix(3).lexicographicallyPrecedes([8, 0, 13]) == false
        mysqlCollation = components[0] >= 8 ? "utf8mb4_0900_ai_ci" : "utf8mb4_unicode_520_ci"
    }

    func reconcile(inputPath: String, outputPath: String?, requireConfirmation: Bool = false) throws -> [String] {
        guard let input = fopen(inputPath, "rb") else {
            throw DatabaseClientError.queryFailed("Cannot read the SQL dump: \(inputPath)")
        }
        defer { fclose(input) }
        let output = try outputPath.map { path -> FileHandle in
            guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw DatabaseClientError.queryFailed("Cannot create the converted SQL file.")
            }
            return try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        }
        defer { try? output?.close() }

        var buffer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(buffer) }

        var insideTable = false
        var customDelimiter = false
        var removedDefaults = 0
        var replacements = 0
        var firstLine = true

        while true {
            let count = getline(&buffer, &capacity, input)
            guard count >= 0, let buffer else { break }
            let original = Data(bytesNoCopy: buffer, count: count, deallocator: .none)
            defer { firstLine = false }

            // Dump data rows can be very large. Copy them directly without decoding them as UTF-8.
            let prefix = String(decoding: original.prefix(40), as: UTF8.self)
                .trimmingCharacters(in: .whitespaces).uppercased()
            if !firstLine, !insideTable,
               !prefix.hasPrefix("CREATE "), !prefix.hasPrefix("SET "),
               !prefix.hasPrefix("DELIMITER "), !prefix.hasPrefix("/*!") {
                try output?.write(contentsOf: original)
                continue
            }
            guard let line = String(data: original, encoding: .utf8) else {
                if insideTable && (mysqlCollation != nil || output != nil) {
                    throw DatabaseClientError.queryFailed("Could not read the SQL table definition as UTF-8.")
                }
                try output?.write(contentsOf: original)
                continue
            }

            var converted = line
            if mysqlCollation != nil, firstLine, line.range(of: Self.sandboxDirective, options: .regularExpression) != nil {
                converted = line.replacingOccurrences(of: Self.sandboxDirective, with: "", options: .regularExpression)
            } else if prefix.hasPrefix("DELIMITER ") {
                customDelimiter = line.split(whereSeparator: \.isWhitespace).dropFirst().first != ";"
            } else if !customDelimiter {
                if insideTable {
                    if prefix.hasPrefix(")") {
                        insideTable = false
                        converted = replaceCollation(in: line, replacements: &replacements)
                    } else if prefix.hasPrefix("\u{60}") {
                        converted = replaceCollation(in: line, replacements: &replacements)
                        if mysqlCollation != nil {
                            converted = Self.replace(Self.uuidType, in: converted, with: "$1char(36)")
                            converted = Self.replace(Self.nullDefault, in: converted, with: "$1")
                            let updated = Self.replace(
                                Self.literalDefault, in: converted,
                                with: supportsExpressionDefaults ? "$1 DEFAULT ($2)" : "$1"
                            )
                            if !supportsExpressionDefaults, updated != converted {
                                removedDefaults += 1
                            }
                            converted = updated
                        }
                    }
                } else if line.range(of: Self.createTable, options: [.regularExpression, .caseInsensitive]) != nil {
                    insideTable = true
                } else if fix0900, prefix.hasPrefix("CREATE TABLE ") {
                    converted = replaceCollation(in: line, replacements: &replacements)
                } else if line.range(of: Self.collationStatement, options: [.regularExpression, .caseInsensitive]) != nil {
                    converted = replaceCollation(in: line, replacements: &replacements)
                } else if mysqlCollation != nil, prefix.hasPrefix("/*!50013") {
                    converted = Self.replace(Self.viewDefiner, in: line, with: "$1")
                }
            }

            if replacements > 0 && (requireConfirmation || output == nil) {
                throw UnsupportedImportCollation()
            }
            try output?.write(contentsOf: converted == line ? original : Data(converted.utf8))
        }
        if ferror(input) != 0 {
            throw DatabaseClientError.queryFailed("Could not finish reading the SQL dump.")
        }
        try output?.close()

        var warnings = removedDefaults == 0 ? [String]() : [
            "Removed \(removedDefaults) literal column defaults because the target MySQL version does not support expression defaults for these types."
        ]
        if replacements > 0 {
            warnings.append("Replaced utf8mb4_0900_ai_ci with utf8mb4_unicode_ci in \(replacements) SQL clauses.")
        }
        return warnings
    }

    private func replaceCollation(in line: String, replacements: inout Int) -> String {
        var result = line
        let matches = Self.collation.matches(in: line, range: NSRange(line.startIndex..., in: line))
        for match in matches.reversed() where match.range(at: 1).location != NSNotFound {
            if let range = Range(match.range(at: 1), in: result) {
                if result[range].lowercased() == "utf8mb4_0900_ai_ci" {
                    if fix0900 {
                        result.replaceSubrange(range, with: "utf8mb4_unicode_ci")
                        replacements += 1
                    }
                } else if let mysqlCollation {
                    result.replaceSubrange(range, with: mysqlCollation)
                }
            }
        }
        return result
    }

    private static func replace(_ pattern: String, in line: String, with template: String) -> String {
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        return regex.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: template)
    }
}
