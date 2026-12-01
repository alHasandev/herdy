import Foundation

struct CodeGraphEloquent {
    private static let identifier = #"[A-Za-z_][A-Za-z_0-9]*"#
    private static let qualified = #"\\?"# + identifier + #"(?:\\"# + identifier + ")*"
    private static let methods = """
        create|forceCreate|firstOrCreate|firstOrNew|updateOrCreate|insert|insertOrIgnore|upsert|destroy|truncate|query|all|find|findMany|findOrFail|first|firstOrFail|get|where|whereIn|whereNotIn|whereHas|whereNull|whereNotNull|with|select|orderBy|latest|oldest|count|exists|paginate
        """
    private static let calls = try! NSRegularExpression(pattern:
        #"(?<![\\$\w])("# + qualified + #")\s*::\s*(?:"# + methods + #")\s*\("#
        + "|" + CodeGraphDatabase.phpTrivia, options: .caseInsensitive
    )
    private static let declarations = try! NSRegularExpression(pattern:
        #"\bnamespace\s+("# + qualified + #")\s*[;{]"#
        + #"|\buse\s+("# + qualified + #")(?:\s+as\s+("# + identifier + #"))?\s*;"#
        + #"|(?<![:\w])class\s+("# + identifier + #")(?:\s+extends\s+("# + qualified + "))?"
        + "|" + CodeGraphDatabase.phpTrivia, options: .caseInsensitive
    )
    private static let settings = try! NSRegularExpression(pattern:
        #"\b(?:public|protected|private)\s+(?:\??string\s+)?\$(table|connection)\b(?:\s*=\s*("#
        + CodeGraphDatabase.literal + #"|null)\s*(?=;))?"#
        + #"|\bfunction\s+(getTable)\s*\("#
        + "|" + CodeGraphDatabase.phpTrivia, options: .caseInsensitive
    )
    private static let modelBases: Set<String> = [
        #"illuminate\database\eloquent\model"#,
        #"illuminate\foundation\auth\user"#
    ]

    private struct Scope {
        var namespace = ""
        var imports: [String: String] = [:]
        var className: String?
        var parent: String?

        func resolve(_ name: String) -> String {
            if name.hasPrefix("\\") { return String(name.dropFirst()) }
            let parts = name.split(separator: "\\").map(String.init)
            guard let first = parts.first else { return name }
            if first.lowercased() == "namespace" {
                return ([namespace].filter { !$0.isEmpty } + parts.dropFirst()).joined(separator: "\\")
            }
            if let imported = imports[first.lowercased()] {
                return ([imported] + parts.dropFirst()).joined(separator: "\\")
            }
            return namespace.isEmpty ? name : namespace + "\\" + name
        }
    }

    private struct ComposerManifest: Decodable {
        struct Autoload: Decodable {
            let psr4: [String: Paths]?
            enum CodingKeys: String, CodingKey { case psr4 = "psr-4" }
        }

        struct Paths: Decodable {
            let directories: [String]
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let directory = try? value.decode(String.self) {
                    directories = [directory]
                } else {
                    directories = try value.decode([String].self)
                }
            }
        }

