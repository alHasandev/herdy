import Foundation

struct AssistantEventStream {
    private var line: [UInt8] = []
    private var fields: [String] = []
    private var afterCR = false

    mutating func append(_ byte: UInt8) -> String? {
        defer { afterCR = byte == 13 }
        if byte == 10 && afterCR { return nil }
        if byte == 10 || byte == 13 { return endLine() }
        line.append(byte)
        return nil
    }

    mutating func finish() -> String? {
        if !line.isEmpty { _ = endLine() }
        return endLine()
    }

    private mutating func endLine() -> String? {
        if line.isEmpty {
            guard !fields.isEmpty else { return nil }
            defer { fields.removeAll(keepingCapacity: true) }
            return fields.joined(separator: "\n")
        }
        let value = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if value == "data" {
            fields.append("")
        } else if value.hasPrefix("data:") {
            let field = value.dropFirst(5)
            fields.append(String(field.first == " " ? field.dropFirst() : field))
        }
        return nil
    }
}

struct AssistantResponseDecoder {
    private struct ToolCall {
        var id = ""
        var name = ""
        var arguments = ""
        var input: [String: Any]?
    }

    let provider: AssistantProvider
    private var text = ""
    private var calls: [Int: ToolCall] = [:]
    private var stopReason: String?
    private(set) var hasEnded = false

    init(provider: AssistantProvider) {
        self.provider = provider
    }

    mutating func consumeJSON(_ data: Data) throws {
        let object = try Self.object(data)
        switch provider {
        case .openAI:
            guard let choice = (object["choices"] as? [[String: Any]])?.first,
                  let message = choice["message"] as? [String: Any] else { throw AssistantError.invalidResponse }
            text = message["content"] as? String ?? message["refusal"] as? String ?? ""
            stopReason = choice["finish_reason"] as? String
            if let rawCalls = message["tool_calls"], !(rawCalls is NSNull) {
                guard let tools = rawCalls as? [[String: Any]] else { throw AssistantError.invalidAction }
                for (index, call) in tools.enumerated() { try appendOpenAICall(call, index: index) }
            }
        case .anthropic:
            guard let content = object["content"] as? [[String: Any]] else { throw AssistantError.invalidResponse }
            stopReason = object["stop_reason"] as? String
            for (index, block) in content.enumerated() { text += try consumeAnthropicBlock(block, index: index) }
        }
        hasEnded = true
    }

    mutating func consumeEvent(_ event: String) throws -> String {
        if provider == .openAI && event == "[DONE]" {
            hasEnded = true
            return ""
        }
        let object = try Self.object(Data(event.utf8))
        let delta: String
        switch provider {
        case .openAI: delta = try consumeOpenAIEvent(object)
        case .anthropic: delta = try consumeAnthropicEvent(object)
        }
        text += delta
        return delta
    }

    func reply(allowsProposal: Bool, allowsSiteReads: Bool = false) throws -> AssistantReply {
        guard hasEnded || (provider == .openAI && stopReason != nil) else {
            throw AssistantError.invalidResponse
        }
        if calls.isEmpty {
            guard !text.isEmpty, stopReason != "tool_calls", stopReason != "tool_use" else {
                throw AssistantError.invalidResponse
            }
            return AssistantReply(text: text, proposal: nil)
        }
        let expectedReason = provider == .openAI ? "tool_calls" : "tool_use"
        guard stopReason == expectedReason, calls.count == 1,
              let tool = calls.values.first, !tool.id.isEmpty else {
            throw AssistantError.invalidAction
        }
        let input: [String: Any]?
        if tool.arguments.isEmpty {
            input = tool.input
        } else {
            input = try? Self.object(Data(tool.arguments.utf8))
        }
        guard let input else { throw AssistantError.invalidAction }
        if allowsSiteReads, let read = SiteReadTool(rawValue: tool.name) {
            let siteID = input["site_id"] as? String
            guard read.accepts(argumentNames: Set(input.keys), siteID: siteID) else {
                throw AssistantError.invalidAction
            }
            return AssistantReply(text: text, proposal: nil,
                                  readCall: AssistantReadCall(tool: read, siteID: siteID, id: tool.id))
        }
        guard allowsProposal, AssistantClient.isToolName(tool.name),
              input.count == 1, let value = input["action"] as? String,
              let action = AssistantSiteAction(rawValue: value) else { throw AssistantError.invalidAction }
        return AssistantReply(text: text, proposal: AssistantProposal(action: action, id: tool.id))
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["error"] == nil else { throw AssistantError.invalidResponse }
        return object
    }

    private mutating func consumeOpenAIEvent(_ object: [String: Any]) throws -> String {
        guard let choice = (object["choices"] as? [[String: Any]])?.first else { return "" }
        if let reason = choice["finish_reason"] as? String { stopReason = reason }
        guard let delta = choice["delta"] as? [String: Any] else { return "" }
        if let rawCalls = delta["tool_calls"], !(rawCalls is NSNull) {
            guard let tools = rawCalls as? [[String: Any]] else { throw AssistantError.invalidAction }
            for tool in tools {
                guard let index = tool["index"] as? Int, index >= 0 else { throw AssistantError.invalidAction }
                try appendOpenAICall(tool, index: index)
            }
        }
        return delta["content"] as? String ?? delta["refusal"] as? String ?? ""
    }

    private mutating func appendOpenAICall(_ call: [String: Any], index: Int) throws {
        if let type = call["type"] as? String, type != "function" { throw AssistantError.invalidAction }
        var pending = calls[index, default: ToolCall()]
        if let id = call["id"] as? String {
            guard pending.id.isEmpty || pending.id == id else { throw AssistantError.invalidAction }
            pending.id = id
        }
        if let function = call["function"] as? [String: Any] {
            pending.name += function["name"] as? String ?? ""
            pending.arguments += function["arguments"] as? String ?? ""
        }
        calls[index] = pending
    }

    private mutating func consumeAnthropicEvent(_ object: [String: Any]) throws -> String {
        switch object["type"] as? String {
        case "content_block_start":
            guard let index = object["index"] as? Int,
                  let block = object["content_block"] as? [String: Any] else { throw AssistantError.invalidResponse }
            return try consumeAnthropicBlock(block, index: index)
        case "content_block_delta":
            guard let delta = object["delta"] as? [String: Any] else { throw AssistantError.invalidResponse }
            if delta["type"] as? String == "text_delta" { return delta["text"] as? String ?? "" }
            if delta["type"] as? String == "input_json_delta" {
                guard let index = object["index"] as? Int, calls[index] != nil,
                      let fragment = delta["partial_json"] as? String else { throw AssistantError.invalidAction }
                calls[index]?.arguments += fragment
            }
        case "message_delta":
            stopReason = (object["delta"] as? [String: Any])?["stop_reason"] as? String
        case "message_stop":
            hasEnded = true
        case "error":
            throw AssistantError.invalidResponse
        default:
            break
        }
        return ""
    }

    private mutating func consumeAnthropicBlock(_ block: [String: Any], index: Int) throws -> String {
        switch block["type"] as? String {
        case "text": return block["text"] as? String ?? ""
        case "tool_use":
            guard calls[index] == nil, let id = block["id"] as? String, let name = block["name"] as? String,
                  let input = block["input"] as? [String: Any] else { throw AssistantError.invalidAction }
            calls[index] = ToolCall(id: id, name: name, input: input)
        default:
            break
        }
        return ""
    }
}
