import Foundation

/// How hard Claude thinks. Low for chips and classification, medium for drafts and search answers.
nonisolated enum ClaudeEffort: String, Codable, Sendable {
    case low, medium, high
}

/// One Messages API request. Only the fields Postie uses; the client adds the model, fallbacks and streaming.
nonisolated struct ClaudeRequest: Sendable, Equatable {
    /// Stable instructions first. The last block is marked for prompt caching, so keep these identical between calls.
    var system: [String] = []
    var messages: [ClaudeMessage]
    var effort: ClaudeEffort = .medium
    /// Nil picks a roomy default: 16k for a single answer, 64k when streamed.
    var maxTokens: Int?
    /// A JSON schema the reply must follow (structured outputs).
    var schema: JSONValue?
    /// Which part of Postie asks. Picks the model chosen for it in Settings and labels the usage log.
    var feature: ClaudeFeature?

    /// The model chosen for the feature; nil leaves it to the engine.
    var model: String? { feature?.model.rawValue }

    init(system: [String] = [], messages: [ClaudeMessage], effort: ClaudeEffort = .medium,
         maxTokens: Int? = nil, schema: JSONValue? = nil, feature: ClaudeFeature? = nil) {
        self.feature = feature
        self.system = system
        self.messages = messages
        self.effort = effort
        self.maxTokens = maxTokens
        self.schema = schema
    }

    /// A single question: the volatile part (the email) goes last, after the cached system prompt.
    init(system: [String] = [], user: String, effort: ClaudeEffort = .medium, maxTokens: Int? = nil, schema: JSONValue? = nil,
         feature: ClaudeFeature? = nil) {
        self.init(system: system, messages: [ClaudeMessage(role: .user, text: user)],
                  effort: effort, maxTokens: maxTokens, schema: schema, feature: feature)
    }
}

nonisolated struct ClaudeMessage: Sendable, Equatable, Encodable {
    enum Role: String, Encodable, Sendable { case user, assistant }
    let role: Role
    let text: String

    private enum CodingKeys: String, CodingKey { case role, content }
    private struct Text: Encodable { let type = "text"; let text: String }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode([Text(text: text)], forKey: .content)
    }
}

/// The finished reply. `text` holds only what the model that finished the turn wrote.
nonisolated struct ClaudeReply: Sendable, Equatable {
    let text: String
    /// The model that served the turn; differs from the requested one after a server-side fallback.
    let model: String
    let stopReason: String
    var usage = ClaudeUsage()
}

nonisolated struct ClaudeUsage: Sendable, Equatable, Decodable {
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadInputTokens = 0
    var cacheCreationInputTokens = 0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens", outputTokens = "output_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens", cacheCreationInputTokens = "cache_creation_input_tokens"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        cacheReadInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheReadInputTokens) ?? 0
        cacheCreationInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheCreationInputTokens) ?? 0
    }
}

/// Progress of a streamed reply.
nonisolated enum ClaudeStreamUpdate: Sendable, Equatable {
    /// Everything written so far. Starts over (shorter) if the server switched to a fallback model mid-reply.
    case text(String)
    case finished(ClaudeReply)
}

nonisolated enum ClaudeError: Error, Equatable, LocalizedError {
    case disabled
    case missingAPIKey
    /// The mail carries a label the user excluded from Claude.
    case excludedLabel(String)
    /// Some labels are excluded, and nobody can say whether this mail carries one of them.
    case unknownLabels
    case refused(category: String?)
    /// Hit max_tokens; the partial text is not a finished answer.
    case truncated(partial: String)
    case invalidRequest(String)
    case authentication
    case spendLimitReached
    case rateLimited
    case unavailable(status: Int)
    case invalidResponse
    /// The Claude Code helper script is not installed in Postie's Application Scripts folder.
    case helperMissing
    /// Claude Code ran but did not answer; the message is what it said.
    case helperFailed(String)

    var errorDescription: String? {
        switch self {
        case .disabled: String(localized: "Claude is turned off in Settings.")
        case .missingAPIKey: String(localized: "Add your Claude API key in Settings > Claude.")
        case .excludedLabel(let label): String(localized: "Mail labeled “\(label)” is never sent to Claude.")
        case .unknownLabels: String(localized: "Postie cannot tell whether this text contains mail with a label you excluded from Claude, so nothing was sent.")
        case .refused: String(localized: "Claude declined this request.")
        case .truncated: String(localized: "Claude’s answer was cut off.")
        case .invalidRequest(let message): String(localized: "Claude could not process the request: \(message)")
        case .authentication: String(localized: "Claude did not accept the API key.")
        case .spendLimitReached: String(localized: "Your Claude API spend limit is reached.")
        case .rateLimited: String(localized: "Claude is busy. Try again in a moment.")
        case .unavailable: String(localized: "Claude is not available right now. Try again later.")
        case .invalidResponse: String(localized: "Claude sent an answer Postie could not read.")
        case .helperMissing: String(localized: "Install the Claude Code helper in Settings > Claude.")
        case .helperFailed(let message): String(localized: "Claude Code did not answer: \(message)")
        }
    }
}

