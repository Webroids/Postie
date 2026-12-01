import Foundation

/// One server-sent event.
nonisolated struct ClaudeSSEEvent: Sendable, Equatable {
    let name: String
    let data: String
}

/// Splits the SSE line stream into events: `event:` and `data:` lines, dispatched on a blank line.
nonisolated struct ClaudeSSEParser {
    private var name = ""
    private var data: [String] = []

    mutating func feed(_ line: String) -> ClaudeSSEEvent? {
        if line.isEmpty {
            defer { name = ""; data = [] }
            guard !data.isEmpty || !name.isEmpty else { return nil }
            return ClaudeSSEEvent(name: name, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let (field, value) = Self.split(line)
        switch field {
        case "event": name = value
        case "data": data.append(value)
        default: break
        }
        return nil
    }

    /// Flushes a last event the stream did not end with a blank line.
    mutating func finish() -> ClaudeSSEEvent? { feed("") }

    private static func split(_ line: String) -> (String, String) {
        guard let colon = line.firstIndex(of: ":") else { return (line, "") }
        var value = line[line.index(after: colon)...]
        if value.first == " " { value = value.dropFirst() }
        return (String(line[..<colon]), String(value))
    }
}

/// Builds the reply from stream events, following the same rules as a non-streamed message.
nonisolated struct ClaudeStreamAccumulator {
    private struct Event: Decodable {
        struct Message: Decodable { let model: String?; let usage: ClaudeUsage? }
        struct Delta: Decodable {
            let type: String?
            let text: String?
            let stopReason: String?
            let stopDetails: ClaudeWireStopDetails?
            enum CodingKeys: String, CodingKey { case type, text, stopReason = "stop_reason", stopDetails = "stop_details" }
        }
        struct Usage: Decodable { let outputTokens: Int?; enum CodingKeys: String, CodingKey { case outputTokens = "output_tokens" } }
        let type: String
        let index: Int?
        let message: Message?
        let contentBlock: ClaudeWireBlock?
        let delta: Delta?
        let usage: Usage?
        let error: ClaudeWireError.Body?
        enum CodingKeys: String, CodingKey {
            case type, index, message, delta, usage, error, contentBlock = "content_block"
        }
    }

    private var model = ""
    private var blocks: [Int: (type: String, text: String)] = [:]
    private var stopReason: String?
    private var stopDetails: ClaudeWireStopDetails?
    private var usage = ClaudeUsage()
    private(set) var isComplete = false

    /// Applies one event; returns the text so far when it changed.
    mutating func apply(_ event: ClaudeSSEEvent) throws -> String? {
        guard let decoded = try? JSONDecoder().decode(Event.self, from: Data(event.data.utf8)) else {
            if event.name == "ping" { return nil }
            throw ClaudeError.invalidResponse
        }
        switch decoded.type {
        case "message_start":
            model = decoded.message?.model ?? model
            if let start = decoded.message?.usage { usage = start }
        case "content_block_start":
            guard let index = decoded.index, let block = decoded.contentBlock else { throw ClaudeError.invalidResponse }
            blocks[index] = (block.type, block.text ?? "")
            // A fallback block marks a switch of model: what came before is no longer the answer.
            if block.type == "fallback" || block.type == "text" { return currentText }
        case "content_block_delta":
            guard let index = decoded.index, let delta = decoded.delta else { throw ClaudeError.invalidResponse }
            if delta.type == "text_delta", let text = delta.text, blocks[index]?.type == "text" {
                blocks[index]?.text += text
                return currentText
            }
        case "message_delta":
            stopReason = decoded.delta?.stopReason ?? stopReason
            stopDetails = decoded.delta?.stopDetails ?? stopDetails
            if let output = decoded.usage?.outputTokens { usage.outputTokens = output }
        case "message_stop":
            isComplete = true
        case "error":
            throw ClaudeStreamAccumulator.error(for: decoded.error?.type)
        default:
            break // ping, content_block_stop, thinking deltas
        }
        return nil
    }

    private var orderedBlocks: [ClaudeWireBlock] {
        blocks.keys.sorted().compactMap { blocks[$0].map { ClaudeWireBlock(type: $0.type, text: $0.text) } }
    }

    var currentText: String { ClaudeReplyText.finalText(orderedBlocks) }

    func reply() throws -> ClaudeReply {
        guard isComplete else { throw ClaudeError.invalidResponse }
        return try ClaudeReplyText.reply(from: ClaudeWireMessage(
            model: model, content: orderedBlocks, stopReason: stopReason, stopDetails: stopDetails, usage: usage
        ))
    }

    static func error(for type: String?) -> ClaudeError {
        switch type {
        case "overloaded_error": .unavailable(status: 529)
        case "rate_limit_error": .rateLimited
        case "api_error": .unavailable(status: 500)
        case "authentication_error", "permission_error": .authentication
        default: .invalidResponse
        }
    }
}
