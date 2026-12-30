import Foundation

extension ProjectFiles {
    func scriptManager(_ manifest: [String: Any]) -> JavaScriptPackageManager {
        JavaScriptPackageManager.infer(manifest: manifest) { name in
            // Lockfiles can exceed the manifest read limit. Only check their presence.
            let url = root.appendingPathComponent(name).resolvingSymlinksInPath()
            return url.path.hasPrefix(root.path + "/")
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    /// Inspect only the selected script and its direct entry point. Never execute project code.
    func scriptPort(_ script: String) -> (port: Int, source: String)? {
        func number(_ value: String?) -> Int? {
            guard let value, let port = Int(value), (1...65535).contains(port) else { return nil }
            return port
        }
        func code(_ path: String) -> String? {
            read(path)?.replacingOccurrences(
                of: #"(?s)/\*.*?\*/|(?m)^\s*//[^\n]*"#, with: "", options: .regularExpression)
        }
        guard script.utf8.count <= 4096,
              script.range(of: #"[;&|\n]"#, options: .regularExpression) == nil else { return nil }
        if let port = number(script.capture(#"(?:^|\s)(?:--port|-p)(?:=|\s+)["']?([0-9]{1,5})["']?(?=\s|$)"#)) {
            return (port, "script flag")
        }
        let env = number(script.capture(#"(?:^|\s)PORT=["']?([0-9]{1,5})["']?(?=\s|$)"#))
        if let entry = script.capture(#"(?:^|\s)(?:bun|node|tsx|ts-node)\s+(?:run\s+)?(?:--?[\w-]+\s+)*["']?([\w./-]+\.[cm]?[jt]sx?)["']?(?=\s|$)"#),
           let source = code(entry) {
            let listener = #"\b(?:listen|Bun\.serve)\s*\(\s*(?:\{[^{}]{0,512}?\bport\s*:\s*)?"#
            if let port = number(source.capture(listener + #"([0-9]{1,5})\s*[,})]"#)) {
                return (port, entry)
            }
            if let variable = source.capture(listener + #"([a-zA-Z_]\w*)\s*[,})]"#),
               let port = number(source.capture(#"\bconst\s+"# + variable + #"\s*=\s*([0-9]{1,5})\s*(?:;|\n|$)"#)) {
                return (port, entry)
            }
            if env == nil, let port = number(source.capture(#"\b(?:process|Bun)\.env\.PORT\s*\)?\s*(?:\|\||\?\?)\s*["']?([0-9]{1,5})\b"#)) {
                return (port, entry + " (fallback)")
            }
        }
        if let env { return (env, "script PORT") }
        if script.range(of: #"(?:^|\s)vite(?:\s|$)"#, options: .regularExpression) != nil {
            let section = script.contains("vite preview") ? "preview" : "server"
            for ext in ["ts", "js", "mts", "mjs", "cts", "cjs"] {
                let file = "vite.config." + ext
                if let source = code(file),
                   let port = number(source.capture("\\b" + section + #"\s*:\s*\{[^{}]{0,1024}?\bport\s*:\s*([0-9]{1,5})\s*[,}]"#)) {
                    return (port, file)
                }
            }
        }
        return nil
    }
}
