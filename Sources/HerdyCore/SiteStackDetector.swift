import Foundation

public struct SiteTechnology: Identifiable, Equatable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case language = "Languages"
        case framework = "Frameworks"
        case styling = "Styling & UI"
        case data = "Data & Services"
        case tooling = "Tooling"
    }

    public var id: String { "\(category.rawValue):\(name)" }
    public let name: String
    public let category: Category
    /// Relative file paths and declarations; never environment values or credentials.
    public let evidence: [String]
}

public struct SiteStackScan: Equatable, Sendable {
    public let technologies: [SiteTechnology]
    public let relations: [SiteStackRelation]
    public let isPartial: Bool
}

public struct SiteStackRelation: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case builtOn = "Built on"
        case runsOn = "Runs on"
        case integratesWith = "Integrates with"
        case definesService = "Defines service"
        case usesImage = "Uses image"
        case managesPackage = "Manages"
    }

    public var id: String { "\(source.id) → \(target.id): \(kind.rawValue)" }
    public let source: SiteTechnology
    public let target: SiteTechnology
    public let kind: Kind
    public let files: [String]
}

/// Reads project files only. Findings describe declared/configured technologies, not running services.
public enum SiteStackDetector {
    private typealias Category = SiteTechnology.Category
    private struct Rule {
        let name: String
        let category: Category
        let packages: [String]
    }

    private struct Relation: Hashable {
        let source: String
        let target: String
        let kind: SiteStackRelation.Kind
    }

    // The package supplies the integration or is built on the target technology.
    private static let javascriptLinks: [(package: String, source: String, target: String, kind: SiteStackRelation.Kind)] = [
        ("next", "Next.js", "React", .builtOn),
        ("nuxt", "Nuxt", "Vue", .builtOn),
        ("@sveltejs/kit", "SvelteKit", "Svelte", .builtOn),
        ("@mui/material", "Material UI", "React", .builtOn),
        ("daisyui", "DaisyUI", "Tailwind CSS", .builtOn),
        ("vitest", "Vitest", "Vite", .builtOn),
        ("@inertiajs/react", "Inertia.js", "React", .integratesWith),
        ("@inertiajs/vue3", "Inertia.js", "Vue", .integratesWith),
        ("@inertiajs/svelte", "Inertia.js", "Svelte", .integratesWith),
        ("laravel-vite-plugin", "Laravel", "Vite", .integratesWith),
        ("@vitejs/plugin-react", "Vite", "React", .integratesWith),
        ("@vitejs/plugin-react-swc", "Vite", "React", .integratesWith),
        ("@vitejs/plugin-vue", "Vite", "Vue", .integratesWith),
        ("@sveltejs/vite-plugin-svelte", "Vite", "Svelte", .integratesWith),
        ("@tailwindcss/vite", "Tailwind CSS", "Vite", .integratesWith)
    ]

    private static let composerLinks: [(package: String, source: String, target: String, kind: SiteStackRelation.Kind)] = [
        ("livewire/livewire", "Livewire", "Laravel", .builtOn),
        ("filament/filament", "Filament", "Livewire", .builtOn),
        ("laravel/reverb", "Laravel Reverb", "Laravel", .integratesWith),
        ("inertiajs/inertia-laravel", "Inertia.js", "Laravel", .integratesWith),
        ("phpunit/phpunit", "PHPUnit", "PHP", .runsOn),
        ("pestphp/pest", "Pest", "PHPUnit", .builtOn)
    ]

