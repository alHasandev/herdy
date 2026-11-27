import Foundation

public final class LogFileWatcher {
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var watchedPath: String?
    private var lastOffset: UInt64 = 0
    private let lock = NSLock()

    public init() {}

    deinit {
        stopWatching()
    }

    public static func discoverLogFiles(
        sites: [DetectedSite],
        paths: HerdyPaths = HerdyPaths()
    ) -> [DiscoveredLogFile] {
        let fm = FileManager.default
        var results: [DiscoveredLogFile] = []
        var seen = Set<String>()

        func appendIfExists(path: String, name: String, sourceLabel: String) {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard seen.insert(std).inserted else { return }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std, isDirectory: &isDir), !isDir.boolValue else { return }
            let attrs = try? fm.attributesOfItem(atPath: std)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            results.append(DiscoveredLogFile(name: name, sourceLabel: sourceLabel, path: std, sizeBytes: size))
        }

        for site in sites {
            let laravelLogsDir = (site.path as NSString).appendingPathComponent("storage/logs")
            if let files = try? fm.contentsOfDirectory(atPath: laravelLogsDir) {
                for file in files.sorted().reversed() where file.hasSuffix(".log") {
                    let fullPath = (laravelLogsDir as NSString).appendingPathComponent(file)
                    appendIfExists(path: fullPath, name: file, sourceLabel: site.name)
                }
            }

            for customRel in site.logFiles {
                let resolved = customRel.hasPrefix("/")
                    ? customRel
                    : (site.path as NSString).appendingPathComponent(customRel)
                let filename = (resolved as NSString).lastPathComponent
                appendIfExists(path: resolved, name: filename, sourceLabel: site.name)
            }
        }

        if let herdyLogs = try? fm.contentsOfDirectory(atPath: paths.logsDir.path) {
            for file in herdyLogs.sorted() where file.hasSuffix(".log") {
                let fullPath = paths.logsDir.appendingPathComponent(file).path
                appendIfExists(path: fullPath, name: file, sourceLabel: "herdy")
            }
        }