// MARK: - Wire format

/// The JSON body sent to POST /v1/messages.
nonisolated struct ClaudeWireRequest: Encodable {
    struct SystemBlock: Encodable {
        struct CacheControl: Encodable { let type = "ephemeral" }
        let type = "text"
        let text: String
        let cacheControl: CacheControl?
        enum CodingKeys: String, CodingKey { case type, text, cacheControl = "cache_control" }
    }
    struct OutputConfig: Encodable {
        struct Format: Encodable { let type = "json_schema"; let schema: JSONValue }
        let effort: ClaudeEffort
        let format: Format?
    }

    let model: String
    let maxTokens: Int
    let system: [SystemBlock]?
    let messages: [ClaudeMessage]
    let outputConfig: OutputConfig
    /// Server-side fallback: a declined request is re-run on Anthropic's recommended model for that refusal category.
    /// Nil (left out) for models without one, such as Haiku.
    let fallbacks: String?
    let stream: Bool?

    enum CodingKeys: String, CodingKey {
        case model, system, messages, fallbacks, stream
        case maxTokens = "max_tokens", outputConfig = "output_config"
    }

    init(_ request: ClaudeRequest, model: String, stream: Bool) {
        self.model = model
        fallbacks = ClaudeModelOption.matching(model)?.supportsServerFallback == false ? nil : "default"
        maxTokens = request.maxTokens ?? (stream ? 64_000 : 16_000)
        system = request.system.isEmpty ? nil : request.system.enumerated().map { index, text in
            SystemBlock(text: text, cacheControl: index == request.system.count - 1 ? SystemBlock.CacheControl() : nil)
        }
        messages = request.messages
        outputConfig = OutputConfig(effort: request.effort, format: request.schema.map { OutputConfig.Format(schema: $0) })
        self.stream = stream ? true : nil
    }
}

nonisolated struct ClaudeWireBlock: Decodable, Sendable {
    let type: String
    let text: String?
}

nonisolated struct ClaudeWireStopDetails: Decodable, Sendable {
    let category: String?
}

nonisolated struct ClaudeWireMessage: Decodable, Sendable {
    let model: String
    let content: [ClaudeWireBlock]
    let stopReason: String?
    let stopDetails: ClaudeWireStopDetails?
    let usage: ClaudeUsage?

    enum CodingKeys: String, CodingKey {
        case model, content, usage
        case stopReason = "stop_reason", stopDetails = "stop_details"
    }
}

nonisolated struct ClaudeWireError: Decodable, Sendable {
    struct Body: Decodable, Sendable {
        struct Details: Decodable, Sendable {
            let errorCode: String?
            enum CodingKeys: String, CodingKey { case errorCode = "error_code" }
        }
        let type: String?
        let message: String?
        let details: Details?
    }
    let error: Body
}

nonisolated enum ClaudeReplyText {
    /// Text written by the model that finished the turn. After a mid-reply fallback the declined partial
    /// stays in `content` before a `fallback` block; it is not part of the answer.
    static func finalText(_ blocks: [ClaudeWireBlock]) -> String {
        let start = (blocks.lastIndex { $0.type == "fallback" }).map { $0 + 1 } ?? 0
        return blocks[start...].filter { $0.type == "text" }.compactMap(\.text).joined()
    }

    /// Turns a finished message into a reply, or the error its stop reason means. Always check before reading content.
    static func reply(from message: ClaudeWireMessage) throws -> ClaudeReply {
        let text = finalText(message.content)
        switch message.stopReason {
        case "end_turn", "stop_sequence":
            return ClaudeReply(text: text, model: message.model, stopReason: message.stopReason ?? "", usage: message.usage ?? ClaudeUsage())
        case "refusal":
            throw ClaudeError.refused(category: message.stopDetails?.category)
        case "max_tokens":
            throw ClaudeError.truncated(partial: text)
        default:
            throw ClaudeError.invalidResponse
        }
    }
}
