import Foundation

public enum AssistantLogExcerpt {
    private static let maxLines = 40
    private static let maxBytes = 8 * 1024

    public static func fits(_ text: String) -> Bool {
        text.utf8.count <= maxBytes && text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count <= maxLines
    }

    public static func make(from entries: [LogEntry], siteID: String) -> String {
        var lines: [String] = []
        var bytes = 0
        for entry in entries.reversed() where entry.source == siteID {
            let segments = entry.message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for segment in segments.reversed() {
                guard lines.count < maxLines, bytes < maxBytes else { return lines.reversed().joined(separator: "\n") }
                let separatorBytes = lines.isEmpty ? 0 : 1
                let prefix = "[\(entry.stream.rawValue)] "
                let budget = maxBytes - bytes - separatorBytes - prefix.utf8.count
                guard budget > 0 else { return lines.reversed().joined(separator: "\n") }
                var tail = segment.utf8.suffix(budget)
                // Start on a Unicode scalar boundary when truncating a long line.
                while let first = tail.first, first & 0xC0 == 0x80 { tail = tail.dropFirst() }
                let line = prefix + String(decoding: tail, as: UTF8.self)
                lines.append(line)
                bytes += separatorBytes + line.utf8.count
                if tail.count < segment.utf8.count { return lines.reversed().joined(separator: "\n") }
            }
        }
        return lines.reversed().joined(separator: "\n")
    }
}