        return results
    }

    public static func readTailText(path: String, maxBytes: Int = 262_144) -> (text: String, fileSize: UInt64) {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return ("", 0)
        }
        defer { try? handle.close() }

        let endOffset = (try? handle.seekToEnd()) ?? 0
        let startOffset = endOffset > UInt64(maxBytes) ? endOffset - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: startOffset)
        let data = handle.readDataToEndOfFile()
        var text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)

        // If we sliced mid-line, drop the partial first line
        if startOffset > 0, let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        }
        return (text, endOffset)
    }

    private static let monologRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"^\[(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:[+-]\d{2}:?\d{2}|Z)?)\]\s+(?:[A-Za-z0-9_-]+\.)?([A-Za-z]+):\s*(.*)$"#
        )
    }()

    public static func parseLogText(
        _ text: String,
        source: String,
        filePath: String? = nil
    ) -> [ParsedLogEntry] {
        let lines = text.components(separatedBy: .newlines)
        var entries: [ParsedLogEntry] = []

        var currentTimestamp: String?
        var currentLevel: LogSeverity = .raw
        var currentSummary: String?
        var detailLines: [String] = []

        func flushCurrent() {
            guard let summary = currentSummary else { return }
            let details = detailLines.isEmpty ? nil : detailLines.joined(separator: "\n")
            entries.append(
                ParsedLogEntry(
                    timestamp: currentTimestamp,
                    source: source,
                    level: currentLevel,
                    summary: summary,
                    details: details,
                    filePath: filePath
                )
            )
            currentTimestamp = nil
            currentLevel = .raw
            currentSummary = nil
            detailLines.removeAll()
        }

        for rawLine in lines {
            if rawLine.isEmpty && currentSummary == nil {
                continue
            }

            if let regex = monologRegex {
                let nsRange = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
                if let match = regex.firstMatch(in: rawLine, range: nsRange),
                   let tsRange = Range(match.range(at: 1), in: rawLine),
                   let lvlRange = Range(match.range(at: 2), in: rawLine),
                   let msgRange = Range(match.range(at: 3), in: rawLine) {
                    flushCurrent()
                    currentTimestamp = String(rawLine[tsRange])
                    currentLevel = mapSeverity(String(rawLine[lvlRange]))
                    currentSummary = String(rawLine[msgRange])
                    continue
                }
            }

            // Stack trace or continuation line attached to an existing Monolog entry
            if currentSummary != nil && isContinuationLine(rawLine) {
                detailLines.append(rawLine)
                continue
            }

            flushCurrent()

            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            entries.append(
                ParsedLogEntry(
                    timestamp: nil,
                    source: source,
                    level: inferSeverity(from: trimmed),
                    summary: trimmed,
                    details: nil,
                    filePath: filePath
                )
            )
        }

        flushCurrent()
        return entries
    }

    public static func truncateFile(at path: String) throws {
        let handle = try FileHandle(forWritingAtPath: path) ?? {
            FileManager.default.createFile(atPath: path, contents: Data())
            return try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        }()
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
    }

    public func watchFile(
        path: String,
        source: String,
        onEntries: @escaping ([ParsedLogEntry], Bool) -> Void
    ) {
        stopWatching()

        let (initialText, offset) = Self.readTailText(path: path)
        let initialEntries = Self.parseLogText(initialText, source: source, filePath: path)
        onEntries(initialEntries, true)

        lock.lock()
        watchedPath = path
        lastOffset = offset
        lock.unlock()

        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }

        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: DispatchQueue.global(qos: .utility)
        )

        watcher.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = watcher.data
            if flags.contains(.delete) || flags.contains(.rename) {
                let (text, newOffset) = Self.readTailText(path: path)
                self.lock.lock()
                self.lastOffset = newOffset
                self.lock.unlock()
                let parsed = Self.parseLogText(text, source: source, filePath: path)
                onEntries(parsed, true)
                return
            }

            self.readAppendedBytes(path: path, source: source, onEntries: onEntries)
        }

        watcher.setCancelHandler {
            close(fd)
        }

        lock.lock()
        self.fileWatcher = watcher
        lock.unlock()

        watcher.resume()
    }

    public func stopWatching() {
        lock.lock()
        let current = fileWatcher
        fileWatcher = nil
        watchedPath = nil
        lastOffset = 0
        lock.unlock()

        current?.cancel()
    }

    private func readAppendedBytes(
        path: String,
        source: String,
        onEntries: @escaping ([ParsedLogEntry], Bool) -> Void
    ) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }

        let endOffset = (try? handle.seekToEnd()) ?? 0
        lock.lock()
        let previous = lastOffset
        lock.unlock()

        if endOffset < previous {
            // File was truncated
            let (text, newOffset) = Self.readTailText(path: path)
            lock.lock()
            lastOffset = newOffset
            lock.unlock()
            onEntries(Self.parseLogText(text, source: source, filePath: path), true)
            return
        }

        guard endOffset > previous else { return }
        try? handle.seek(toOffset: previous)
        let delta = handle.readDataToEndOfFile()
        lock.lock()
        lastOffset = endOffset
        lock.unlock()

        let text = String(data: delta, encoding: .utf8) ?? String(decoding: delta, as: UTF8.self)
        let entries = Self.parseLogText(text, source: source, filePath: path)
        if !entries.isEmpty {
            onEntries(entries, false)
        }
    }

    private static func isContinuationLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ||
            trimmed.hasPrefix("#") ||
            trimmed.hasPrefix("[stacktrace]") ||
            trimmed.hasPrefix("\"} ") ||
            trimmed == "\"}" ||
            line.hasPrefix(" ") ||
            line.hasPrefix("\t")
    }

    private static func mapSeverity(_ raw: String) -> LogSeverity {
        switch raw.lowercased() {
        case "debug": return .debug
        case "info", "notice": return .info
        case "warning", "warn": return .warning
        case "error", "err": return .error
        case "critical", "alert", "emergency": return .critical
        default: return .raw
        }
    }

    private static func inferSeverity(from line: String) -> LogSeverity {
        let upper = line.uppercased()
        if upper.contains("CRITICAL") || upper.contains("FATAL") || upper.contains("EMERGENCY") {
            return .critical
        }
        if upper.contains("ERROR") || upper.contains("EXCEPTION") {
            return .error
        }
        if upper.contains("WARN") {
            return .warning
        }
        if upper.contains("INFO") {
            return .info
        }
        if upper.contains("DEBUG") {
            return .debug
        }
        return .raw
    }
}