    private static let javascript: [Rule] = [
        Rule(name: "React", category: .framework, packages: ["react"]),
        Rule(name: "Vue", category: .framework, packages: ["vue"]),
        Rule(name: "Svelte", category: .framework, packages: ["svelte"]),
        Rule(name: "SvelteKit", category: .framework, packages: ["@sveltejs/kit"]),
        Rule(name: "Next.js", category: .framework, packages: ["next"]),
        Rule(name: "Nuxt", category: .framework, packages: ["nuxt"]),
        Rule(name: "Astro", category: .framework, packages: ["astro"]),
        Rule(name: "Angular", category: .framework, packages: ["@angular/core"]),
        Rule(name: "Solid", category: .framework, packages: ["solid-js"]),
        Rule(name: "Express", category: .framework, packages: ["express"]),
        Rule(name: "Fastify", category: .framework, packages: ["fastify"]),
        Rule(name: "NestJS", category: .framework, packages: ["@nestjs/core"]),
        Rule(name: "Hono", category: .framework, packages: ["hono"]),
        Rule(name: "Elysia", category: .framework, packages: ["elysia"]),
        Rule(name: "Inertia.js", category: .framework, packages: ["@inertiajs/react", "@inertiajs/vue3", "@inertiajs/svelte"]),
        Rule(name: "Alpine.js", category: .framework, packages: ["alpinejs"]),
        Rule(name: "Tailwind CSS", category: .styling, packages: ["tailwindcss", "@tailwindcss/vite"]),
        Rule(name: "Bootstrap", category: .styling, packages: ["bootstrap"]),
        Rule(name: "Sass", category: .styling, packages: ["sass", "sass-embedded"]),
        Rule(name: "Material UI", category: .styling, packages: ["@mui/material"]),
        Rule(name: "DaisyUI", category: .styling, packages: ["daisyui"]),
        Rule(name: "Prisma", category: .data, packages: ["prisma", "@prisma/client"]),
        Rule(name: "Drizzle", category: .data, packages: ["drizzle-orm"]),
        Rule(name: "Sequelize", category: .data, packages: ["sequelize"]),
        Rule(name: "Mongoose", category: .data, packages: ["mongoose"]),
        Rule(name: "PostgreSQL client", category: .data, packages: ["pg", "postgres"]),
        Rule(name: "MySQL client", category: .data, packages: ["mysql", "mysql2"]),
        Rule(name: "SQLite client", category: .data, packages: ["sqlite3", "better-sqlite3"]),
        Rule(name: "Redis client", category: .data, packages: ["redis", "ioredis"]),
        Rule(name: "Supabase client", category: .data, packages: ["@supabase/supabase-js"]),
        Rule(name: "Firebase client", category: .data, packages: ["firebase", "firebase-admin"]),
        Rule(name: "TypeScript", category: .language, packages: ["typescript"]),
        Rule(name: "Vite", category: .tooling, packages: ["vite"]),
        Rule(name: "Webpack", category: .tooling, packages: ["webpack"]),
        Rule(name: "Vitest", category: .tooling, packages: ["vitest"]),
        Rule(name: "Jest", category: .tooling, packages: ["jest"]),
        Rule(name: "Playwright", category: .tooling, packages: ["@playwright/test", "playwright"]),
        Rule(name: "Cypress", category: .tooling, packages: ["cypress"]),
        Rule(name: "ESLint", category: .tooling, packages: ["eslint"]),
        Rule(name: "Prettier", category: .tooling, packages: ["prettier"]),
        Rule(name: "Turborepo", category: .tooling, packages: ["turbo"])
    ]

    private static let composer: [Rule] = [
        Rule(name: "PHP", category: .language, packages: ["php"]),
        Rule(name: "Laravel", category: .framework, packages: ["laravel/framework"]),
        Rule(name: "Symfony", category: .framework, packages: ["symfony/framework-bundle"]),
        Rule(name: "Livewire", category: .framework, packages: ["livewire/livewire"]),
        Rule(name: "Inertia.js", category: .framework, packages: ["inertiajs/inertia-laravel"]),
        Rule(name: "Filament", category: .styling, packages: ["filament/filament"]),
        Rule(name: "Doctrine ORM", category: .data, packages: ["doctrine/orm"]),
        Rule(name: "Redis client", category: .data, packages: ["predis/predis", "ext-redis"]),
        Rule(name: "Laravel Reverb", category: .data, packages: ["laravel/reverb"]),
        Rule(name: "PHPUnit", category: .tooling, packages: ["phpunit/phpunit"]),
        Rule(name: "Pest", category: .tooling, packages: ["pestphp/pest"])
    ]

    private static let excluded: Set<String> = [
        "node_modules", "vendor", "dist", "build", "coverage", "target", "__pycache__",
        "venv", "env", "Pods", "Carthage", "storage", "logs"
    ]

