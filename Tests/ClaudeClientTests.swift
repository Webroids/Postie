import Foundation
import Testing
@testable import Postie

/// Plays the Claude API: answers each request with the next scripted response.
actor FakeClaudeTransport: ClaudeTransport {
    enum Step: Sendable {
        case json(Int, String, headers: [String: String] = [:])
        case events(Int, [String], headers: [String: String] = [:])
        case offline
    }

    private var steps: [Step]
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps }

    private func next(_ request: URLRequest) throws -> Step {
        requests.append(request)
        guard !steps.isEmpty else { Issue.record("Unexpected request \(request.url!)"); throw URLError(.badServerResponse) }
        let step = steps.removeFirst()
        if case .offline = step { throw URLError(.notConnectedToInternet) }
        return step
    }

    func send(_ request: URLRequest) async throws -> ClaudeHTTPResponse {
        switch try next(request) {
        case .json(let status, let body, let headers): return ClaudeHTTPResponse(statusCode: status, headers: headers, data: Data(body.utf8))
        case .events(let status, let lines, let headers): return ClaudeHTTPResponse(statusCode: status, headers: headers, data: Data(lines.joined().utf8))
        case .offline: throw URLError(.notConnectedToInternet)
        }
    }

    func stream(_ request: URLRequest) async throws -> ClaudeHTTPStream {
        let lines: [String]
        let status: Int
        let headers: [String: String]
        switch try next(request) {
        case .json(let code, let body, let head): (status, lines, headers) = (code, [body], head)
        case .events(let code, let body, let head): (status, lines, headers) = (code, body, head)
        case .offline: throw URLError(.notConnectedToInternet)
        }
        return ClaudeHTTPStream(statusCode: status, headers: headers, lines: AsyncThrowingStream { continuation in
            lines.forEach { continuation.yield($0) }
            continuation.finish()
        })
    }

    func bodyData(_ index: Int = 0) -> Data { requests[index].httpBody ?? Data() }
}

nonisolated func jsonObject(_ data: Data) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data) as! [String: Any]
}

