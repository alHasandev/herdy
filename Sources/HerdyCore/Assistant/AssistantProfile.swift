import Foundation

public enum AssistantProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAI
    case anthropic

    public var id: Self { self }

    public var title: String {
        switch self {
        case .openAI: return "OpenAI Compatible"
        case .anthropic: return "Anthropic Compatible"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        }
    }

    var resourcePath: [String] {
        switch self {
        case .openAI: return ["chat", "completions"]
        case .anthropic: return ["messages"]
        }
    }
}

public struct AssistantProfile: Codable, Equatable, Sendable {
    public var baseURL: String
    public var model: String
    public var streaming: Bool
    public var siteActions: Bool

    public init(provider: AssistantProvider) {
        baseURL = provider.defaultBaseURL
        model = ""
        streaming = true
        siteActions = true
    }
}

public struct AssistantEndpoint: Hashable, Sendable {
    public let baseURL: URL
    public let host: String
    public let isLoopback: Bool

    public init(_ address: String) throws {
        guard var url = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true else {
            throw AssistantError.invalidEndpoint
        }
        let host = rawHost == "[::1]" ? "::1" : rawHost
        let loopback = ["localhost", "127.0.0.1", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && loopback) else {
            throw AssistantError.invalidEndpoint
        }
        url.scheme = scheme
        url.host = rawHost
        if (scheme == "https" && url.port == 443) || (scheme == "http" && url.port == 80) {
            url.port = nil
        }
        while url.percentEncodedPath.hasSuffix("/") { url.percentEncodedPath.removeLast() }
        guard let baseURL = url.url else { throw AssistantError.invalidEndpoint }
        self.baseURL = baseURL
        self.host = host
        isLoopback = loopback
    }

    public func requestURL(for provider: AssistantProvider) -> URL {
        provider.resourcePath.reduce(baseURL) { $0.appendingPathComponent($1) }
    }
}

public enum AssistantSiteAction: String, CaseIterable, Sendable {
    case start, stop, restart
    case refreshHealth = "refresh_health"

    public var title: String {
        switch self {
        case .start: return "Start Site"
        case .stop: return "Stop Site"
        case .restart: return "Restart Site"
        case .refreshHealth: return "Refresh Health Check"
        }
    }
}

public enum AssistantError: LocalizedError, Equatable {
    case invalidEndpoint, missingModel, missingKey, invalidKey
    case httpStatus(Int), incompatible, invalidResponse, invalidAction, responseTooLarge
    case invalidFlowchart

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Enter a valid HTTPS Base URL or an HTTP loopback URL."
        case .missingModel: return "Enter a model ID in AI Assistant settings."
        case .missingKey: return "Add an API key for this Base URL in AI Assistant settings."
        case .invalidKey: return "Enter an API key on a single line."
        case .httpStatus(401), .httpStatus(403): return "Provider rejected authentication. Check the API key and model access."
        case .httpStatus(404): return "Endpoint or model was not found. Check the Base URL and model ID."
        case .httpStatus(429): return "Provider rate limit or quota reached. Check your account and try again."
        case .httpStatus(let status): return "Provider returned HTTP \(status)."
        case .incompatible: return "Provider rejected the request. Check the model ID or turn off streaming or site tools for this profile."
        case .invalidResponse: return "Provider returned an incomplete or unsupported response."
        case .invalidAction: return "Provider returned an invalid site action. No action was run."
        case .responseTooLarge: return "Provider response exceeded the size limit."
        case .invalidFlowchart: return "The assistant returned an invalid flowchart. Try again or describe the steps in more detail."
        }
    }
}