    public static func scan(path: String) -> SiteStackScan {
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var partial = false
        var findings: [String: (name: String, category: Category, evidence: Set<String>)] = [:]
        var technologiesByDirectory: [String: Set<String>] = [:]
        var relationFiles: [Relation: Set<String>] = [:]
        var viteManifestsWithoutPackageManager = Set<String>()
        var bunLockfilesByDirectory: [String: [String]] = [:]
        var languageSamples: [String: String] = [:]
        var frameworkSamples: [String: String] = [:]
        func directory(of file: String) -> String { (file as NSString).deletingLastPathComponent }
        func add(_ name: String, _ category: Category, _ file: String, declaration: String? = nil) {
            let key = "\(category.rawValue):\(name)"
            if findings[key] == nil { findings[key] = (name, category, []) }
            let evidence = declaration.map { "\(file) · \($0)" } ?? file
            findings[key]?.evidence.insert(evidence)
            technologiesByDirectory[directory(of: file), default: []].insert(name)
        }
        func link(_ source: String, _ target: String, _ kind: SiteStackRelation.Kind, file: String) {
            let relation = Relation(source: source, target: target, kind: kind)
            relationFiles[relation, default: []].insert(file)
        }
        func read(_ file: URL, size: Int?) -> String? {
            guard let size, size <= 524_288 else { partial = true; return nil }
            guard let content = try? String(contentsOf: file, encoding: .utf8) else { partial = true; return nil }
            return content
        }
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
            errorHandler: { _, _ in partial = true; return true }
        ) else { return SiteStackScan(technologies: [], relations: [], isPartial: true) }
        var visited = 0
        for case let file as URL in files {
            visited += 1
            if visited > 20_000 || Task.isCancelled { partial = true; break }
            guard let info = try? file.resourceValues(forKeys: Set(keys)) else { partial = true; continue }
            if info.isSymbolicLink == true { files.skipDescendants(); continue }
            let canonicalPath = file.resolvingSymlinksInPath().path
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard canonicalPath.hasPrefix(prefix) else { partial = true; files.skipDescendants(); continue }
            let relative = String(canonicalPath.dropFirst(prefix.count))
            let name = file.lastPathComponent
            if info.isDirectory == true {
                if excluded.contains(name) { files.skipDescendants() }
                else if files.level >= 8 { files.skipDescendants(); partial = true }
                continue
            }
            guard info.isRegularFile == true else { continue }

            let languages: [String: String] = ["php": "PHP", "js": "JavaScript", "jsx": "JavaScript", "mjs": "JavaScript", "cjs": "JavaScript", "ts": "TypeScript", "tsx": "TypeScript", "py": "Python", "rs": "Rust", "go": "Go", "rb": "Ruby", "html": "HTML", "css": "CSS", "scss": "Sass"]
            if let language = languages[file.pathExtension] {
                // One representative source file per language keeps large projects readable.
                if relative < (languageSamples[language] ?? "\u{10ffff}") { languageSamples[language] = relative }
            }
            if name == "package.json" || name == "composer.json" {
                guard let content = read(file, size: info.fileSize),
                      let data = content.data(using: .utf8),
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    partial = true
                    continue
                }
                let isJavaScript = name == "package.json"
                let sections = isJavaScript ? ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] : ["require", "require-dev"]
                var declaredPackages = Set<String>()
                for section in sections {
                    guard let dependencies = json[section] as? [String: Any] else { continue }
                    declaredPackages.formUnion(dependencies.compactMap { $0.value is String ? $0.key : nil })
                    for rule in isJavaScript ? javascript : composer {
                        for package in rule.packages {
                            if let version = dependencies[package] as? String {
                                add(rule.name, rule.category, relative, declaration: "\(section): \(package) \(version)")
                                if !isJavaScript && rule.category == .framework {
                                    link(rule.name, "PHP", .runsOn, file: relative)
                                }
                            }
                        }
                    }
                }
                if !isJavaScript { add("PHP", .language, relative) }
                for rule in isJavaScript ? javascriptLinks : composerLinks where declaredPackages.contains(rule.package) {
                    link(rule.source, rule.target, rule.kind, file: relative)
                }
                let engines = json["engines"] as? [String: Any] ?? [:]
                for (key, technology) in [("node", "Node.js"), ("bun", "Bun")] {
                    if let version = engines[key] as? String { add(technology, .tooling, relative, declaration: "engines.\(key): \(version)") }
                }
                let managerNames = ["npm": "npm", "pnpm": "pnpm", "yarn": "Yarn", "bun": "Bun"]
                let manager = json["packageManager"] as? String
                let tool = manager?.split(separator: "@").first.flatMap { managerNames[String($0)] }
                if let manager, let tool {
                    add(tool, .tooling, relative, declaration: "packageManager: \(manager)")
                }
                if isJavaScript, declaredPackages.contains("vite") {
                    if tool == "Bun" {
                        link("Bun", "Vite", .managesPackage, file: relative)
                    } else if manager == nil {
                        viteManifestsWithoutPackageManager.insert(relative)
                    }

                    let scripts = json["scripts"] as? [String: String] ?? [:]
                    for (script, command) in scripts.sorted(by: { $0.key < $1.key }) {
                        if command.range(of: #"^\s*(?:bun(?:\s+run)?|bunx)\s+--bun\s+vite(?:\s|$)"#, options: .regularExpression) != nil {
                            add("Bun", .tooling, relative, declaration: "scripts.\(script) · Vite runs with Bun")
                            link("Vite", "Bun", .runsOn, file: relative)
                        }
                        let explicitNode = command.range(of: #"^\s*node\s+(?:\./)?node_modules/vite/bin/vite\.js(?:\s|$)"#, options: .regularExpression) != nil
                        let plainVite = command.range(of: #"^\s*vite(?:\s|$)"#, options: .regularExpression) != nil
                        if explicitNode || (plainVite && engines["node"] is String) {
                            add("Node.js", .tooling, relative, declaration: "scripts.\(script) · Vite runs with Node.js")
                            link("Vite", "Node.js", .runsOn, file: relative)
                        }
                    }
                }
            }

            let markers: [String: (String, Category)] = [
                "artisan": ("Laravel", .framework), "wp-config.php": ("WordPress", .framework),
                "manage.py": ("Django", .framework), "Cargo.toml": ("Rust", .language),
                "go.mod": ("Go", .language), "Gemfile": ("Ruby", .language),
                "pyproject.toml": ("Python", .language), "requirements.txt": ("Python", .language),
                "bun.lock": ("Bun", .tooling), "bun.lockb": ("Bun", .tooling), "bunfig.toml": ("Bun", .tooling),
                "package-lock.json": ("npm", .tooling), "pnpm-lock.yaml": ("pnpm", .tooling),
                "yarn.lock": ("Yarn", .tooling), "uv.lock": ("uv", .tooling), "poetry.lock": ("Poetry", .tooling),
                "Dockerfile": ("Docker", .tooling), "compose.yaml": ("Docker Compose", .tooling),
                "compose.yml": ("Docker Compose", .tooling), "docker-compose.yml": ("Docker Compose", .tooling),
                "docker-compose.yaml": ("Docker Compose", .tooling), "Trunk.toml": ("Trunk", .tooling),
                "schema.prisma": ("Prisma", .data)
            ]
            if let marker = markers[name] { add(marker.0, marker.1, relative) }
            if name == "bun.lock" || name == "bun.lockb" {
                bunLockfilesByDirectory[directory(of: relative), default: []].append(relative)
            }
            if name == "Dockerfile", let content = read(file, size: info.fileSize) {
                for image in dockerBaseImages(content) {
                    add(image.technology, image.category, relative, declaration: "FROM \(image.name)")
                    link("Docker", image.technology, .usesImage, file: relative)
                }
            }
            if ["vue", "svelte"].contains(file.pathExtension) {
                let framework = file.pathExtension == "vue" ? "Vue" : "Svelte"
                if relative < (frameworkSamples[framework] ?? "\u{10ffff}") { frameworkSamples[framework] = relative }
            }
            for (prefix, technology, category) in [
                ("vite.config.", "Vite", Category.tooling), ("next.config.", "Next.js", .framework),
                ("nuxt.config.", "Nuxt", .framework), ("astro.config.", "Astro", .framework),
                ("svelte.config.", "Svelte", .framework), ("tailwind.config.", "Tailwind CSS", .styling),
                ("tsconfig.", "TypeScript", .language)
            ] where name.hasPrefix(prefix) {
                add(technology, category, relative)
            }

            // Match dependency declarations, not arbitrary substring mentions in docs or scripts.
            let textRules: [(String, String, Category)]
            let manifestLanguage: String?
            if name == "requirements.txt" || name == "pyproject.toml" {
                manifestLanguage = "Python"
                textRules = [("django", "Django", .framework), ("fastapi", "FastAPI", .framework),
                             ("flask", "Flask", .framework), ("sqlalchemy", "SQLAlchemy", .data),
                             ("redis", "Redis client", .data), ("psycopg", "PostgreSQL client", .data),
                             ("psycopg2", "PostgreSQL client", .data), ("pymongo", "MongoDB client", .data),
                             ("pytest", "pytest", .tooling)]
            } else if name == "Cargo.toml" {
                manifestLanguage = "Rust"
                textRules = [("axum", "Axum", .framework), ("actix-web", "Actix Web", .framework),
                             ("rocket", "Rocket", .framework), ("leptos", "Leptos", .framework),
                             ("diesel", "Diesel", .data), ("sqlx", "SQLx", .data), ("tokio", "Tokio", .tooling)]
            } else if name == "Gemfile" {
                manifestLanguage = "Ruby"
                textRules = [("rails", "Rails", .framework), ("sinatra", "Sinatra", .framework),
                             ("pg", "PostgreSQL client", .data), ("mysql2", "MySQL client", .data),
                             ("redis", "Redis client", .data), ("rspec", "RSpec", .tooling)]
            } else if name == "go.mod" {
                manifestLanguage = "Go"
                textRules = [("github.com/gin-gonic/gin", "Gin", .framework),
                             ("github.com/labstack/echo/v4", "Echo", .framework),
                             ("github.com/gofiber/fiber/v2", "Fiber", .framework),
                             ("gorm.io/gorm", "GORM", .data)]
            } else { textRules = []; manifestLanguage = nil }
            if let manifestLanguage, let content = read(file, size: info.fileSize) {
                let dependencies = dependencyNames(content, manifest: name)
                for (package, technology, category) in textRules {
                    if dependencies.contains(package) {
                        add(technology, category, relative, declaration: package)
                        if category == .framework { link(technology, manifestLanguage, .runsOn, file: relative) }
                    }
                }
            }
            if ["compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml"].contains(name),
               let content = read(file, size: info.fileSize) {
                for (image, technology) in [("postgres", "PostgreSQL"), ("mysql", "MySQL"), ("mariadb", "MariaDB"), ("redis", "Redis"), ("mongo", "MongoDB"), ("getmeili/meilisearch", "Meilisearch"), ("typesense/typesense", "Typesense"), ("minio/minio", "MinIO")] {
                    let escaped = NSRegularExpression.escapedPattern(for: image)
                    if content.range(of: "(?m)^\\s*image:\\s*[\"']?(?:docker\\.io/)?\(escaped)(?=[:@\\s\"']|$)", options: .regularExpression) != nil {
                        add(technology, .data, relative, declaration: "image: \(image)")
                        link("Docker Compose", technology, .definesService, file: relative)
                    }
                }
            }
        }
        for manifest in viteManifestsWithoutPackageManager {
            let lockfiles = bunLockfilesByDirectory[directory(of: manifest), default: []]
            if !lockfiles.isEmpty {
                link("Bun", "Vite", .managesPackage, file: manifest)
                for lockfile in lockfiles { link("Bun", "Vite", .managesPackage, file: lockfile) }
            }
        }
        for (language, relative) in languageSamples {
            add(language, language == "Sass" ? .styling : .language, relative)
        }
        for (framework, relative) in frameworkSamples { add(framework, .framework, relative) }
        let technologies = findings.values.map {
            SiteTechnology(name: $0.name, category: $0.category, evidence: $0.evidence.sorted())
        }.sorted { lhs, rhs in
            if lhs.category != rhs.category {
                return Category.allCases.firstIndex(of: lhs.category)! < Category.allCases.firstIndex(of: rhs.category)!
            }
            return lhs.name < rhs.name
        }
        let technologyByName = Dictionary(grouping: technologies, by: \.name)
        let relations = relationFiles.compactMap { relation, files -> SiteStackRelation? in
            guard let source = technologyByName[relation.source]?.first,
                  let target = technologyByName[relation.target]?.first else { return nil }
            let supportingFiles = files.filter { file in
                let local = technologiesByDirectory[directory(of: file), default: []]
                return local.contains(source.name) && local.contains(target.name)
            }
            guard !supportingFiles.isEmpty else { return nil }
            return SiteStackRelation(source: source, target: target, kind: relation.kind, files: supportingFiles.sorted())
        }.sorted { ($0.source.name, $0.target.name, $0.kind.rawValue) < ($1.source.name, $1.target.name, $1.kind.rawValue) }
        return SiteStackScan(technologies: technologies, relations: relations, isPartial: partial)
    }

    private static func dockerBaseImages(_ content: String) -> [(name: String, technology: String, category: Category)] {
        let known: [String: (String, Category)] = ["node": ("Node.js", .tooling), "oven/bun": ("Bun", .tooling), "php": ("PHP", .language)]
        var stages = Set<String>()
        var images: [(String, String, Category)] = []
        var instruction = ""
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.hasSuffix("\\") {
                instruction += trimmed.dropLast() + " "
                continue
            }
            let words = (instruction + trimmed).split(whereSeparator: \.isWhitespace)
            instruction = ""
            // Stop at a heredoc, where a line beginning with FROM could be its body.
            if words.dropFirst().contains(where: { $0.hasPrefix("<<") }) { break }
            guard words.first?.uppercased() == "FROM" else { continue }
            let arguments = words.dropFirst().drop(while: { $0.hasPrefix("--platform=") })
            guard let image = arguments.first else { continue }
            let isStage = stages.contains(image.lowercased())
            if arguments.dropFirst().first?.uppercased() == "AS", let alias = arguments.dropFirst(2).first {
                stages.insert(alias.lowercased())
            }
            guard !isStage else { continue }
            var name = image.prefix { $0 != "@" }
            if let tag = name.lastIndex(of: ":"), !name[tag...].contains("/") { name = name[..<tag] }
            if name.hasPrefix("docker.io/") { name = name.dropFirst("docker.io/".count) }
            if name.hasPrefix("library/") { name = name.dropFirst("library/".count) }
            if let (technology, category) = known[String(name)] {
                images.append((String(name), technology, category))
            }
        }
        return images
    }

    private static func dependencyNames(_ content: String, manifest: String) -> Set<String> {
        func captures(_ text: String, _ pattern: String) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]).lowercased() }
            }
        }
        var result = Set<String>()
        var section = ""
        var dependencyArray = false
        var goRequireBlock = false
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if manifest == "requirements.txt" {
                result.formUnion(captures(line, #"^([a-z0-9][a-z0-9_.-]*)(?:\[|\s|[<>=!~;@]|$)"#))
                continue
            }
            if manifest == "Gemfile" {
                result.formUnion(captures(line, #"^gem\s+["']([^"']+)["']"#))
                continue
            }
            if manifest == "go.mod" {
                if line.hasPrefix("require (") { goRequireBlock = true; continue }
                if line == ")" { goRequireBlock = false; continue }
                let declaration = goRequireBlock ? line : (line.hasPrefix("require ") ? String(line.dropFirst(8)) : "")
                result.formUnion(captures(declaration, #"^([a-z0-9./_-]+)\s+v[0-9]"#))
                continue
            }
            if let header = captures(line, #"^\[([^\]]+)\]\s*(?:#.*)?$"#).first {
                section = header
                dependencyArray = false
                if manifest == "Cargo.toml" {
                    result.formUnion(captures(section, #"(?:^|\.)(?:dependencies|dev-dependencies|build-dependencies)\.([a-z0-9_-]+)$"#))
                }
                continue
            }
            if manifest == "Cargo.toml" {
                if ["dependencies", "dev-dependencies", "build-dependencies"].contains(where: { section == $0 || section.hasSuffix("." + $0) }) {
                    result.formUnion(captures(line, #"^["']?([a-z0-9_-]+)["']?\s*="#))
                }
            } else {
                if section == "tool.poetry.dependencies" || section == "tool.poetry.dev-dependencies" || (section.hasPrefix("tool.poetry.group.") && section.hasSuffix(".dependencies")) {
                    result.formUnion(captures(line, #"^["']?([a-z0-9_.-]+)["']?\s*="#))
                }
                if section == "project", line.range(of: #"^dependencies\s*=\s*\["#, options: .regularExpression) != nil {
                    dependencyArray = true
                }
                if dependencyArray || section == "project.optional-dependencies" || section == "dependency-groups" {
                    result.formUnion(captures(line, #"["']([a-z0-9][a-z0-9_.-]*)(?:\[|\s|[<>=!~;@"'])"#))
                }
                if line.range(of: #"\]\s*(?:#.*)?$"#, options: .regularExpression) != nil { dependencyArray = false }
            }
        }
        return result
    }
}
