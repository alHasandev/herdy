import Foundation
import Logging
import MCP

actor HerdyMCPTransport: Transport {
    private let stdio: StdioTransport
    nonisolated let logger: Logger

    init() {
        let stdio = StdioTransport()
        self.stdio = stdio
        logger = stdio.logger
    }

    func connect() async throws { try await stdio.connect() }
    func disconnect() async { await stdio.disconnect() }
    func send(_ data: Data) async throws { try await stdio.send(data) }

    func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    for try await data in await stdio.receive() {
                        continuation.yield(Self.compatibleRequest(data))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    private static func compatibleRequest(_ data: Data) -> Data {
        // Swift MCP SDK 0.12 decodes experimental capabilities as strings. Codex
        // advertises objects there. Herdy uses none of those optional capabilities.
        guard var request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              request["method"] as? String == "initialize",
              var parameters = request["params"] as? [String: Any],
              var capabilities = parameters["capabilities"] as? [String: Any],
              let experimental = capabilities["experimental"] as? [String: Any],
              experimental.values.contains(where: { !($0 is String) }) else { return data }
        capabilities.removeValue(forKey: "experimental")
        parameters["capabilities"] = capabilities
        request["params"] = parameters
        return (try? JSONSerialization.data(withJSONObject: request)) ?? data
    }
}
