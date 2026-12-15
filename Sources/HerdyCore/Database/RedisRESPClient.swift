@preconcurrency import Dispatch
import Foundation
import Network

public enum RESPValue: Equatable, Sendable {
    case simpleString(String)
    case error(String)
    case integer(Int64)
    case bulkString(Data?)
    case array([RESPValue]?)
    case null

    public var stringValue: String? {
        switch self {
        case .simpleString(let s): return s
        case .bulkString(let data):
            guard let data else { return nil }
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        case .integer(let n): return String(n)
        case .error(let e): return e
        case .array, .null: return nil
        }
    }

    public var intValue: Int64? {
        switch self {
        case .integer(let n): return n
        case .bulkString(let data):
            guard let data, let s = String(data: data, encoding: .utf8) else { return nil }
            return Int64(s)
        case .simpleString(let s): return Int64(s)
        default: return nil
        }
    }

    public var arrayValue: [RESPValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var formattedOutput: String {
        switch self {
        case .simpleString(let s):
            return s
        case .error(let msg):
            return "(error) \(msg)"
        case .integer(let n):
            return "(integer) \(n)"
        case .bulkString(let data):
            guard let data else { return "(nil)" }
            return String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
        case .null:
            return "(nil)"
        case .array(let items):
            guard let items else { return "(nil array)" }
            if items.isEmpty { return "(empty array)" }
            return items.enumerated().map { idx, item in
                "\(idx + 1)) \(item.formattedOutput)"
            }.joined(separator: "\n")
        }
    }
}

public enum RESPCodec {
    public static func encodeCommand(_ args: [String]) -> Data {
        var data = Data()
        data.append(contentsOf: "*\(args.count)\r\n".utf8)
        for arg in args {
            let argBytes = Data(arg.utf8)
            data.append(contentsOf: "$\(argBytes.count)\r\n".utf8)
            data.append(argBytes)
            data.append(contentsOf: "\r\n".utf8)
        }
        return data
    }

    public static func decode(from buffer: Data) -> (value: RESPValue, consumedBytes: Int)? {
        guard !buffer.isEmpty else { return nil }
        return buffer.withUnsafeBytes { rawBuf -> (RESPValue, Int)? in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            return decodeAt(bytes: bytes, offset: 0)
        }
    }

