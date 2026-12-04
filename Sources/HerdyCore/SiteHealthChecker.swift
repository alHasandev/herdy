import Foundation

public enum SiteHealthStatus: Equatable, Sendable {
    case pending
    case healthy
    case unhealthy(String)
    case unavailable(String)

    public var label: String {
        switch self {
        case .pending: return "Health check pending"
        case .healthy: return "Healthy"
        case .unhealthy(let reason): return "Unhealthy: \(reason)"
        case .unavailable(let reason): return reason
        }
    }
}

public enum SiteHealthChecker {
    public static func isValidRoute(_ route: String) -> Bool {
        route.isEmpty || (route.hasPrefix("/") && !route.hasPrefix("//")
            && !route.contains("#") && !route.contains("\\")
            && !route.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) })
    }

    public static func url(for site: DetectedSite, httpPort: Int, httpsPort: Int) -> URL? {
        let route = site.healthRoute ?? "/up"
        guard !route.isEmpty, isValidRoute(route) else { return nil }
        return URL(string: site.urlString(httpPort: httpPort, httpsPort: httpsPort) + route)
    }

    public static func status(for statusCode: Int, explicitlyConfigured: Bool) -> SiteHealthStatus {
        if (200..<300).contains(statusCode) { return .healthy }
        if !explicitlyConfigured && (statusCode == 404 || statusCode == 410) {
            return .unavailable("No health route at /up")
        }
        return .unhealthy("HTTP \(statusCode)")
    }

    public static func check(site: DetectedSite, httpPort: Int, httpsPort: Int) async -> SiteHealthStatus {
        guard let url = url(for: site, httpPort: httpPort, httpsPort: httpsPort) else {
            return site.healthRoute == "" ? .unavailable("Health checks disabled") : .unhealthy("Invalid health route")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: HealthResponseDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let explicitlyConfigured = site.healthRoute != nil
        let primary = await probe(url, using: session, explicitlyConfigured: explicitlyConfigured)
        guard !explicitlyConfigured, case .unavailable = primary, !Task.isCancelled,
              let root = URL(string: "/", relativeTo: url)?.absoluteURL else { return primary }

        let fallback = await probe(root, using: session, explicitlyConfigured: false)
        if case .unavailable = fallback {
            return .unavailable("No health route at /up or /")
        }
        return fallback
    }

    private static func probe(_ url: URL, using session: URLSession, explicitlyConfigured: Bool) async -> SiteHealthStatus {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            // Only the HTTP response is needed; do not buffer a health endpoint's body.
            let (_, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .unhealthy("Invalid HTTP response") }
            return status(for: http.statusCode, explicitlyConfigured: explicitlyConfigured)
        } catch {
            return .unhealthy(error.localizedDescription)
        }
    }
}

private final class HealthResponseDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // A login page or another redirect must not turn a failed health route green.
        completionHandler(nil)
    }
}
