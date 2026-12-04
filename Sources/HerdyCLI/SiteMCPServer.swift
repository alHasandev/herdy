import Foundation
import HerdyCore
import MCP

enum SiteMCPServer {
    static func run(paths: HerdyPaths) async throws {
        let server = Server(name: "Herdy", version: "1.0.0", capabilities: .init(tools: .init()))
        let tools = try SiteReadTool.allCases.map { tool in
            Tool(
                name: tool.rawValue, description: tool.description,
                inputSchema: try schema(tool.inputSchema),
                annotations: .init(readOnlyHint: true, openWorldHint: tool == .diagnoseSite),
                outputSchema: try schema(tool.outputSchema)
            )
        }
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: tools)
        }
        await server.withMethodHandler(CallTool.self) { request in
            guard let tool = SiteReadTool(rawValue: request.name) else {
                return failure("Unknown Herdy tool.")
            }
            let arguments = request.arguments ?? [:]
            let siteID = arguments["site_id"]?.stringValue
            guard tool.accepts(argumentNames: Set(arguments.keys), siteID: siteID) else {
                return failure("Invalid arguments for \(tool.rawValue).")
            }
            let config: HerdyConfig
            do {
                config = try ConfigStore(paths: paths).load(createIfMissing: false)
            } catch {
                return failure("Could not load Herdy site configuration.")
            }
            let phps = PHPManager(paths: paths).discoverInstallations()
            let sites = ProjectDetector.scanAllSites(config: config, installedPHPs: phps)
            let service = SiteDiagnosisService(paths: paths)
            switch tool {
            case .listSites:
                return try result(service.inventory(sites))
            case .diagnoseSite:
                guard let site = sites.first(where: { $0.id == siteID }) else {
                    return failure("Site ID is unknown. Call list_sites to find registered sites.")
                }
                let diagnosis = await service.diagnose(site, httpPort: config.httpPort, httpsPort: config.httpsPort)
                try Task.checkCancellation()
                return try result(diagnosis)
            }
        }
        try await server.start(transport: HerdyMCPTransport())
        await server.waitUntilCompleted()
    }

    private static func schema(_ object: [String: Any]) throws -> Value {
        try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func result<T: Codable>(_ output: T) throws -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(output), as: UTF8.self)
        return try .init(content: [.text(text: text, annotations: nil, _meta: nil)], structuredContent: output)
    }

    private static func failure(_ message: String) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }
}