nonisolated enum ClaudeFixtures {
    static func message(_ blocks: String = #"{"type":"text","text":"Hello"}"#, stopReason: String = "end_turn",
                        stopDetails: String = "null", model: String = "claude-opus-5-5") -> String {
        #"{"id":"msg_1","type":"message","role":"assistant","model":"\#(model)","content":[\#(blocks)],"stop_reason":"\#(stopReason)","stop_details":\#(stopDetails),"usage":{"input_tokens":12,"output_tokens":3,"cache_read_input_tokens":8}}"#
    }

    static func error(_ type: String, _ message: String = "nope", errorCode: String? = nil) -> String {
        let details = errorCode.map { #","details":{"error_code":"\#($0)"}"# } ?? ""
        return #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"\#(details)}}"#
    }

    /// SSE lines for a reply streamed in `chunks`.
    static func events(_ chunks: [String], stopReason: String = "end_turn", model: String = "claude-opus-5-5") -> [String] {
        var lines = event("message_start", #"{"type":"message_start","message":{"id":"msg_1","model":"\#(model)","content":[],"usage":{"input_tokens":10,"output_tokens":1}}}"#)
        lines += event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
        lines += event("ping", #"{"type":"ping"}"#)
        for chunk in chunks {
            lines += event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(chunk)"}}"#)
        }
        lines += event("content_block_stop", #"{"type":"content_block_stop","index":0}"#)
        lines += event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"\#(stopReason)"},"usage":{"output_tokens":7}}"#)
        lines += event("message_stop", #"{"type":"message_stop"}"#)
        return lines
    }

    static func event(_ name: String, _ data: String) -> [String] { ["event: \(name)", "data: \(data)", ""] }
}

@Suite("Claude API client", .timeLimit(.minutes(1)))
struct ClaudeClientTests {
    func client(_ transport: FakeClaudeTransport, key: String = "sk-ant-test") -> ClaudeClient {
        ClaudeClient(transport: transport, retryDelays: [0, 0]) { key }
    }

    @Test func sendsTheDocumentedRequestShape() async throws {
        let transport = FakeClaudeTransport([.json(200, ClaudeFixtures.message())])
        _ = try await client(transport).send(ClaudeRequest(system: ["You draft replies.", "Style: short."], user: "The email", effort: .low))

        let request = try #require(await transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")

        let body = try jsonObject(await transport.bodyData())
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["max_tokens"] as? Int == 16_000)
        #expect(body["fallbacks"] as? String == "default")
        #expect(body["stream"] == nil)
        #expect(body["temperature"] == nil)
        #expect(body["thinking"] == nil)
        let output = try #require(body["output_config"] as? [String: Any])
        #expect(output["effort"] as? String == "low")
        #expect(output["format"] == nil)
        // Only the last stable system block carries the cache breakpoint; the email comes after it.
        let system = try #require(body["system"] as? [[String: Any]])
        #expect(system.count == 2)
        #expect(system[0]["cache_control"] == nil)
        #expect((system[1]["cache_control"] as? [String: String])?["type"] == "ephemeral")
        let messages = try #require(body["messages"] as? [[String: Any]])
        let content = try #require(messages.first?["content"] as? [[String: String]])
        #expect(messages.first?["role"] as? String == "user")
        #expect(content == [["type": "text", "text": "The email"]])
    }

    @Test func returnsTextAndUsage() async throws {
        let transport = FakeClaudeTransport([.json(200, ClaudeFixtures.message(#"{"type":"text","text":"Hi "},{"type":"text","text":"there"}"#))])
        let reply = try await client(transport).send(ClaudeRequest(user: "Hello"))
        #expect(reply.text == "Hi there")
        #expect(reply.model == "claude-opus-5-5")
        #expect(reply.usage.inputTokens == 12)
        #expect(reply.usage.cacheReadInputTokens == 8)
    }

    @Test func keepsOnlyWhatTheFallbackModelWrote() async throws {
        let blocks = #"{"type":"text","text":"Declined part"},{"type":"fallback","from":{"model":"claude-opus-5-5"},"to":{"model":"claude-opus-5"}},{"type":"text","text":"Rescued"}"#
        let transport = FakeClaudeTransport([.json(200, ClaudeFixtures.message(blocks, model: "claude-opus-5"))])
        let reply = try await client(transport).send(ClaudeRequest(user: "Hello"))
        #expect(reply.text == "Rescued")
        #expect(reply.model == "claude-opus-5")
    }

    @Test func refusalIsAnErrorNotText() async throws {
        let transport = FakeClaudeTransport([.json(200, ClaudeFixtures.message("", stopReason: "refusal", stopDetails: #"{"type":"refusal","category":"cyber"}"#))])
        await #expect(throws: ClaudeError.refused(category: "cyber")) {
            try await client(transport).send(ClaudeRequest(user: "Hello"))
        }
    }

    @Test func cutOffAnswerIsAnError() async throws {
        let transport = FakeClaudeTransport([.json(200, ClaudeFixtures.message(stopReason: "max_tokens"))])
        await #expect(throws: ClaudeError.truncated(partial: "Hello")) {
            try await client(transport).send(ClaudeRequest(user: "Hello"))
        }
    }

    @Test func retriesRateLimitsOverloadAndDroppedConnections() async throws {
        let transport = FakeClaudeTransport([
            .json(429, ClaudeFixtures.error("rate_limit_error"), headers: ["retry-after": "0"]),
            .offline,
            .json(200, ClaudeFixtures.message())
        ])
        let reply = try await client(transport).send(ClaudeRequest(user: "Hello"))
        #expect(reply.text == "Hello")
        #expect(await transport.requests.count == 3)
    }

    @Test func givesUpAfterTheLastRetry() async throws {
        let overloaded = FakeClaudeTransport.Step.json(529, ClaudeFixtures.error("overloaded_error"))
        let transport = FakeClaudeTransport([overloaded, overloaded, overloaded])
        await #expect(throws: ClaudeError.unavailable(status: 529)) {
            try await client(transport).send(ClaudeRequest(user: "Hello"))
        }
        #expect(await transport.requests.count == 3)
    }

    @Test(arguments: [
        (FakeClaudeTransport.Step.json(400, ClaudeFixtures.error("invalid_request_error", "bad field")), ClaudeError.invalidRequest("bad field")),
        (.json(401, ClaudeFixtures.error("authentication_error")), .authentication),
        (.json(429, ClaudeFixtures.error("rate_limit_error", errorCode: "enforced_spend_limit_reached")), .spendLimitReached),
        (.json(500, ClaudeFixtures.error("api_error"), headers: ["x-should-retry": "false"]), .unavailable(status: 500))
    ])
    func failsAtOnceWhenRetryingCannotHelp(step: FakeClaudeTransport.Step, expected: ClaudeError) async throws {
        let transport = FakeClaudeTransport([step])
        await #expect(throws: expected) {
            try await client(transport).send(ClaudeRequest(user: "Hello"))
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func missingKeySendsNothing() async throws {
        let transport = FakeClaudeTransport([])
        await #expect(throws: ClaudeError.missingAPIKey) {
            try await client(transport, key: "  ").send(ClaudeRequest(user: "Hello"))
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test func decodesStructuredOutput() async throws {
        struct Chips: Decodable, Equatable { let replies: [String] }
        let json = #"{\"replies\":[\"Yes\",\"No\",\"Later\"]}"#
        let transport = FakeClaudeTransport([.json(200, ClaudeFixtures.message(#"{"type":"text","text":"\#(json)"}"#))])
        let schema: JSONValue = [
            "type": "object",
            "properties": ["replies": ["type": "array", "items": ["type": "string"]]],
            "required": ["replies"],
            "additionalProperties": false
        ]
        let chips = try await client(transport).decode(Chips.self, from: ClaudeRequest(user: "Mail", effort: .low, schema: schema))
        #expect(chips == Chips(replies: ["Yes", "No", "Later"]))

        let format = try #require((try jsonObject(await transport.bodyData())["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect((format["schema"] as? [String: Any])?["additionalProperties"] as? Bool == false)
    }

    @Test func streamsTextAndFinishes() async throws {
        let transport = FakeClaudeTransport([.events(200, ClaudeFixtures.events(["Dear ", "Sam,"]))])
        var updates: [ClaudeStreamUpdate] = []
        for try await update in client(transport).stream(ClaudeRequest(user: "Draft")) { updates.append(update) }

        #expect(updates.first == .text(""))
        #expect(updates.contains(.text("Dear ")))
        let finished = try #require(updates.last)
        guard case .finished(let reply) = finished else { Issue.record("No final reply"); return }
        #expect(reply.text == "Dear Sam,")
        #expect(reply.usage.outputTokens == 7)

        let body = try jsonObject(await transport.bodyData())
        #expect(body["stream"] as? Bool == true)
        #expect(body["max_tokens"] as? Int == 64_000)
    }

    @Test func streamStartsOverAfterMidReplyFallback() async throws {
        var lines = ClaudeFixtures.event("message_start", #"{"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1}}}"#)
        lines += ClaudeFixtures.event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
        lines += ClaudeFixtures.event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Partial"}}"#)
        lines += ClaudeFixtures.event("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"fallback"}}"#)
        lines += ClaudeFixtures.event("content_block_start", #"{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}"#)
        lines += ClaudeFixtures.event("content_block_delta", #"{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"Fresh"}}"#)
        lines += ClaudeFixtures.event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}"#)
        lines += ClaudeFixtures.event("message_stop", #"{"type":"message_stop"}"#)

        var texts: [String] = []
        var final: ClaudeReply?
        for try await update in client(FakeClaudeTransport([.events(200, lines)])).stream(ClaudeRequest(user: "Draft")) {
            switch update {
            case .text(let text): texts.append(text)
            case .finished(let reply): final = reply
            }
        }
        #expect(texts.contains("Partial"))
        #expect(texts.last == "Fresh")
        #expect(final?.text == "Fresh")
    }

    @Test func streamRetriesBeforeTheFirstEvent() async throws {
        let transport = FakeClaudeTransport([
            .json(529, ClaudeFixtures.error("overloaded_error")),
            .events(200, ClaudeFixtures.events(["OK"]))
        ])
        var final: ClaudeReply?
        for try await update in client(transport).stream(ClaudeRequest(user: "Draft")) {
            if case .finished(let reply) = update { final = reply }
        }
        #expect(final?.text == "OK")
        #expect(await transport.requests.count == 2)
    }

    @Test func streamErrorEventEndsTheStream() async throws {
        var lines = Array(ClaudeFixtures.events(["Half"]).prefix(9))
        lines += ClaudeFixtures.event("error", #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        let transport = FakeClaudeTransport([.events(200, lines)])
        await #expect(throws: ClaudeError.unavailable(status: 529)) {
            for try await _ in client(transport).stream(ClaudeRequest(user: "Draft")) {}
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func streamRefusalIsAnError() async throws {
        let transport = FakeClaudeTransport([.events(200, ClaudeFixtures.events(["Half"], stopReason: "refusal"))])
        await #expect(throws: ClaudeError.refused(category: nil)) {
            for try await _ in client(transport).stream(ClaudeRequest(user: "Draft")) {}
        }
    }

    @Test func streamThatStopsEarlyIsAnError() async throws {
        let transport = FakeClaudeTransport([.events(200, Array(ClaudeFixtures.events(["Half"]).dropLast(3)))])
        await #expect(throws: ClaudeError.invalidResponse) {
            for try await _ in client(transport).stream(ClaudeRequest(user: "Draft")) {}
        }
    }

    @Test func verifyingTheKeyLooksUpTheModel() async throws {
        let transport = FakeClaudeTransport([.json(200, #"{"id":"claude-opus-5-5","type":"model"}"#)])
        try await client(transport).verifyKey()
        let request = try #require(await transport.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models/claude-opus-5-5")
        #expect(request.httpBody == nil)
    }
}

@Suite("Claude SSE parser")
struct ClaudeSSEParserTests {
    @Test func splitsEventsOnBlankLines() {
        var parser = ClaudeSSEParser()
        let lines = [": comment", "event: ping", "data: {\"type\":\"ping\"}", "", "", "event:message_stop", "data:{}", "data:{}"]
        let events = lines.compactMap { parser.feed($0) } + [parser.finish()].compactMap { $0 }
        #expect(events == [
            ClaudeSSEEvent(name: "ping", data: #"{"type":"ping"}"#),
            ClaudeSSEEvent(name: "message_stop", data: "{}\n{}")
        ])
    }
}