        let autoload: Autoload?
    }

    let root: URL
    private var scopes: [String: Scope] = [:]
    private var models: [String: CodeGraphTable?] = [:]
    private lazy var mappings: [(prefix: String, paths: [String])] = {
        guard let manifest = CodeGraphDatabase.sourceText(for: "composer.json", root: root),
              let parsed = try? JSONDecoder().decode(ComposerManifest.self, from: Data(manifest.utf8)),
              let psr4 = parsed.autoload?.psr4 else { return [] }
        return psr4.map { ($0.key, $0.value.directories) }.sorted { $0.0.count > $1.0.count }
    }()

    init(root: URL) {
        self.root = root
    }

    mutating func tables(in source: String, path: String, lines: [String]) -> [CodeGraphTable] {
        let names = Self.calls.matches(in: source, range: NSRange(source.startIndex..., in: source))
            .compactMap { CodeGraphDatabase.capture(1, in: $0, source: source) }
        guard !names.isEmpty else { return [] }
        if scopes[path] == nil {
            scopes[path] = Self.scope(in: lines.joined(separator: "\n"))
        }
        guard let scope = scopes[path] else { return [] }
        return names.compactMap { name in
            let reference: String
            if ["self", "static"].contains(name.lowercased()), let className = scope.className {
                reference = scope.resolve("namespace\\" + className)
            } else {
                reference = scope.resolve(name)
            }
            if let cached = models[reference] { return cached }
            let table = modelTable(for: reference)
            models.updateValue(table, forKey: reference)
            return table
        }
    }

    private static func scope(in source: String) -> Scope {
        var scope = Scope()
        declarations.enumerateMatches(in: source, range: NSRange(source.startIndex..., in: source)) { match, _, stop in
            guard let match else { return }
            if let namespace = CodeGraphDatabase.capture(1, in: match, source: source) {
                scope.namespace = namespace
            } else if let imported = CodeGraphDatabase.capture(2, in: match, source: source),
                      let name = imported.split(separator: "\\").last {
                let alias = CodeGraphDatabase.capture(3, in: match, source: source) ?? String(name)
                scope.imports[alias.lowercased()] = imported.hasPrefix("\\") ? String(imported.dropFirst()) : imported
            } else if let name = CodeGraphDatabase.capture(4, in: match, source: source) {
                scope.className = name
                scope.parent = CodeGraphDatabase.capture(5, in: match, source: source)
                stop.pointee = true
            }
        }
        return scope
    }

    private mutating func modelTable(for reference: String) -> CodeGraphTable? {
        for mapping in mappings where reference.hasPrefix(mapping.prefix) {
            let filename = reference.dropFirst(mapping.prefix.count).replacingOccurrences(of: "\\", with: "/") + ".php"
            for directory in mapping.paths {
                guard !directory.hasPrefix("/") else { continue }
                let path = directory.isEmpty ? filename : directory + "/" + filename
                if let source = CodeGraphDatabase.sourceText(for: path, root: root) {
                    return Self.modelTable(in: source, reference: reference)
                }
            }
        }
        return nil
    }

    private static func modelTable(in source: String, reference: String) -> CodeGraphTable? {
        let scope = scope(in: source)
        guard let name = scope.className, scope.resolve("namespace\\" + name) == reference,
              let parent = scope.parent, modelBases.contains(scope.resolve(parent).lowercased()) else { return nil }

        var table: String?
        var connection: String?
        for match in settings.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            // An overridden getTable can choose a name at runtime.
            if CodeGraphDatabase.capture(3, in: match, source: source) != nil { return nil }
            guard let property = CodeGraphDatabase.capture(1, in: match, source: source) else { continue }
            let literal = CodeGraphDatabase.capture(2, in: match, source: source)
            let value = literal.flatMap { CodeGraphDatabase.literalValue($0, isPHP: true) }
            if property == "table" {
                if literal?.lowercased() != "null" && value?.isEmpty != false { return nil }
                table = literal?.lowercased() == "null" ? nil : value
            } else if property == "connection", literal?.lowercased() != "null" {
                connection = value
            }
        }
        return CodeGraphTable(name: table ?? conventionalTableName(name), connection: connection)
    }

    private static func conventionalTableName(_ name: String) -> String {
        let snake = name.replacingOccurrences(of: #"(.)(?=[A-Z])"#, with: "$1_", options: .regularExpression).lowercased()
        let words = snake.split(separator: "_", omittingEmptySubsequences: false)
        guard let last = words.last else { return snake }
        let irregular = ["person": "people", "man": "men", "woman": "women", "child": "children",
                         "mouse": "mice", "analysis": "analyses", "index": "indices"]
        let plural: String
        if let form = irregular[String(last)] {
            plural = form
        } else if last.range(of: #"[^aeiou]y$"#, options: .regularExpression) != nil {
            plural = last.dropLast() + "ies"
        } else if last.range(of: #"(?:ss|us|sh|ch|x|z)$"#, options: .regularExpression) != nil {
            plural = last + "es"
        } else if last.hasSuffix("s") || ["data", "staff", "equipment", "series", "species"].contains(last) {
            plural = String(last)
        } else {
            plural = last + "s"
        }
        return (words.dropLast().map(String.init) + [plural]).joined(separator: "_")
    }
}