    private static func findCRLF(in bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        var i = start
        while i + 1 < bytes.count {
            if bytes[i] == 0x0D && bytes[i + 1] == 0x0A {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func readLine(bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> (line: String, nextOffset: Int)? {
        guard let crlf = findCRLF(in: bytes, from: start) else { return nil }
        let slice = bytes[start..<crlf]
        let str = String(decoding: slice, as: UTF8.self)
        return (str, crlf + 2)
    }

    private static func decodeAt(bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> (RESPValue, Int)? {
        guard offset < bytes.count else { return nil }
        let prefix = bytes[offset]
        let bodyStart = offset + 1

        switch prefix {
        case 0x2B: // '+' Simple String
            guard let (line, next) = readLine(bytes: bytes, from: bodyStart) else { return nil }
            return (.simpleString(line), next - offset)

        case 0x2D: // '-' Error
            guard let (line, next) = readLine(bytes: bytes, from: bodyStart) else { return nil }
            return (.error(line), next - offset)

        case 0x3A: // ':' Integer
            guard let (line, next) = readLine(bytes: bytes, from: bodyStart),
                  let val = Int64(line) else { return nil }
            return (.integer(val), next - offset)

        case 0x5F: // '_' RESP3 Null
            guard let (_, next) = readLine(bytes: bytes, from: bodyStart) else { return nil }
            return (.null, next - offset)

        case 0x2C: // ',' RESP3 Double
            guard let (line, next) = readLine(bytes: bytes, from: bodyStart) else { return nil }
            return (.simpleString(line), next - offset)

        case 0x23: // '#' RESP3 Boolean
            guard let (line, next) = readLine(bytes: bytes, from: bodyStart) else { return nil }
            return (.integer(line == "t" ? 1 : 0), next - offset)

        case 0x24, 0x21: // '$' Bulk String or '!' Blob Error
            guard let (lenLine, payloadStart) = readLine(bytes: bytes, from: bodyStart),
                  let len = Int(lenLine) else { return nil }
            if len < 0 {
                return (.bulkString(nil), payloadStart - offset)
            }
            let payloadEnd = payloadStart + len
            guard payloadEnd + 2 <= bytes.count else { return nil }
            let payload = Data(bytes[payloadStart..<payloadEnd])
            if prefix == 0x21 {
                let errMsg = String(data: payload, encoding: .utf8) ?? "RESP error"
                return (.error(errMsg), (payloadEnd + 2) - offset)
            }
            return (.bulkString(payload), (payloadEnd + 2) - offset)

        case 0x3D: // '=' Verbatim string
            guard let (lenLine, payloadStart) = readLine(bytes: bytes, from: bodyStart),
                  let len = Int(lenLine) else { return nil }
            if len < 0 {
                return (.bulkString(nil), payloadStart - offset)
            }
            let payloadEnd = payloadStart + len
            guard payloadEnd + 2 <= bytes.count else { return nil }
            let payload = Data(bytes[payloadStart..<payloadEnd])
            return (.bulkString(payload), (payloadEnd + 2) - offset)

        case 0x2A, 0x7E, 0x3E: // '*' Array, '~' RESP3 Set, '>' Push
            guard let (countLine, elemStart) = readLine(bytes: bytes, from: bodyStart),
                  let count = Int(countLine) else { return nil }
            if count < 0 {
                return (.array(nil), elemStart - offset)
            }
            var items: [RESPValue] = []
            items.reserveCapacity(count)
            var cursor = elemStart
            for _ in 0..<count {
                guard let (item, consumed) = decodeAt(bytes: bytes, offset: cursor) else {
                    return nil
                }
                items.append(item)
                cursor += consumed
            }
            return (.array(items), cursor - offset)

        case 0x25: // '%' RESP3 Map (flattened to alternating key/value array)
            guard let (countLine, elemStart) = readLine(bytes: bytes, from: bodyStart),
                  let pairCount = Int(countLine) else { return nil }
            if pairCount < 0 {
                return (.array(nil), elemStart - offset)
            }
            var items: [RESPValue] = []
            items.reserveCapacity(pairCount * 2)
            var cursor = elemStart
            for _ in 0..<(pairCount * 2) {
                guard let (item, consumed) = decodeAt(bytes: bytes, offset: cursor) else {
                    return nil
                }
                items.append(item)
                cursor += consumed
            }
            return (.array(items), cursor - offset)

        default:
            // Fallback: inline reply
            guard let (line, next) = readLine(bytes: bytes, from: offset) else { return nil }
            return (.simpleString(line), next - offset)
        }
    }
}

public struct RedisRESPClient: Sendable {
    private let sshTunnels: SSHTunnelManager?

    public init(sshTunnels: SSHTunnelManager? = nil) {
        self.sshTunnels = sshTunnels
    }

    private func resolveConfig(_ config: DatabaseConnectionConfig) async throws -> DatabaseConnectionConfig {
        guard config.usesSSHTunnel, let sshTunnels else { return config }
        return try await sshTunnels.resolveConnection(config)
    }

    // MARK: - Low-Level Transport

    public func sendCommand(
        _ args: [String],
        config: DatabaseConnectionConfig,
        dbOverride: Int? = nil,
        timeoutSeconds: TimeInterval = 8
    ) async throws -> RESPValue {
        let replies = try await sendPipeline([args], config: config, dbOverride: dbOverride, timeoutSeconds: timeoutSeconds)
        guard let first = replies.first else {
            throw DatabaseClientError.protocolError("Empty reply from Redis.")
        }
        if case .error(let msg) = first {
            throw DatabaseClientError.queryFailed(msg)
        }
        return first
    }

    public func sendPipeline(
        _ commands: [[String]],
        config: DatabaseConnectionConfig,
        dbOverride: Int? = nil,
        timeoutSeconds: TimeInterval = 10
    ) async throws -> [RESPValue] {
        guard !commands.isEmpty else { return [] }
        let config = try await resolveConfig(config)

        var prefixCommands: [[String]] = []
        if !config.password.isEmpty {
            if !config.username.isEmpty && config.username.lowercased() != "default" {
                prefixCommands.append(["AUTH", config.username, config.password])
            } else {
                prefixCommands.append(["AUTH", config.password])
            }
        }
        let targetDB = dbOverride ?? config.redisDB
        if targetDB > 0 {
            prefixCommands.append(["SELECT", String(targetDB)])
        }

        let allCommands = prefixCommands + commands
        var payload = Data()
        for cmd in allCommands {
            payload.append(RESPCodec.encodeCommand(cmd))
        }

        let replies = try await executeTCPExchange(
            host: config.host,
            port: config.port,
            payload: payload,
            expectedReplies: allCommands.count,
            timeoutSeconds: timeoutSeconds
        )

        for (idx, prefixCmd) in prefixCommands.enumerated() where idx < replies.count {
            if case .error(let errMsg) = replies[idx] {
                throw DatabaseClientError.connectionFailed("\(prefixCmd[0]) failed: \(errMsg)")
            }
        }

        return Array(replies.dropFirst(prefixCommands.count))
    }

    private func executeTCPExchange(
        host: String,
        port: Int,
        payload: Data,
        expectedReplies: Int,
        timeoutSeconds: TimeInterval
    ) async throws -> [RESPValue] {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            throw DatabaseClientError.connectionFailed("Invalid Redis port: \(port)")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "com.herdy.redis.resp.\(UUID().uuidString)")
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let state = TransportExchangeState(expectedReplies: expectedReplies, continuation: continuation)

            let timeoutItem = DispatchWorkItem {
                if state.finishWithError(DatabaseClientError.timeout("Redis request timed out after \(Int(timeoutSeconds))s")) {
                    connection.cancel()
                }
            }
            queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            @Sendable func receiveNextChunk() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error {
                        timeoutItem.cancel()
                        if state.finishWithError(DatabaseClientError.connectionFailed(error.localizedDescription)) {
                            connection.cancel()
                        }
                        return
                    }

                    if let data, !data.isEmpty {
                        state.appendAndDecode(data)
                        if let completed = state.takeCompletedIfReady() {
                            timeoutItem.cancel()
                            connection.cancel()
                            completed()
                            return
                        }
                    }

                    if isComplete {
                        timeoutItem.cancel()
                        if state.finishWithError(DatabaseClientError.protocolError("Redis closed connection before returning full response.")) {
                            connection.cancel()
                        }
                        return
                    }

                    receiveNextChunk()
                }
            }

            connection.stateUpdateHandler = { connState in
                switch connState {
                case .ready:
                    receiveNextChunk()
                    connection.send(content: payload, completion: .contentProcessed { sendErr in
                        if let sendErr {
                            timeoutItem.cancel()
                            if state.finishWithError(DatabaseClientError.connectionFailed(sendErr.localizedDescription)) {
                                connection.cancel()
                            }
                        }
                    })
                case .failed(let err):
                    timeoutItem.cancel()
                    if state.finishWithError(DatabaseClientError.connectionFailed(err.localizedDescription)) {
                        connection.cancel()
                    }
                case .cancelled:
                    timeoutItem.cancel()
                    _ = state.finishWithError(DatabaseClientError.connectionFailed("Redis connection cancelled."))
                default:
                    break
                }
            }

            connection.start(queue: queue)
        }
    }

    // MARK: - High-Level Redis Operations

    public func ping(_ config: DatabaseConnectionConfig) async throws -> String {
        let reply = try await sendCommand(["PING"], config: config, dbOverride: 0)
        return reply.stringValue ?? "PONG"
    }

    public func fetchServerInfo(_ config: DatabaseConnectionConfig) async throws -> RedisServerInfo {
        let reply = try await sendCommand(["INFO"], config: config, dbOverride: 0)
        let raw = reply.stringValue ?? ""
        return Self.parseServerInfo(raw)
    }

    public static func parseServerInfo(_ raw: String) -> RedisServerInfo {
        var sections: [String: [String: String]] = [:]
        var currentSection = "default"
        var databases: [Int: RedisDatabaseSummary] = [:]

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                currentSection = line.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            guard let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colonIdx])
            let val = String(line[line.index(after: colonIdx)...])
            var sec = sections[currentSection] ?? [:]
            sec[key] = val
            sections[currentSection] = sec

