import Darwin
import Foundation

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
        pattern: #"'(?:[^'\\]|\\.|'')*'|"(?:[^"\\]|\\.|"")*"|\x60(?:[^\x60]|\x60\x60)*\x60|\bCOLLATE(?:[ \t]*=[ \t]*|[ \t]+)(utf8mb4_uca1400_ai_ci)\b"#,
        options: [.caseInsensitive]
    )
    private static let collationStatement = #"^[ \t]*(?:/\*!\d+[ \t]+)?(?:CREATE[ \t]+DATABASE|SET)\b"#

    private let supportsExpressionDefaults: Bool
    private let mysqlCollation: String

    init(mysqlVersion: String) throws {
        let components = mysqlVersion.prefix(while: { $0.isASCII && ($0.isNumber || $0 == ".") })
            .split(separator: ".", omittingEmptySubsequences: false)
            .compactMap { Int($0) }
        guard components.count >= 3 else {
            throw DatabaseClientError.queryFailed("Could not determine the MySQL version for MariaDB dump conversion: \(mysqlVersion)")
        }
        supportsExpressionDefaults = components.prefix(3).lexicographicallyPrecedes([8, 0, 13]) == false
        mysqlCollation = components[0] >= 8 ? "utf8mb4_0900_ai_ci" : "utf8mb4_unicode_520_ci"
    }

    func reconcile(inputPath: String, outputPath: String) throws -> [String] {
        guard let input = fopen(inputPath, "rb") else {
            throw DatabaseClientError.queryFailed("Cannot read the MariaDB dump: \(inputPath)")
        }
        defer { fclose(input) }
        guard FileManager.default.createFile(atPath: outputPath, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw DatabaseClientError.queryFailed("Cannot create the converted SQL file.")
        }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: outputPath))
        defer { try? output.close() }

        var buffer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(buffer) }

        var insideTable = false
        var customDelimiter = false
        var removedDefaults = 0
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
                try output.write(contentsOf: original)
                continue
            }
            guard let line = String(data: original, encoding: .utf8) else {
                if insideTable {
                    throw DatabaseClientError.queryFailed("Could not read the MariaDB table definition as UTF-8.")
                }
                try output.write(contentsOf: original)
                continue
            }

            var converted = line
            if firstLine, line.range(of: Self.sandboxDirective, options: .regularExpression) != nil {
                converted = line.replacingOccurrences(of: Self.sandboxDirective, with: "", options: .regularExpression)
            } else if prefix.hasPrefix("DELIMITER ") {
                customDelimiter = line.split(whereSeparator: \.isWhitespace).dropFirst().first != ";"
            } else if !customDelimiter {
                if insideTable {
                    if prefix.hasPrefix(")") {
                        insideTable = false
                        converted = replaceCollation(in: line)
                    } else if prefix.hasPrefix("\u{60}") {
                        converted = replaceCollation(in: line)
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
                } else if line.range(of: Self.createTable, options: [.regularExpression, .caseInsensitive]) != nil {
                    insideTable = true
                } else if line.range(of: Self.collationStatement, options: [.regularExpression, .caseInsensitive]) != nil {
                    converted = replaceCollation(in: line)
                } else if prefix.hasPrefix("/*!50013") {
                    converted = Self.replace(Self.viewDefiner, in: line, with: "$1")
                }
            }

            try output.write(contentsOf: converted == line ? original : Data(converted.utf8))
        }
        if ferror(input) != 0 {
            throw DatabaseClientError.queryFailed("Could not finish reading the MariaDB dump.")
        }
        try output.close()

        return removedDefaults == 0 ? [] : [
            "Removed \(removedDefaults) literal column defaults because the target MySQL version does not support expression defaults for these types."
        ]
    }

    private func replaceCollation(in line: String) -> String {
        var result = line
        let matches = Self.collation.matches(in: line, range: NSRange(line.startIndex..., in: line))
        for match in matches.reversed() where match.range(at: 1).location != NSNotFound {
            if let range = Range(match.range(at: 1), in: result) {
                result.replaceSubrange(range, with: mysqlCollation)
            }
        }
        return result
    }

    private static func replace(_ pattern: String, in line: String, with template: String) -> String {
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        return regex.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: template)
    }
}
