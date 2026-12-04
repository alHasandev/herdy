import Foundation

public struct DecisionModelClient {
    private let url: URL
    private let model: String
    private let apiKey: String?
    private let allowsKeyless: Bool

    public init(systemOneBaseURL: String, model: String, apiKey: String?) throws {
        let endpoint = try AssistantEndpoint(systemOneBaseURL)
        let base = endpoint.baseURL
        let url: URL
        if base.path.hasSuffix("/v1/systemone") {
            url = base
        } else if base.lastPathComponent == "v1" {
            url = base.appendingPathComponent("systemone")
        } else {
            url = base.appendingPathComponent("v1").appendingPathComponent("systemone")
        }
        try self.init(url: url, model: model, apiKey: apiKey, allowsKeyless: endpoint.isLoopback)
    }

    public init(cloudflareAccountID: String, model: String, apiKey: String?) throws {
        let account = cloudflareAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard account.utf8.count == 32, account.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }) else {
            throw ConfigurationError.invalidAccount
        }
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 3, components[0] == "@cf", components[1] == "cloudflare",
              !components[2].isEmpty, components[2].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw ConfigurationError.invalidCloudflareModel
        }
        let base = URL(string: "https://api.cloudflare.com/client/v4/accounts")!
        let url = components.reduce(base.appendingPathComponent(account).appendingPathComponent("ai/run")) {
            $0.appendingPathComponent(String($1))
        }
        try self.init(url: url, model: String(components[2]), apiKey: apiKey, allowsKeyless: false)
    }

    private init(url: URL, model: String, apiKey: String?, allowsKeyless: Bool) throws {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw AssistantError.missingModel }
        if let apiKey, apiKey.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            throw AssistantError.invalidKey
        }
        self.url = url
        self.model = model
        self.apiKey = apiKey
        self.allowsKeyless = allowsKeyless
    }

    public func testConnection() async throws {
        _ = try await choose(
            state: "A red apple.",
            instructions: "Choose the color described in the state.",
            options: ["red": "The color red", "blue": "The color blue"]
        )
    }

    public func choose(state: String, instructions: String, options: [String: String]) async throws -> Choice {
        let request = try makeRequest(state: state, instructions: instructions, options: options)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: AssistantRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw AssistantError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw AssistantError.httpStatus(http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 256 * 1024 else { throw AssistantError.responseTooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try Self.decodeChoice(data, options: options)
    }

    func makeRequest(state: String, instructions: String, options: [String: String]) throws -> URLRequest {
        struct Question: Encodable {
            let type = "choice"
            let instructions: String
            let criteria: [String: String]
        }
        struct Body: Encodable {
            let model: String
            let state: String
            let questions: [String: Question]
        }

        guard allowsKeyless || apiKey?.isEmpty == false else { throw AssistantError.missingKey }
        guard options.count >= 2 else { throw AssistantError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let question = Question(instructions: instructions, criteria: options)
        request.httpBody = try JSONEncoder().encode(Body(model: model, state: state, questions: ["selection": question]))
        return request
    }

    public struct Choice: Decodable, Sendable {
        public let choice: String
        public let probabilities: [String: Double]
    }

    static func decodeChoice(_ data: Data, options: [String: String]) throws -> Choice {
        struct Answers: Decodable {
            let answers: [String: Choice]
        }
        struct Response: Decodable {
            let answers: [String: Choice]?
            let success: Bool?
            let result: Answers?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.success != false,
              let answer = (response.answers ?? response.result?.answers)?["selection"],
              let selected = answer.probabilities[answer.choice],
              Set(answer.probabilities.keys) == Set(options.keys),
              answer.probabilities.values.allSatisfy({ (0...1).contains($0) }),
              selected == answer.probabilities.values.max(),
              abs(answer.probabilities.values.reduce(0, +) - 1) <= 0.02 else {
            throw AssistantError.invalidResponse
        }
        return answer
    }

    private enum ConfigurationError: LocalizedError {
        case invalidAccount, invalidCloudflareModel

        var errorDescription: String? {
            switch self {
            case .invalidAccount: return "Enter the 32-character Cloudflare Account ID."
            case .invalidCloudflareModel: return "Enter a Workers AI model ID, such as @cf/cloudflare/clef-flash."
            }
        }
    }
}
