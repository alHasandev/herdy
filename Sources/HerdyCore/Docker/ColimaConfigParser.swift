import Foundation

public enum ColimaConfigParser {
    private struct RawColimaProfile: Decodable {
        let name: String?
        let status: String?
        let arch: String?
        let cpus: Int?
        let memory: Int64?
        let disk: Int64?
        let runtime: String?
        let address: String?

        func toModel() -> ColimaProfileStatus? {
            guard let rawName = name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty else {
                return nil
            }
            return ColimaProfileStatus(
                name: rawName,
                status: ColimaProfileState(rawStatus: status ?? ""),
                arch: arch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ColimaArch.hostDefault.rawValue,
                cpus: cpus ?? 0,
                memoryBytes: memory ?? 0,
                diskBytes: disk ?? 0,
                runtime: runtime?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "docker",
                address: address?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
        }
    }

    public static func parseColimaListJSON(_ data: Data) -> [ColimaProfileStatus] {
        guard !data.isEmpty else { return [] }
        let decoder = JSONDecoder()

        var profiles: [ColimaProfileStatus] = []

        if let array = try? decoder.decode([RawColimaProfile].self, from: data) {
            profiles = array.compactMap { $0.toModel() }
        } else if let text = String(data: data, encoding: .utf8) {
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let lineData = trimmed.data(using: .utf8) else {
                    continue
                }
                if let raw = try? decoder.decode(RawColimaProfile.self, from: lineData),
                   let model = raw.toModel() {
                    profiles.append(model)
                }
            }
        }

        return profiles.sorted { lhs, rhs in
            if lhs.name == "default" && rhs.name != "default" { return true }
            if rhs.name == "default" && lhs.name != "default" { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func parseColimaYAML(_ content: String, profileName: String) -> ColimaProfileConfig {
        var config = ColimaProfileConfig(profileName: profileName)
        var currentTopKey: String?
        var currentNestedKey: String?

        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let stripped = stripYAMLComment(rawLine)
            let trimmed = stripped.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let indent = rawLine.prefix { $0 == " " }.count

            if indent == 0 {
                currentNestedKey = nil
                if let (key, val) = splitYAMLKeyValue(trimmed) {
                    currentTopKey = key
                    switch key {
                    case "cpu":
                        if let v = Int(val) { config.cpu = max(1, v) }
                    case "memory":
                        if let v = Double(val) { config.memoryGiB = max(1, v) }
                    case "disk":
                        if let v = Int(val) { config.diskGiB = max(10, v) }
                    case "arch":
                        if let arch = ColimaArch(rawValue: unquoteYAML(val)) {
                            config.arch = arch
                        }
                    case "vmType":
                        if let vm = ColimaVMType(rawValue: unquoteYAML(val)) {
                            config.vmType = vm
                        }
                    case "mountType":
                        if let mount = ColimaMountType(rawValue: unquoteYAML(val)) {
                            config.mountType = mount
                        }
                    case "mountInotify":
                        if let b = parseYAMLBool(val) { config.mountInotify = b }
                    case "rosetta":
                        if let b = parseYAMLBool(val) { config.rosetta = b }
                    default:
                        break
                    }
                }
                continue
            }

            if currentTopKey == "network" {
                if trimmed.hasPrefix("- "), currentNestedKey == "dns" {
                    let item = unquoteYAML(String(trimmed.dropFirst(2)))
                    if !item.isEmpty, !config.dnsServers.contains(item) {
                        config.dnsServers.append(item)
                    }
                } else if let (key, val) = splitYAMLKeyValue(trimmed) {
                    currentNestedKey = key
                    switch key {
                    case "address":
                        if let b = parseYAMLBool(val) { config.networkAddress = b }
                    case "dns":
                        if val.hasPrefix("[") && val.hasSuffix("]") {
                            let inner = String(val.dropFirst().dropLast())
                            let items = inner.split(separator: ",").map { unquoteYAML(String($0)) }.filter { !$0.isEmpty }
                            config.dnsServers = items
                        }
                    default:
                        break
                    }
                }
            }
        }

        return config
    }

    public static func buildStartArguments(for config: ColimaProfileConfig) -> [String] {
        var args: [String] = [
            "start",
            "--profile", config.profileName,
            "--runtime", "docker",
            "--cpu", String(max(1, config.cpu)),
            "--memory", formatMemoryGiB(config.memoryGiB),
            "--disk", String(max(10, config.diskGiB)),
            "--arch", config.arch.rawValue,
            "--vm-type", config.vmType.rawValue,
            "--mount-type", config.mountType.rawValue,
            "--activate=\(config.activateContext ? "true" : "false")",
            "--save-config"
        ]

        if config.vmType == .vz && config.arch == .aarch64 && config.rosetta {
            args.append("--vz-rosetta")
        }
        if config.mountInotify {
            args.append("--mount-inotify")
        }
        if config.networkAddress {
            args.append("--network-address")
        }
        for dns in config.dnsServers {
            let trimmed = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                args.append(contentsOf: ["--dns", trimmed])
            }
        }
        return args
    }

    public static func validateProfileName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard let first = trimmed.first, first.isLetter || first.isNumber else { return nil }
        return trimmed
    }

    public static func mergeCLIPluginsExtraDir(
        in existingData: Data?,
        pluginDir: String
    ) throws -> (data: Data, changed: Bool) {
        var root: [String: Any] = [:]
        if let existingData, !existingData.isEmpty {
            let parsed = try JSONSerialization.jsonObject(with: existingData, options: [])
            guard let dict = parsed as? [String: Any] else {
                throw DockerError.invalidInput("Existing ~/.docker/config.json is not a JSON object.")
            }
            root = dict
        }

        var extraDirs = (root["cliPluginsExtraDirs"] as? [String]) ?? []
        if extraDirs.contains(pluginDir) {
            return (existingData ?? Data(), false)
        }

        extraDirs.append(pluginDir)
        root["cliPluginsExtraDirs"] = extraDirs

        let updatedData = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var finalData = updatedData
        finalData.append(0x0A)
        return (finalData, true)
    }

    public static func hasCLIPluginDir(in configData: Data?, pluginDir: String) -> Bool {
        guard let configData, !configData.isEmpty,
              let dict = try? JSONSerialization.jsonObject(with: configData, options: []) as? [String: Any],
              let extraDirs = dict["cliPluginsExtraDirs"] as? [String] else {
            return false
        }
        return extraDirs.contains(pluginDir)
    }

    // MARK: - Helpers

    private static func formatMemoryGiB(_ value: Double) -> String {
        let clamped = max(1.0, value)
        if clamped.rounded() == clamped {
            return String(Int(clamped))
        }
        return String(format: "%.1f", clamped)
    }

    private static func stripYAMLComment(_ line: String) -> String {
        var inSingle = false
        var inDouble = false
        var result = ""
        for ch in line {
            if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == "\"" && !inSingle { inDouble.toggle() }
            else if ch == "#" && !inSingle && !inDouble { break }
            result.append(ch)
        }
        return result
    }

    private static func splitYAMLKeyValue(_ trimmed: String) -> (String, String)? {
        guard let colonIdx = trimmed.firstIndex(of: ":") else { return nil }
        let key = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        let val = String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return (key, val)
    }

    private static func unquoteYAML(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'")), t.count >= 2 {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    private static func parseYAMLBool(_ raw: String) -> Bool? {
        switch unquoteYAML(raw).lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        default: return nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
