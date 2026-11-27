import Foundation

public enum ViteQuickConfig {
    private static let wrapperName = ".herdy-vite.config.mjs"

    public struct Plan {
        public let packagePath: String
        public let wrapperPath: String
        public let originalCommand: String
        public let configuredCommand: String

        fileprivate let packageURL: URL
        fileprivate let wrapperURL: URL
        fileprivate let originalPackage: Data
        fileprivate let configuredPackage: Data
        fileprivate let wrapper: Data

        public func apply() throws {
            guard packageURL.resolvingSymlinksInPath() == packageURL,
                  try Data(contentsOf: packageURL) == originalPackage else {
                throw SetupError.message("package.json changed after the preview. Open Quick Config again.")
            }

            try wrapper.write(to: wrapperURL, options: .withoutOverwriting)
            do {
                try configuredPackage.write(to: packageURL, options: .atomic)
            } catch {
                if (try? Data(contentsOf: wrapperURL)) == wrapper {
                    try? FileManager.default.removeItem(at: wrapperURL)
                }
                throw error
            }
        }
    }

    public static func plan(projectPath: String) throws -> Plan {
        let root = URL(fileURLWithPath: projectPath, isDirectory: true).resolvingSymlinksInPath()
        let rootPackage = try Package(directory: root)
        let package: Package

        if isViteCommand(rootPackage.devCommand) || rootPackage.devCommand?.contains(wrapperName) == true {
            package = rootPackage
        } else {
            let candidates = bunDevPackages(in: rootPackage, under: root)
            guard candidates.count == 1, let candidate = candidates.first else {
                throw SetupError.message("Quick Config needs one identifiable Vite dev script. You can set the command and upstream port for other setups in Herdy.")
            }
            package = candidate
        }

        let wrapperURL = package.url.deletingLastPathComponent().appendingPathComponent(wrapperName)
        guard let command = package.devCommand,
              !command.contains(wrapperName),
              !FileManager.default.fileExists(atPath: wrapperURL.path) else {
            throw SetupError.message("This package already has a Herdy Vite configuration file or command.")
        }

        let directory = package.url.deletingLastPathComponent()
        let configs = ["js", "mjs", "ts", "mts", "cjs", "cts"].map { "vite.config.\($0)" }.filter {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
        guard configs.count <= 1 else {
            throw SetupError.message("More than one Vite config was found. Specify the dev command and upstream port in Herdy.")
        }

        let configuredCommand = "\(command.trimmingCharacters(in: .whitespacesAndNewlines)) --config \(wrapperName)"
        return try Plan(
            packagePath: String(package.url.path.dropFirst(root.path.count + 1)),
            wrapperPath: String(wrapperURL.path.dropFirst(root.path.count + 1)),
            originalCommand: command,
            configuredCommand: configuredCommand,
            packageURL: package.url,
            wrapperURL: wrapperURL,
            originalPackage: package.data,
            configuredPackage: package.replacingDevCommand(with: configuredCommand),
            wrapper: Data(wrapperContents(importing: configs.first).utf8)
        )
    }

    private static func isViteCommand(_ command: String?) -> Bool {
        switch command?.split(whereSeparator: \.isWhitespace).map(String.init) {
        case ["vite"], ["vite", "dev"], ["vite", "serve"]: return true
        default: return false
        }
    }

    private static func bunDevPackages(in package: Package, under root: URL) -> [Package] {
        guard let command = package.devCommand else { return [] }
        let tokens = command.split(whereSeparator: \.isWhitespace)
        guard tokens.starts(with: ["bun", "run", "--parallel"]),
              tokens.dropFirst(3).allSatisfy({ $0.range(of: #"^[a-zA-Z0-9:_-]+$"#, options: .regularExpression) != nil }) else {
            return []
        }

        var seen = Set<URL>()
        return tokens.dropFirst(3).compactMap { script in
            guard let task = package.scripts[String(script)] as? String else { return nil }
            let words = task.split(whereSeparator: \.isWhitespace)
            guard words.starts(with: ["bun", "--cwd"]), words.count == 4 || words.count == 5,
                  Array(words.dropFirst(3)) == ["dev"] || Array(words.dropFirst(3)) == ["run", "dev"],
                  words[2].range(of: #"^[a-zA-Z0-9_./-]+$"#, options: .regularExpression) != nil,
                  !words[2].hasPrefix("/") else { return nil }
            let directory = root.appendingPathComponent(String(words[2]), isDirectory: true).resolvingSymlinksInPath()
            guard directory.path.hasPrefix(root.path + "/"), seen.insert(directory).inserted,
                  let child = try? Package(directory: directory),
                  isViteCommand(child.devCommand) || child.devCommand?.contains(wrapperName) == true else { return nil }
            return child
        }
    }

    private struct Package {
        let url: URL
        let data: Data
        let object: [String: Any]
        let scripts: [String: Any]

        var devCommand: String? { scripts["dev"] as? String }

        init(directory: URL) throws {
            url = directory.appendingPathComponent("package.json")
            guard url.resolvingSymlinksInPath() == url,
                  let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let scripts = object["scripts"] as? [String: Any] else {
                throw SetupError.message("No readable package.json with scripts was found for this project.")
            }
            self.data = data
            self.object = object
            self.scripts = scripts
        }

        func replacingDevCommand(with command: String) throws -> Data {
            let source = String(decoding: data, as: UTF8.self)
            let encodedCommand = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
            let expression = try NSRegularExpression(pattern: #""dev"\s*:\s*("(?:[^"\\]|\\.)*")"#)
            let range = NSRange(source.startIndex..., in: source)
            var expected = object
            var newScripts = scripts
            newScripts["dev"] = command
            expected["scripts"] = newScripts

            let edits = expression.matches(in: source, range: range).compactMap { match -> Data? in
                guard let value = Range(match.range(at: 1), in: source) else { return nil }
                let edited = Data(source.replacingCharacters(in: value, with: encodedCommand).utf8)
                guard let parsed = try? JSONSerialization.jsonObject(with: edited) as? NSDictionary,
                      parsed.isEqual(expected as NSDictionary) else { return nil }
                return edited
            }
            guard edits.count == 1, let edited = edits.first else {
                throw SetupError.message("Quick Config could not identify a single package.json dev script to edit.")
            }
            return edited
        }
    }

    private static func wrapperContents(importing config: String?) -> String {
        let original = config.map { "import originalConfig from \"./\($0)\"" } ?? "const originalConfig = {}"
        return """
        \(original)

        // Herdy sets these variables for its own dev server processes.
        export default async function herdyConfig(env) {
          const config = await (typeof originalConfig === "function" ? originalConfig(env) : originalConfig)
          const port = Number(process.env.HERDY_UPSTREAM_PORT)
          if (!Number.isInteger(port) || port < 1 || port > 65535) return config

          const domain = process.env.HERDY_SITE_DOMAIN
          const server = { ...config.server, host: "127.0.0.1", port, strictPort: true }
          if (domain && /^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/i.test(domain) && server.allowedHosts !== true) {
            server.allowedHosts = [...new Set([...(server.allowedHosts ?? []), domain])]
          }
          return { ...config, server }
        }
        """
    }

    private enum SetupError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return nil
        }
    }
}
