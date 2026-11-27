import Foundation

public enum RedisCacheQueueAnalyzer {
    // MARK: - Namespace Tree Builder (Navicat Redis Tree View)

    public static func buildNamespaceTree(
        keys: [RedisKeySummary],
        delimiter: String = ":"
    ) -> [RedisNamespaceNode] {
        final class MutableNode {
            let id: String
            let name: String
            let fullPrefix: String
            var children: [String: MutableNode] = [:]
            var directKeys: [RedisKeySummary] = []

            init(id: String, name: String, fullPrefix: String) {
                self.id = id
                self.name = name
                self.fullPrefix = fullPrefix
            }

            func freeze() -> RedisNamespaceNode {
                let frozenChildren = children.values
                    .map { $0.freeze() }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                let sortedKeys = directKeys.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
                let total = sortedKeys.count + frozenChildren.reduce(0) { $0 + $1.totalKeyCount }
                return RedisNamespaceNode(
                    id: id,
                    name: name,
                    fullPrefix: fullPrefix,
                    children: frozenChildren,
                    keys: sortedKeys,
                    totalKeyCount: total
                )
            }
        }

        let root = MutableNode(id: "__root__", name: "", fullPrefix: "")

        for summary in keys {
            let segments = summary.key.components(separatedBy: delimiter)
            if segments.count <= 1 {
                root.directKeys.append(summary)
                continue
            }

            var cursor = root
            var builtPrefix = ""
            for idx in 0..<(segments.count - 1) {
                let seg = segments[idx]
                builtPrefix = builtPrefix.isEmpty ? seg : "\(builtPrefix)\(delimiter)\(seg)"
                if let existing = cursor.children[seg] {
                    cursor = existing
                } else {
                    let child = MutableNode(id: "ns:\(builtPrefix)", name: seg, fullPrefix: builtPrefix)
                    cursor.children[seg] = child
                    cursor = child
                }
            }
            cursor.directKeys.append(summary)
        }

        let frozen = root.freeze()
        var topNodes = frozen.children
        if !frozen.keys.isEmpty {
            topNodes.append(RedisNamespaceNode(
                id: "__ungrouped__",
                name: "(root keys)",
                fullPrefix: "",
                children: [],
                keys: frozen.keys,
                totalKeyCount: frozen.keys.count
            ))
        }
        return topNodes
    }

    // MARK: - Cache Grouping & Payload Formatting

    public static func analyzeCacheGroups(keys: [RedisKeySummary]) -> [RedisCacheGroup] {
        var grouped: [String: [RedisKeySummary]] = [:]
        for item in keys {
            let prefix: String
            if let firstColon = item.key.firstIndex(of: ":") {
                prefix = String(item.key[..<firstColon])
            } else {
                prefix = "(global)"
            }
            grouped[prefix, default: []].append(item)
        }

        return grouped.map { prefix, items in
            let sorted = items.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            let size = sorted.reduce(Int64(0)) { $0 + max(0, $1.sizeOrLength) }
            return RedisCacheGroup(prefix: prefix, keyCount: sorted.count, totalSizeBytes: size, keys: sorted)
        }.sorted {
            if $0.keyCount != $1.keyCount { return $0.keyCount > $1.keyCount }
            return $0.prefix.localizedCaseInsensitiveCompare($1.prefix) == .orderedAscending
        }
    }

