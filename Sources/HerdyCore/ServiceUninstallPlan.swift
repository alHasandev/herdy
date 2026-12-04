import Foundation

public enum ServiceUninstallMethod: Equatable, Sendable {
    case homebrew(formula: String, executable: String)
    case removeBinary(path: String)
    case removeStandaloneReverb
}

public struct ServiceUninstallPlan: Equatable, Sendable {
    public let type: ManagedServiceType
    public let binary: ServiceBinaryVersion?
    public let method: ServiceUninstallMethod

    public var label: String {
        if type == .reverb { return "Standalone Laravel Reverb" }
        return "\(type.displayName) (\(binary?.version ?? "default"))"
    }

    public var commandPreview: String {
        switch method {
        case .homebrew(let formula, let executable): return "\(executable) uninstall \(formula)"
        case .removeBinary(let path): return "Remove binary: \(path)"
        case .removeStandaloneReverb: return "Remove Herdy's standalone Reverb runtime"
        }
    }

    public func affects(_ instance: ManagedServiceInstance) -> Bool {
        guard instance.type == type else { return false }
        if type == .reverb {
            return (instance.reverbMode ?? (instance.linkedSiteID == nil ? "standalone" : "project")) == "standalone"
        }
        // Stop every instance of this type: unpinned instances can use the selected binary.
        return true
    }
}

extension ServiceCatalog {
    public static func uninstallPlan(
        for type: ManagedServiceType,
        binary: ServiceBinaryVersion? = nil,
        paths: HerdyPaths = HerdyPaths()
    ) -> ServiceUninstallPlan? {
        guard !type.isRemote else { return nil }
        if type == .reverb {
            guard FileManager.default.fileExists(atPath: paths.reverbRuntimeDir.appendingPathComponent("artisan").path) else {
                return nil
            }
            return ServiceUninstallPlan(type: type, binary: nil, method: .removeStandaloneReverb)
        }
        guard let binary else { return nil }
        let binaryName: String
        let formulaBase: String
        switch type {
        case .mysql: (binaryName, formulaBase) = ("mysqld", "mysql")
        case .postgresql: (binaryName, formulaBase) = ("postgres", "postgresql")
        case .redis: (binaryName, formulaBase) = ("redis-server", "redis")
        case .centrifugo: (binaryName, formulaBase) = ("centrifugo", "centrifugo")
        case .meilisearch: (binaryName, formulaBase) = ("meilisearch", "meilisearch")
        case .typesense: (binaryName, formulaBase) = ("typesense-server", "typesense-server")
        case .minio: (binaryName, formulaBase) = ("minio", "minio")
        case .rustfs: (binaryName, formulaBase) = ("rustfs", "rustfs")
        case .reverb, .remoteS3: return nil
        }

        let url = URL(fileURLWithPath: binary.executablePath).standardizedFileURL
        guard binary.executablePath.hasPrefix("/"), url.lastPathComponent == binaryName else { return nil }
        if url.path == paths.binDir.appendingPathComponent(binaryName).standardizedFileURL.path {
            return ServiceUninstallPlan(type: type, binary: binary, method: .removeBinary(path: url.path))
        }

        // Infer the actual installed formula, including versions, rather than the install default.
        for candidate in [url.resolvingSymlinksInPath().path, url.path] {
            for prefix in ["/opt/homebrew/opt/", "/usr/local/opt/", "/opt/homebrew/Cellar/", "/usr/local/Cellar/"] {
                guard candidate.hasPrefix(prefix),
                      let formula = candidate.dropFirst(prefix.count).split(separator: "/").first.map(String.init) else { continue }
                let suffix = formula.dropFirst((formulaBase + "@").count)
                let isVersioned = formula.hasPrefix(formulaBase + "@") && !suffix.isEmpty
                    && suffix.allSatisfy { $0.isNumber || $0 == "." }
                if formula == formulaBase || isVersioned {
                    let brew = prefix.hasPrefix("/opt/homebrew/") ? "/opt/homebrew/bin/brew" : "/usr/local/bin/brew"
                    return ServiceUninstallPlan(type: type, binary: binary, method: .homebrew(formula: formula, executable: brew))
                }
            }
        }
        return nil
    }
}