            if currentSection.lowercased() == "keyspace",
               key.hasPrefix("db"),
               let dbIndex = Int(key.dropFirst(2)) {
                var keyCount = 0
                var expiresCount = 0
                for part in val.split(separator: ",") {
                    let kv = part.split(separator: "=")
                    if kv.count == 2 {
                        if kv[0] == "keys", let n = Int(kv[1]) { keyCount = n }
                        if kv[0] == "expires", let n = Int(kv[1]) { expiresCount = n }
                    }
                }
                databases[dbIndex] = RedisDatabaseSummary(dbIndex: dbIndex, keyCount: keyCount, expiresCount: expiresCount)
            }
        }

        let serverSec = sections["Server"] ?? [:]
        let memorySec = sections["Memory"] ?? [:]
        let clientsSec = sections["Clients"] ?? [:]
        let statsSec = sections["Stats"] ?? [:]

        let maxDBs = 16
        let fullDBList: [RedisDatabaseSummary] = (0..<maxDBs).map { idx in
            databases[idx] ?? RedisDatabaseSummary(dbIndex: idx, keyCount: 0, expiresCount: 0)
        }

        return RedisServerInfo(
            version: serverSec["redis_version"] ?? "",
            usedMemoryHuman: memorySec["used_memory_human"] ?? "0B",
            connectedClients: Int(clientsSec["connected_clients"] ?? "0") ?? 0,
            uptimeSeconds: Int(serverSec["uptime_in_seconds"] ?? "0") ?? 0,
            keyspaceHits: Int64(statsSec["keyspace_hits"] ?? "0") ?? 0,
            keyspaceMisses: Int64(statsSec["keyspace_misses"] ?? "0") ?? 0,
            instantaneousOpsPerSec: Int(statsSec["instantaneous_ops_per_sec"] ?? "0") ?? 0,
            databases: fullDBList,
            rawSections: sections
        )
    }

    public func scanKeys(
        _ config: DatabaseConnectionConfig,
        db: Int,
        pattern: String = "*",
        cursor: String = "0",
        count: Int = 200,
        typeFilter: RedisKeyType? = nil
    ) async throws -> (nextCursor: String, keys: [RedisKeySummary]) {
        let cleanPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "*" : pattern
        var args = ["SCAN", cursor, "MATCH", cleanPattern, "COUNT", String(max(20, count))]
        if let typeFilter, typeFilter != .unknown {
            args.append(contentsOf: ["TYPE", typeFilter.rawValue])
        }

        let reply = try await sendCommand(args, config: config, dbOverride: db)
        guard let outer = reply.arrayValue, outer.count >= 2 else {
            throw DatabaseClientError.protocolError("Unexpected SCAN response from Redis.")
        }
        let nextCursor = outer[0].stringValue ?? "0"
        let keyNames = outer[1].arrayValue?.compactMap(\.stringValue) ?? []
        guard !keyNames.isEmpty else {
            return (nextCursor, [])
        }

        var metaCmds: [[String]] = []
        metaCmds.reserveCapacity(keyNames.count * 2)
        for key in keyNames {
            metaCmds.append(["TYPE", key])
            metaCmds.append(["TTL", key])
        }
        let metaReplies = try await sendPipeline(metaCmds, config: config, dbOverride: db)

        var types: [RedisKeyType] = []
        var ttls: [Int64] = []
        var sizeCmds: [[String]] = []
        for idx in 0..<keyNames.count {
            let typeIdx = idx * 2
            let ttlIdx = idx * 2 + 1
            let typeStr = (typeIdx < metaReplies.count ? metaReplies[typeIdx].stringValue : nil) ?? "unknown"
            let keyType = RedisKeyType(rawValue: typeStr.lowercased()) ?? .unknown
            let ttl = (ttlIdx < metaReplies.count ? metaReplies[ttlIdx].intValue : nil) ?? -1
            types.append(keyType)
            ttls.append(ttl)

            let k = keyNames[idx]
            switch keyType {
            case .string: sizeCmds.append(["STRLEN", k])
            case .hash: sizeCmds.append(["HLEN", k])
            case .list: sizeCmds.append(["LLEN", k])
            case .set: sizeCmds.append(["SCARD", k])
            case .zset: sizeCmds.append(["ZCARD", k])
            case .stream: sizeCmds.append(["XLEN", k])
            case .unknown: sizeCmds.append(["STRLEN", k])
            }
        }

        let sizeReplies = try await sendPipeline(sizeCmds, config: config, dbOverride: db)
        var summaries: [RedisKeySummary] = []
        summaries.reserveCapacity(keyNames.count)
        for idx in 0..<keyNames.count {
            let size = (idx < sizeReplies.count ? sizeReplies[idx].intValue : nil) ?? 0
            summaries.append(RedisKeySummary(
                key: keyNames[idx],
                type: types[idx],
                ttlSeconds: ttls[idx],
                sizeOrLength: size
            ))
        }

        return (nextCursor, summaries)
    }

    public func fetchKeyDetail(
        _ config: DatabaseConnectionConfig,
        db: Int,
        key: String
    ) async throws -> RedisKeyDetail {
        let meta = try await sendPipeline([
            ["TYPE", key],
            ["TTL", key],
            ["OBJECT", "ENCODING", key]
        ], config: config, dbOverride: db)

        let typeStr = meta.indices.contains(0) ? (meta[0].stringValue ?? "unknown") : "unknown"
        let keyType = RedisKeyType(rawValue: typeStr.lowercased()) ?? .unknown
        let ttl = meta.indices.contains(1) ? (meta[1].intValue ?? -1) : -1
        let encoding = meta.indices.contains(2) ? meta[2].stringValue : nil

        switch keyType {
        case .string:
            let valReply = try await sendCommand(["GET", key], config: config, dbOverride: db)
            return RedisKeyDetail(key: key, type: .string, ttlSeconds: ttl, encoding: encoding, stringValue: valReply.stringValue ?? "")

        case .hash:
            let reply = try await sendCommand(["HGETALL", key], config: config, dbOverride: db)
            let arr = reply.arrayValue ?? []
            var fields: [RedisHashField] = []
            var i = 0
            while i + 1 < arr.count {
                fields.append(RedisHashField(field: arr[i].stringValue ?? "", value: arr[i + 1].stringValue ?? ""))
                i += 2
            }
            return RedisKeyDetail(key: key, type: .hash, ttlSeconds: ttl, encoding: encoding, hashFields: fields)

        case .list:
            let reply = try await sendCommand(["LRANGE", key, "0", "499"], config: config, dbOverride: db)
            let items = (reply.arrayValue ?? []).map { $0.stringValue ?? "" }
            return RedisKeyDetail(key: key, type: .list, ttlSeconds: ttl, encoding: encoding, listItems: items)

        case .set:
            let reply = try await sendCommand(["SMEMBERS", key], config: config, dbOverride: db)
            let members = (reply.arrayValue ?? []).map { $0.stringValue ?? "" }.sorted()
            return RedisKeyDetail(key: key, type: .set, ttlSeconds: ttl, encoding: encoding, setMembers: members)

        case .zset:
            let reply = try await sendCommand(["ZRANGE", key, "0", "499", "WITHSCORES"], config: config, dbOverride: db)
            let arr = reply.arrayValue ?? []
            var members: [RedisZSetMember] = []
            var i = 0
            while i + 1 < arr.count {
                let member = arr[i].stringValue ?? ""
                let score = Double(arr[i + 1].stringValue ?? "0") ?? 0
                members.append(RedisZSetMember(member: member, score: score))
                i += 2
            }
            return RedisKeyDetail(key: key, type: .zset, ttlSeconds: ttl, encoding: encoding, zsetMembers: members)

        case .stream:
            let reply = try await sendCommand(["XRANGE", key, "-", "+", "COUNT", "200"], config: config, dbOverride: db)
            let rawEntries = reply.arrayValue ?? []
            let entries: [RedisStreamEntry] = rawEntries.compactMap { entryVal in
                guard let pair = entryVal.arrayValue, pair.count >= 2,
                      let entryID = pair[0].stringValue else { return nil }
                let kvs = pair[1].arrayValue ?? []
                var fields: [RedisHashField] = []
                var idx = 0
                while idx + 1 < kvs.count {
                    fields.append(RedisHashField(field: kvs[idx].stringValue ?? "", value: kvs[idx + 1].stringValue ?? ""))
                    idx += 2
                }
                return RedisStreamEntry(id: entryID, fields: fields)
            }
            return RedisKeyDetail(key: key, type: .stream, ttlSeconds: ttl, encoding: encoding, streamEntries: entries)

        case .unknown:
            return RedisKeyDetail(key: key, type: .unknown, ttlSeconds: ttl, encoding: encoding)
        }
    }

    // MARK: - Key & Type Mutations

    public func setString(_ config: DatabaseConnectionConfig, db: Int, key: String, value: String, ttlSeconds: Int64? = nil) async throws {
        if let ttl = ttlSeconds, ttl > 0 {
            _ = try await sendCommand(["SET", key, value, "EX", String(ttl)], config: config, dbOverride: db)
        } else {
            _ = try await sendCommand(["SET", key, value], config: config, dbOverride: db)
        }
    }

    public func setHashField(_ config: DatabaseConnectionConfig, db: Int, key: String, field: String, value: String) async throws {
        _ = try await sendCommand(["HSET", key, field, value], config: config, dbOverride: db)
    }

    public func deleteHashField(_ config: DatabaseConnectionConfig, db: Int, key: String, field: String) async throws {
        _ = try await sendCommand(["HDEL", key, field], config: config, dbOverride: db)
    }

    public func listPush(_ config: DatabaseConnectionConfig, db: Int, key: String, value: String, atHead: Bool = false) async throws {
        _ = try await sendCommand([atHead ? "LPUSH" : "RPUSH", key, value], config: config, dbOverride: db)
    }

    public func listSet(_ config: DatabaseConnectionConfig, db: Int, key: String, index: Int, value: String) async throws {
        _ = try await sendCommand(["LSET", key, String(index), value], config: config, dbOverride: db)
    }

    public func listRemove(_ config: DatabaseConnectionConfig, db: Int, key: String, value: String, count: Int = 1) async throws {
        _ = try await sendCommand(["LREM", key, String(count), value], config: config, dbOverride: db)
    }

    public func setAdd(_ config: DatabaseConnectionConfig, db: Int, key: String, member: String) async throws {
        _ = try await sendCommand(["SADD", key, member], config: config, dbOverride: db)
    }

    public func setRemove(_ config: DatabaseConnectionConfig, db: Int, key: String, member: String) async throws {
        _ = try await sendCommand(["SREM", key, member], config: config, dbOverride: db)
    }

    public func zsetAdd(_ config: DatabaseConnectionConfig, db: Int, key: String, score: Double, member: String) async throws {
        _ = try await sendCommand(["ZADD", key, String(score), member], config: config, dbOverride: db)
    }

    public func zsetRemove(_ config: DatabaseConnectionConfig, db: Int, key: String, member: String) async throws {
        _ = try await sendCommand(["ZREM", key, member], config: config, dbOverride: db)
    }

    public func streamAdd(_ config: DatabaseConnectionConfig, db: Int, key: String, fields: [RedisHashField]) async throws {
        var args = ["XADD", key, "*"]
        for f in fields where !f.field.isEmpty {
            args.append(f.field)
            args.append(f.value)
        }
        _ = try await sendCommand(args, config: config, dbOverride: db)
    }

    public func streamDelete(_ config: DatabaseConnectionConfig, db: Int, key: String, entryID: String) async throws {
        _ = try await sendCommand(["XDEL", key, entryID], config: config, dbOverride: db)
    }

    public func renameKey(_ config: DatabaseConnectionConfig, db: Int, oldKey: String, newKey: String) async throws {
        _ = try await sendCommand(["RENAME", oldKey, newKey], config: config, dbOverride: db)
    }

    public func setTTL(_ config: DatabaseConnectionConfig, db: Int, key: String, ttlSeconds: Int64) async throws {
        if ttlSeconds < 0 {
            _ = try await sendCommand(["PERSIST", key], config: config, dbOverride: db)
        } else {
            _ = try await sendCommand(["EXPIRE", key, String(ttlSeconds)], config: config, dbOverride: db)
        }
    }

    public func deleteKeys(_ config: DatabaseConnectionConfig, db: Int, keys: [String]) async throws {
        guard !keys.isEmpty else { return }
        _ = try await sendCommand(["DEL"] + keys, config: config, dbOverride: db)
    }

    public func flushDB(_ config: DatabaseConnectionConfig, db: Int) async throws {
        _ = try await sendCommand(["FLUSHDB"], config: config, dbOverride: db)
    }

    public func executeRawCommand(_ config: DatabaseConnectionConfig, db: Int, commandLine: String) async throws -> String {
        let tokens = Self.tokenizeCommandLine(commandLine)
        guard !tokens.isEmpty else { return "" }
        let reply = try await sendCommand(tokens, config: config, dbOverride: db)
        return reply.formattedOutput
    }

    public static func tokenizeCommandLine(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        var hasToken = false

        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
                hasToken = true
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                hasToken = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                hasToken = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                hasToken = true
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if hasToken {
                    tokens.append(current)
                    current = ""
                    hasToken = false
                }
                continue
            }
            current.append(ch)
            hasToken = true
        }

        if hasToken {
            tokens.append(current)
        }
        return tokens
    }
}

private final class TransportExchangeState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var decodedReplies: [RESPValue] = []
    private let expectedReplies: Int
    private var continuation: CheckedContinuation<[RESPValue], Error>?

    init(expectedReplies: Int, continuation: CheckedContinuation<[RESPValue], Error>) {
        self.expectedReplies = expectedReplies
        self.continuation = continuation
    }

    func appendAndDecode(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        while decodedReplies.count < expectedReplies,
              let (value, consumed) = RESPCodec.decode(from: buffer) {
            decodedReplies.append(value)
            buffer.removeFirst(consumed)
        }
    }

    func takeCompletedIfReady() -> (() -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        guard decodedReplies.count >= expectedReplies, let cont = continuation else {
            return nil
        }
        let replies = decodedReplies
        continuation = nil
        return { cont.resume(returning: replies) }
    }

    func finishWithError(_ error: Error) -> Bool {
        lock.lock()
        guard let cont = continuation else {
            lock.unlock()
            return false
        }
        continuation = nil
        lock.unlock()
        cont.resume(throwing: error)
        return true
    }
}
