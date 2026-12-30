import Foundation

/// The only Varlock data allowed in Assistant tool results. Never serialize
/// raw CLI output, validation messages, values, or the full list of keys.
public struct VarlockDiagnosis: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case passed, invalid, unavailable, unchecked
        case missingSchema = "missing_schema"
        case missingCLI = "missing_cli"
    }
    public enum Reason: String, Codable, Sendable {
        case missing, number, boolean, integer, string, url, invalid
    }
    public struct Issue: Codable, Equatable, Sendable {
        public let name: String
        public let reason: Reason
    }
    public let status: Status
    public let issues: [Issue]
    public let source: Source
    public enum Source: String, Codable, Sendable {
        case validation, startup, detection
    }

    private static func issue(_ key: String, _ reason: Reason) -> Issue? {
        guard key.utf8.count <= 128, key.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*/#) != nil else { return nil }
        return Issue(name: key, reason: reason)
    }

    public static func validation(_ report: Varlock.Report) -> Self {
        let issues = report.invalid.sorted().compactMap { issue($0, report.reasons[$0] ?? .invalid) }
        return Self(status: report.valid ? .passed : report.invalid.isEmpty ? .unavailable : .invalid,
                    issues: Array(issues.prefix(32)), source: .validation)
    }

    public static func snapshot(_ integration: Varlock, state: ProcessState) -> Self {
        if integration.issue != nil {
            let status: Status = !integration.hasSchema ? .missingSchema : integration.executable == nil ? .missingCLI : .unavailable
            return Self(status: status, issues: [], source: .detection)
        }
        if case .failed(let message) = state, message.hasPrefix("Varlock validation failed\n") {
            let issues = message.components(separatedBy: "\n").dropFirst().prefix(32).compactMap { line -> Issue? in
                let parts = line.components(separatedBy: " — ")
                guard parts.count == 2, let reason = Reason.allCases.first(where: { $0.label == parts[1] }) else { return nil }
                return issue(parts[0], reason)
            }
            return Self(status: .invalid, issues: issues, source: .startup)
        }
        return Self(status: .unchecked, issues: [], source: .detection)
    }
}

extension VarlockDiagnosis.Reason: CaseIterable {
    public var label: String {
        switch self {
        case .missing: return "Required value missing"
        case .url: return "Expected a valid URL"
        case .invalid: return "Invalid value"
        default: return "Expected " + rawValue
        }
    }

    static func classify(_ message: String) -> Self {
        if message.contains("Value is required") { return .missing }
        if message.contains("Invalid URL") { return .url }
        if message.contains("Unable to coerce") {
            for type in [Self.number, .boolean, .integer, .string] where message.hasSuffix(" to " + type.rawValue) {
                return type
            }
        }
        return .invalid
    }
}
