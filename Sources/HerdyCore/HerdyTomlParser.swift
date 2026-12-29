import Foundation

public enum HerdyTomlParser {
    enum Key: String, CaseIterable {
        case profile = "profile"
        case clientDir = "client_dir"
        case serverDir = "server_dir"
        case webMode = "web_mode"
        case apiPrefix = "api_prefix"
        case database = "database"
        case domain, https, command, port
        case healthRoute = "health_route"
        case packageManager = "package_manager"
        case phpVersion = "php_version"
        case documentRoot = "document_root"
        case autoStart = "auto_start"
        case logFiles = "log_files"

        init?(_ name: String) {
            switch name {
            case "php", "phpVersion": self = .phpVersion
            case "healthRoute": self = .healthRoute
            case "cmd": self = .command
            case "documentRoot", "root": self = .documentRoot
            case "autoStart": self = .autoStart
            case "logFiles": self = .logFiles
            default: self.init(rawValue: name)
            }
        }
    }

    struct Line {
        let text: String
        let ending: String
        let section: String?
        let header: String?
        let key: String?
        let valueRange: Range<String.Index>?
        let commentStart: String.Index?
        let multilineEnd: String?
        let isContinuation: Bool

        var startsMultilineValue: Bool { multilineEnd != nil }

        init(_ text: String, ending: String, section: String?, continuation: Bool = false) {
            self.text = text
            self.ending = ending
            self.section = section
            isContinuation = continuation
            commentStart = HerdyTomlParser.delimiters(in: text, matching: "#", firstOnly: true).first
            if continuation {
                header = nil
                key = nil
                valueRange = nil
                multilineEnd = nil
                return
            }
            let body = text[..<(commentStart ?? text.endIndex)]
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                header = trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            } else {
                header = nil
            }
            if header == nil, let equals = body.firstIndex(of: "=") {
                key = HerdyTomlParser.unquote(String(body[..<equals]))
                let value = body[body.index(after: equals)...]
                let start = value.firstIndex { !$0.isWhitespace } ?? value.endIndex
                let end = value.lastIndex { !$0.isWhitespace }.map { value.index(after: $0) } ?? start
                valueRange = start..<end
                let trimmedValue = text[start..<end]
                if let fence = ["\"\"\"", "'''"].first(where: { trimmedValue.hasPrefix($0) }),
                   !trimmedValue.dropFirst(3).contains(fence) {
                    multilineEnd = fence
                } else if trimmedValue.hasPrefix("["),
                          HerdyTomlParser.delimiters(in: String(trimmedValue), matching: "[").count
                          > HerdyTomlParser.delimiters(in: String(trimmedValue), matching: "]").count {
                    multilineEnd = "]"
                } else {
                    multilineEnd = nil
                }
            } else {
                key = nil
                valueRange = nil
                multilineEnd = nil
            }
        }
    }

    static func lines(in content: String) -> [Line] {
        var result: [Line] = []
        var start = content.startIndex
        var section: String?
        var multilineEnd: String?
        func append(_ text: String, ending: String) {
            let line = Line(text, ending: ending, section: section, continuation: multilineEnd != nil)
            section = line.header ?? section
            if let end = multilineEnd {
                if end == "]" {
                    let body = text[..<(delimiters(in: text, matching: "#", firstOnly: true).first ?? text.endIndex)]
                    if body.trimmingCharacters(in: .whitespaces).hasSuffix(end) { multilineEnd = nil }
                } else if text.contains(end) {
                    multilineEnd = nil
                }
            } else {
                multilineEnd = line.multilineEnd
            }
            result.append(line)
        }
        for index in content.indices where content[index].isNewline {
            append(String(content[start..<index]), ending: String(content[index]))
            start = content.index(after: index)
        }
        if start != content.endIndex {
            append(String(content[start...]), ending: "")
        }
        return result
    }

    static func serviceCommands(_ content: String) -> [String] {
        lines(in: content).compactMap { line in
            guard line.section == "services", let range = line.valueRange else { return nil }
            let command = unquote(String(line.text[range]))
            return command.isEmpty ? nil : command
        }
    }

    public static func parse(_ content: String) -> SiteOverride {
        var result = SiteOverride()
        var env: [String: String] = [:]
        let lines = lines(in: content)
        for (index, line) in lines.enumerated() {
            guard let name = line.key, let range = line.valueRange else { continue }
            let value = String(line.text[range])
            if line.section == "env" {
                env[name] = unquote(value)
                continue
            }
            guard line.section == nil, let key = Key(name) else { continue }
            switch key {
            case .profile: result.profile = unquote(value)
            case .clientDir: result.clientDir = unquote(value)
            case .serverDir: result.serverDir = unquote(value)
            case .webMode: result.webMode = unquote(value)
            case .apiPrefix: result.apiPrefix = unquote(value)
            case .database: result.database = unquote(value)
            case .domain: result.domain = unquote(value)
            case .healthRoute: result.healthRoute = unquote(value)
            case .https:
                if let enabled = parseBool(value) { result.https = enabled }
            case .packageManager: result.packageManager = JavaScriptPackageManager(rawValue: unquote(value))
            case .phpVersion: result.phpVersion = unquote(value)
            case .command: result.command = unquote(value)
            case .port:
                if let port = Int(unquote(value)) { result.port = port }
            case .documentRoot: result.documentRoot = unquote(value)
            case .autoStart:
                if let enabled = parseBool(value) { result.autoStart = enabled }
            case .logFiles:
                if line.multilineEnd == "]" {
                    let rest = lines[(index + 1)...].prefix(while: \.isContinuation).map { part in
                        part.text[..<(part.commentStart ?? part.text.endIndex)]
                    }
                    let array = ([value] + rest.map(String.init)).joined(separator: " ")
                        .trimmingCharacters(in: .whitespaces)
                    if array.hasSuffix("]") { result.logFiles = parseStringList(array) }
                } else {
                    result.logFiles = parseStringList(value)
                }
            }
        }
        result.env = env.isEmpty ? nil : env
        return result
    }

    private static func delimiters(in text: String, matching delimiter: Character, firstOnly: Bool = false) -> [String.Index] {
        var quote: Character?
        var escaped = false
        var matches: [String.Index] = []
        for index in text.indices {
            let character = text[index]
            if escaped {
                escaped = false
            } else if character == "\\", quote == "\"" {
                escaped = true
            } else if character == quote {
                quote = nil
            } else if quote == nil {
                if character == "\"" || character == "'" {
                    quote = character
                } else if character == delimiter {
                    matches.append(index)
                    if firstOnly { break }
                }
            }
        }
        return matches
    }

    private static func unquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let quote = trimmed.first, trimmed.last == quote else { return trimmed }
        switch quote {
        case "\"":
            return (try? JSONDecoder().decode(String.self, from: Data(trimmed.utf8)))
                ?? String(trimmed.dropFirst().dropLast())
        case "'":
            return String(trimmed.dropFirst().dropLast())
        default:
            return trimmed
        }
    }

    private static func parseBool(_ value: String) -> Bool? {
        switch unquote(value).lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }

    private static func parseStringList(_ value: String) -> [String] {
        let inner = value.hasPrefix("[") && value.hasSuffix("]") ? String(value.dropFirst().dropLast()) : value
        var start = inner.startIndex
        var values: [String] = []
        for end in delimiters(in: inner, matching: ",") + [inner.endIndex] {
            let value = unquote(String(inner[start..<end]))
            if !value.isEmpty { values.append(value) }
            if end != inner.endIndex { start = inner.index(after: end) }
        }
        return values
    }
}
