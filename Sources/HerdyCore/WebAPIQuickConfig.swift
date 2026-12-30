import Foundation

/// A pair is offered only when both launches and both listening ports are identifiable.
public struct WebAPIScript: Equatable, Sendable {
    public static let command = "herdy:run web-api"
    public let web: String
    public let api: String
    public let webPort: Int
    public let apiPort: Int

    static func detect(_ files: ProjectFiles) -> Self? {
        let manifest = files.json("package.json") ?? [:]
        let rootManager = files.scriptManager(manifest)
        let scripts = manifest["scripts"] as? [String: String] ?? [:]
        typealias Launch = (command: String, port: Int)
        func find(_ names: [String], folders: [String], frontend: Bool) -> Launch? {
            func port(_ script: String, in project: ProjectFiles) -> Int? {
                if let match = project.scriptPort(script) { return match.port }
                if frontend, script.capture(#"^(vite)(?: dev)?$"#) != nil { return 5173 }
                return nil
            }
            for name in names {
                guard let body = scripts[name] else { continue }
                var project = files
                var script = body
                if let directory = body.capture(#"^cd\s+([\w./-]+)\s*&&\s*"#) {
                    guard folders.contains(directory), files.file(directory + "/package.json") != nil,
                          let separator = body.range(of: "&&") else { continue }
                    project = ProjectFiles(files.root.appendingPathComponent(directory).path)
                    script = body[separator.upperBound...].trimmingCharacters(in: .whitespaces)
                    if let nested = script.capture(#"^(?:npm|bun|pnpm|yarn)\s+(?:run\s+)?(dev|start|serve)$"#),
                       let local = project.json("package.json")?["scripts"] as? [String: String] {
                        script = local[nested] ?? script
                    }
                }
                if name == "dev" && frontend && !body.contains("vite") && !body.contains("next")
                    && !body.contains("web/") && !body.contains("client/") { continue }
                if name == "dev" && !frontend && !body.contains("api/") && !body.contains("server")
                    && !body.contains("backend") && !body.contains("Bun.serve") { continue }
                if let value = port(script, in: project) {
                    return ("\(rootManager.rawValue) run \(name)", value)
                }
            }
            var found = [Launch]()
            for folder in folders where files.file(folder + "/package.json") != nil {
                let child = ProjectFiles(files.root.appendingPathComponent(folder).path)
                guard let package = child.json("package.json"),
                      let local = package["scripts"] as? [String: String] else { continue }
                var manager = child.scriptManager(package)
                if manager == .npm && package["packageManager"] == nil && child.file("package-lock.json") == nil {
                    manager = rootManager
                }
                for name in ["dev", "start", "serve"] {
                    guard let script = local[name], let number = port(script, in: child) else { continue }
                    found.append(("cd \(folder) && \(manager.rawValue) run \(name)", number))
                    break
                }
            }
            return found.count == 1 ? found.first : nil
        }
        guard let web = find(["web", "dev:web", "frontend", "dev:frontend", "client", "dev:client", "dev"],
                             folders: ["apps/web", "apps/client", "apps/frontend", "frontend", "web", "client"], frontend: true),
              let api = find(["api", "dev:api", "backend", "dev:backend", "server", "dev:server", "dev"],
                             folders: ["apps/api", "apps/server", "apps/backend", "backend", "api", "server"], frontend: false),
              web.command != api.command, web.port != api.port else { return nil }
        return Self(web: web.command, api: api.command, webPort: web.port, apiPort: api.port)
    }
}

extension HerdyTomlParser {
    static func script(_ command: String, in source: String) -> (web: String, api: String?, apiPort: Int?)? {
        guard let name = command.capture(#"^herdy:run ([A-Za-z0-9_-]+)$"#) else { return nil }
        var fields = [String: String]()
        for line in lines(in: source) {
            guard let key = line.key, let range = line.valueRange,
                  line.section == "scripts.\(name)" || (line.section == "scripts" && key == name) else { continue }
            let field = line.section == "scripts" ? "web" : key
            guard !line.startsMultilineValue, fields[field] == nil else { return nil }
            fields[field] = unquote(String(line.text[range]))
        }
        guard let web = fields["web"], !web.isEmpty else { return nil }
        if let api = fields["api"] {
            guard !api.isEmpty, let port = fields["api_port"].flatMap(Int.init),
                  (1...65535).contains(port) else { return nil }
            return (web, api, port)
        }
        return (web, nil, nil)
    }
}
