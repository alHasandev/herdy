import CryptoKit
import Foundation

public struct RemoteStorageProbeResult: Equatable, Sendable {
    public let reachable: Bool
    public let authenticated: Bool
    public let statusCode: Int?
    public let summary: String
    public let targetURL: String

    public init(
        reachable: Bool,
        authenticated: Bool,
        statusCode: Int?,
        summary: String,
        targetURL: String
    ) {
        self.reachable = reachable
        self.authenticated = authenticated
        self.statusCode = statusCode
        self.summary = summary
        self.targetURL = targetURL
    }
}

public enum RemoteStorageError: LocalizedError, Equatable {
    case invalidEndpoint(String)
    case missingEndpoint(RemoteStorageProvider)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let raw):
            return "Invalid storage endpoint URL: '\(raw)'."
        case .missingEndpoint(let provider):
            return "Endpoint URL is required for \(provider.displayName)."
        }
    }
}

public enum RemoteStorageClient {
    private static let emptyPayloadHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    public static func normalizeEndpoint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let lower = trimmed.lowercased()
        let withScheme: String
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            withScheme = trimmed
        } else {
            withScheme = "https://\(trimmed)"
        }

        var stripped = withScheme
        while stripped.count > 8 && stripped.hasSuffix("/") {
            stripped.removeLast()
        }
        return stripped
    }

    public static func buildProbeURL(for instance: ManagedServiceInstance) throws -> (url: URL, method: String) {
        let provider = instance.remoteStorageProvider
        let endpoint = normalizeEndpoint(instance.remoteEndpoint)
        let region = instance.remoteRegion
        let bucket = instance.remoteBucket
        let usePathStyle = instance.usesPathStyleEndpoint

        if endpoint.isEmpty && provider.requiresCustomEndpoint {
            throw RemoteStorageError.missingEndpoint(provider)
        }

        let baseURLString = endpoint.isEmpty ? "https://s3.\(region).amazonaws.com" : endpoint
        guard var components = URLComponents(string: baseURLString),
              let host = components.host,
              !host.isEmpty else {
            throw RemoteStorageError.invalidEndpoint(baseURLString)
        }

        if bucket.isEmpty {
            if components.path.isEmpty {
                components.path = "/"
            }
            guard let url = components.url else {
                throw RemoteStorageError.invalidEndpoint(baseURLString)
            }
            return (url, "GET")
        }

        let hasSubpath = !components.path.isEmpty && components.path != "/"
        if usePathStyle || hasSubpath {
            var basePath = components.path
            while basePath.hasSuffix("/") {
                basePath.removeLast()
            }
            components.path = "\(basePath)/\(bucket)"
        } else {
            if !host.lowercased().hasPrefix("\(bucket.lowercased()).") {
                components.host = "\(bucket).\(host)"
            }
            components.path = "/"
        }

        guard let url = components.url else {
            throw RemoteStorageError.invalidEndpoint(baseURLString)
        }
        return (url, "HEAD")
    }

    public static func buildSignedRequest(for instance: ManagedServiceInstance, now: Date = Date()) throws -> URLRequest {
        let (url, method) = try buildProbeURL(for: instance)
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = method

        let accessKey = (instance.settings["accessKey"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = (instance.settings["secretKey"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !accessKey.isEmpty, !secretKey.isEmpty else {
            return request
        }

        let amzDate = formatAMZDate(now)
        let dateStamp = String(amzDate.prefix(8))
        let hostHeader = formatHostHeader(for: url)
        let canonicalURI = canonicalURIPath(for: url)
        let canonicalQuery = canonicalQueryString(for: url)
        let canonicalHeaders = "host:\(hostHeader)\nx-amz-content-sha256:\(emptyPayloadHash)\nx-amz-date:\(amzDate)\n"
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"

        let canonicalRequest = [
            method,
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            emptyPayloadHash
        ].joined(separator: "\n")

        let region = instance.remoteRegion.isEmpty ? "us-east-1" : instance.remoteRegion
        let credentialScope = "\(dateStamp)/\(region)/s3/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            sha256Hex(canonicalRequest)
        ].joined(separator: "\n")

        let kDate = hmacSHA256(key: Data("AWS4\(secretKey)".utf8), data: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, data: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, data: Data("s3".utf8))
        let kSigning = hmacSHA256(key: kService, data: Data("aws4_request".utf8))
        let signature = hexString(hmacSHA256(key: kSigning, data: Data(stringToSign.utf8)))

        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(emptyPayloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        return request
    }

    public static func interpretHTTPResponse(
        statusCode: Int,
        headers: [AnyHashable: Any],
        bucket: String,
        authenticatedRequest: Bool,
        targetURL: String
    ) -> RemoteStorageProbeResult {
        switch statusCode {
        case 200...299:
            let summary = bucket.isEmpty
                ? "Connected (HTTP \(statusCode))"
                : "Connected to bucket '\(bucket)' (HTTP \(statusCode))"
            return RemoteStorageProbeResult(
                reachable: true,
                authenticated: authenticatedRequest,
                statusCode: statusCode,
                summary: summary,
                targetURL: targetURL
            )

        case 301:
            let regionHeader = headers.first { key, _ in
                String(describing: key).lowercased() == "x-amz-bucket-region"
            }?.value as? String
            let summary: String
            if let actualRegion = regionHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !actualRegion.isEmpty {
                summary = "Region mismatch (HTTP 301 — bucket is in region '\(actualRegion)')"
            } else {
                summary = "Redirected (HTTP 301 — verify endpoint and region)"
            }
            return RemoteStorageProbeResult(
                reachable: true,
                authenticated: false,
                statusCode: statusCode,
                summary: summary,
                targetURL: targetURL
            )

        case 403:
            let summary = authenticatedRequest
                ? "Access denied (HTTP 403 — check Access Key, Secret Key, or bucket permissions)"
                : "Endpoint reachable (HTTP 403 — add Access Key & Secret Key to authenticate)"
            return RemoteStorageProbeResult(
                reachable: true,
                authenticated: false,
                statusCode: statusCode,
                summary: summary,
                targetURL: targetURL
            )

        case 404:
            let summary = bucket.isEmpty
                ? "Endpoint responded with HTTP 404 — verify endpoint URL"
                : "Endpoint reachable, but bucket '\(bucket)' was not found (HTTP 404)"
            return RemoteStorageProbeResult(
                reachable: true,
                authenticated: false,
                statusCode: statusCode,
                summary: summary,
                targetURL: targetURL
            )

        default:
            return RemoteStorageProbeResult(
                reachable: statusCode < 500,
                authenticated: false,
                statusCode: statusCode,
                summary: "Server responded with HTTP \(statusCode)",
                targetURL: targetURL
            )
        }
    }

    public static func testConnection(
        for instance: ManagedServiceInstance,
        session: URLSession = .shared
    ) async -> RemoteStorageProbeResult {
        let request: URLRequest
        do {
            request = try buildSignedRequest(for: instance)
        } catch {
            return RemoteStorageProbeResult(
                reachable: false,
                authenticated: false,
                statusCode: nil,
                summary: error.localizedDescription,
                targetURL: instance.remoteEndpoint
            )
        }

        let targetURL = request.url?.absoluteString ?? ""
        let isAuthenticated = request.value(forHTTPHeaderField: "Authorization") != nil

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return RemoteStorageProbeResult(
                    reachable: false,
                    authenticated: false,
                    statusCode: nil,
                    summary: "Unexpected non-HTTP response.",
                    targetURL: targetURL
                )
            }
            return interpretHTTPResponse(
                statusCode: http.statusCode,
                headers: http.allHeaderFields,
                bucket: instance.remoteBucket,
                authenticatedRequest: isAuthenticated,
                targetURL: targetURL
            )
        } catch {
            return RemoteStorageProbeResult(
                reachable: false,
                authenticated: false,
                statusCode: nil,
                summary: "Connection failed: \(error.localizedDescription)",
                targetURL: targetURL
            )
        }
    }

    private static func formatAMZDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private static func formatHostHeader(for url: URL) -> String {
        let host = url.host ?? ""
        if let port = url.port {
            let scheme = url.scheme?.lowercased()
            if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
                return host
            }
            return "\(host):\(port)"
        }
        return host
    }

    private static func canonicalURIPath(for url: URL) -> String {
        let rawPath = url.path
        if rawPath.isEmpty {
            return "/"
        }
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false)
        let encoded = segments.map { segment in
            awsPercentEncode(String(segment))
        }.joined(separator: "/")
        return encoded.hasPrefix("/") ? encoded : "/\(encoded)"
    }

    private static func canonicalQueryString(for url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty else {
            return ""
        }
        let pairs: [(String, String)] = items.map { item in
            (awsPercentEncode(item.name), awsPercentEncode(item.value ?? ""))
        }
        let sorted = pairs.sorted { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        let formatted: [String] = sorted.map { pair in
            "\(pair.0)=\(pair.1)"
        }
        return formatted.joined(separator: "&")
    }

    private static func awsPercentEncode(_ input: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return input.addingPercentEncoding(withAllowedCharacters: allowed) ?? input
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return hexString(Data(digest))
    }

    private static func hmacSHA256(key: Data, data: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let code = HMAC<SHA256>.authenticationCode(for: data, using: symmetricKey)
        return Data(code)
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