    public static func isLikelyCacheKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        return lower.contains("cache") ||
            lower.contains("illuminate:cache") ||
            lower.contains("session") ||
            lower.contains("throttle") ||
            lower.contains("tag:")
    }

    public static func formatReadablePayload(_ raw: String) -> (formatLabel: String, formatted: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let prettyData = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let pretty = String(data: prettyData, encoding: .utf8) {
                return ("JSON", pretty)
            }
        }

        if let phpDecoded = decodeSimplePHPSerializedPreview(trimmed) {
            return ("PHP Serialized", phpDecoded)
        }

        return ("Plain Text", raw)
    }

    public static func decodeSimplePHPSerializedPreview(_ raw: String) -> String? {
        if raw.hasPrefix("s:") {
            // Format: s:<len>:"<value>";
            if let firstQuote = raw.firstIndex(of: "\""),
               let lastQuote = raw.lastIndex(of: "\""),
               firstQuote < lastQuote {
                let inner = String(raw[raw.index(after: firstQuote)..<lastQuote])
                return "string(\(inner.count)): \"\(inner)\""
            }
        }
        if raw.hasPrefix("i:"), raw.hasSuffix(";") {
            let num = raw.dropFirst(2).dropLast()
            return "int(\(num))"
        }
        if raw.hasPrefix("b:"), raw.hasSuffix(";") {
            let val = raw.dropFirst(2).dropLast()
            return "bool(\(val == "1" ? "true" : "false"))"
        }
        if raw.hasPrefix("a:") || raw.hasPrefix("O:") {
            return raw
        }
        return nil
    }

    // MARK: - Queue Discovery & Laravel Job Parsing

    public static func discoverQueues(from keys: [RedisKeySummary]) -> [(name: String, baseKey: String)] {
        var seenBaseKeys = Set<String>()
        var result: [(String, String)] = []

        for summary in keys {
            let k = summary.key
            var base = k
            for suffix in [":delayed", ":reserved", ":notify", ":failed"] {
                if base.hasSuffix(suffix) {
                    base = String(base.dropLast(suffix.count))
                    break
                }
            }

            // Match `queues:<name>` or `<prefix>:queues:<name>`
            let parts = base.components(separatedBy: ":")
            guard let qIdx = parts.lastIndex(of: "queues"), qIdx + 1 < parts.count else {
                continue
            }
            let queueName = parts[(qIdx + 1)...].joined(separator: ":")
            guard !queueName.isEmpty, seenBaseKeys.insert(base).inserted else { continue }
            result.append((queueName, base))
        }

        return result.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    public static func parseLaravelJob(
        rawPayload: String,
        bucket: RedisQueueBucket,
        indexOrScore: String
    ) -> RedisQueueJob {
        var displayName = "Raw Job Payload"
        var uuid: String?
        var jobClass: String?
        var queueName: String?
        var attempts: Int?
        var maxTries: Int?
        var timeout: Int?
        var prettyJSON: String?

        if let data = rawPayload.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            displayName = (json["displayName"] as? String)
                ?? ((json["data"] as? [String: Any])?["commandName"] as? String)
                ?? (json["job"] as? String)
                ?? "JSON Job"
            uuid = json["uuid"] as? String
            jobClass = json["job"] as? String
            queueName = json["queue"] as? String
            attempts = json["attempts"] as? Int
            maxTries = json["maxTries"] as? Int
            timeout = json["timeout"] as? Int

            if let prettyData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: prettyData, encoding: .utf8) {
                prettyJSON = prettyStr
            }
        }

        var availableAt: Date?
        if bucket == .delayed || bucket == .reserved, let ts = Double(indexOrScore) {
            availableAt = Date(timeIntervalSince1970: ts)
        }

        return RedisQueueJob(
            id: "\(bucket.rawValue):\(indexOrScore):\(uuid ?? String(rawPayload.prefix(32)))",
            bucket: bucket,
            indexOrScore: indexOrScore,
            rawPayload: rawPayload,
            displayName: displayName,
            uuid: uuid,
            jobClass: jobClass,
            queueName: queueName,
            attempts: attempts,
            maxTries: maxTries,
            timeout: timeout,
            availableAt: availableAt,
            prettyJSON: prettyJSON
        )
    }

    // MARK: - Live Queue Operations

    public static func loadQueueSummaries(
        client: RedisRESPClient = RedisRESPClient(),
        config: DatabaseConnectionConfig,
        db: Int
    ) async throws -> [RedisQueueSummary] {
        var allKeys: [RedisKeySummary] = []
        var cursor = "0"
        var iterations = 0
        repeat {
            let page = try await client.scanKeys(config, db: db, pattern: "*queues:*", cursor: cursor, count: 400)
            allKeys.append(contentsOf: page.keys)
            cursor = page.nextCursor
            iterations += 1
        } while cursor != "0" && iterations < 10

        let discovered = discoverQueues(from: allKeys)
        guard !discovered.isEmpty else { return [] }

        var cmds: [[String]] = []
        for entry in discovered {
            cmds.append(["LLEN", entry.baseKey])
            cmds.append(["ZCARD", "\(entry.baseKey):delayed"])
            cmds.append(["ZCARD", "\(entry.baseKey):reserved"])
        }
        let counts = try await client.sendPipeline(cmds, config: config, dbOverride: db)

        return discovered.enumerated().map { idx, entry in
            let p = Int(counts[idx * 3].intValue ?? 0)
            let d = Int(counts[idx * 3 + 1].intValue ?? 0)
            let r = Int(counts[idx * 3 + 2].intValue ?? 0)
            return RedisQueueSummary(
                name: entry.name,
                baseKey: entry.baseKey,
                pendingCount: p,
                delayedCount: d,
                reservedCount: r
            )
        }
    }

    public static func loadQueueJobs(
        client: RedisRESPClient = RedisRESPClient(),
        config: DatabaseConnectionConfig,
        db: Int,
        queue: RedisQueueSummary,
        bucket: RedisQueueBucket,
        limit: Int = 100
    ) async throws -> [RedisQueueJob] {
        let stopIndex = max(0, limit - 1)
        switch bucket {
        case .pending:
            let reply = try await client.sendCommand(["LRANGE", queue.baseKey, "0", String(stopIndex)], config: config, dbOverride: db)
            let items = reply.arrayValue ?? []
            return items.enumerated().map { idx, val in
                parseLaravelJob(rawPayload: val.stringValue ?? "", bucket: .pending, indexOrScore: String(idx))
            }

        case .delayed, .reserved:
            let suffix = bucket == .delayed ? ":delayed" : ":reserved"
            let reply = try await client.sendCommand(["ZRANGE", "\(queue.baseKey)\(suffix)", "0", String(stopIndex), "WITHSCORES"], config: config, dbOverride: db)
            let arr = reply.arrayValue ?? []
            var jobs: [RedisQueueJob] = []
            var i = 0
            while i + 1 < arr.count {
                let payload = arr[i].stringValue ?? ""
                let score = arr[i + 1].stringValue ?? "0"
                jobs.append(parseLaravelJob(rawPayload: payload, bucket: bucket, indexOrScore: score))
                i += 2
            }
            return jobs
        }
    }

    public static func deleteQueueJob(
        client: RedisRESPClient = RedisRESPClient(),
        config: DatabaseConnectionConfig,
        db: Int,
        queue: RedisQueueSummary,
        job: RedisQueueJob
    ) async throws {
        switch job.bucket {
        case .pending:
            try await client.listRemove(config, db: db, key: queue.baseKey, value: job.rawPayload, count: 1)
        case .delayed:
            try await client.zsetRemove(config, db: db, key: "\(queue.baseKey):delayed", member: job.rawPayload)
        case .reserved:
            try await client.zsetRemove(config, db: db, key: "\(queue.baseKey):reserved", member: job.rawPayload)
        }
    }

    public static func promoteDelayedJob(
        client: RedisRESPClient = RedisRESPClient(),
        config: DatabaseConnectionConfig,
        db: Int,
        queue: RedisQueueSummary,
        job: RedisQueueJob
    ) async throws {
        try await client.zsetRemove(config, db: db, key: "\(queue.baseKey):delayed", member: job.rawPayload)
        try await client.listPush(config, db: db, key: queue.baseKey, value: job.rawPayload, atHead: false)
    }

    public static func clearQueue(
        client: RedisRESPClient = RedisRESPClient(),
        config: DatabaseConnectionConfig,
        db: Int,
        queue: RedisQueueSummary
    ) async throws {
        try await client.deleteKeys(config, db: db, keys: [
            queue.baseKey,
            "\(queue.baseKey):delayed",
            "\(queue.baseKey):reserved",
            "\(queue.baseKey):notify"
        ])
    }

    public static func invalidateCachePrefix(
        client: RedisRESPClient = RedisRESPClient(),
        config: DatabaseConnectionConfig,
        db: Int,
        prefix: String
    ) async throws -> Int {
        let pattern = prefix == "(global)" ? "*" : "\(prefix):*"
        var cursor = "0"
        var toDelete: [String] = []
        var iterations = 0
        repeat {
            let res = try await client.scanKeys(config, db: db, pattern: pattern, cursor: cursor, count: 500)
            for item in res.keys {
                if prefix == "(global)" {
                    if !item.key.contains(":") {
                        toDelete.append(item.key)
                    }
                } else {
                    toDelete.append(item.key)
                }
            }
            cursor = res.nextCursor
            iterations += 1
        } while cursor != "0" && iterations < 25

        guard !toDelete.isEmpty else { return 0 }
        try await client.deleteKeys(config, db: db, keys: toDelete)
        return toDelete.count
    }
}
