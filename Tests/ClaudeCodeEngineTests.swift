import Foundation
import Testing
@testable import Postie

/// Plays the helper script: records what Postie passed and prints scripted stream-json lines.
final class FakeHelperRunner: ClaudeHelperRunning, @unchecked Sendable {
    private let lines: [String]
    private let failure: ClaudeError?
    private(set) var arguments: [String] = []
    private(set) var input = ""

    init(_ lines: [String], failure: ClaudeError? = nil) {
        self.lines = lines
        self.failure = failure
    }

    func run(arguments: [String], input: Data) -> AsyncThrowingStream<String, Error> {
        self.arguments = arguments
        self.input = String(decoding: input, as: UTF8.self)
        return AsyncThrowingStream { continuation in
            if let failure { continuation.finish(throwing: failure); return }
            lines.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }
}

nonisolated enum ClaudeCodeFixtures {
    static let initLine = #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[],"model":"claude-opus-5-5"}"#

    /// Claude Code wraps each API event in a `stream_event` line.
    static func wrapped(_ sse: [String]) -> [String] {
        sse.filter { $0.hasPrefix("data: ") }.map { #"{"type":"stream_event","event":\#($0.dropFirst(6)),"session_id":"s"}"# }
    }

    static func result(_ text: String, stopReason: String = "end_turn", isError: Bool = false, apiStatus: String = "null",
                       structured: String? = nil) -> String {
        let structuredField = structured.map { #","structured_output":\#($0)"# } ?? ""
        let escaped = text.replacingOccurrences(of: "\"", with: "\\\"")
        return #"{"type":"result","subtype":"\#(isError ? "error" : "success")","is_error":\#(isError),"result":"\#(escaped)","stop_reason":"\#(stopReason)","api_error_status":\#(apiStatus)\#(structuredField)}"#
    }
}

@Suite("Claude Code engine")
struct ClaudeCodeEngineTests {
    @Test func passesModelEffortAndSystemPromptAndSendsMailOnStdin() async throws {
        let runner = FakeHelperRunner([ClaudeCodeFixtures.initLine]
            + ClaudeCodeFixtures.wrapped(ClaudeFixtures.events(["Hi"])) + [ClaudeCodeFixtures.result("Hi")])
        let reply = try await ClaudeCodeEngine(runner: runner)
            .send(ClaudeRequest(system: ["You draft replies.", "Style: short."], user: "The email body", effort: .low))

        #expect(reply.text == "Hi")
        #expect(runner.arguments == ["--model", "claude-opus-5-5", "--effort", "low",
                                     "--system-prompt", "You draft replies.\n\nStyle: short."])
        // The mail goes on stdin, never into the arguments other processes can see.
        #expect(runner.input == "The email body")
    }

    @Test func alwaysReplacesClaudeCodesCodingPrompt() async throws {
        let runner = FakeHelperRunner(ClaudeCodeFixtures.wrapped(ClaudeFixtures.events(["OK"])) + [ClaudeCodeFixtures.result("OK")])
        _ = try await ClaudeCodeEngine(runner: runner).send(ClaudeRequest(user: "Hello"))
        let index = try #require(runner.arguments.firstIndex(of: "--system-prompt"))
        #expect(runner.arguments[index + 1] == ClaudeCodeEngine.defaultSystemPrompt)
    }

    @Test func streamsText() async throws {
        let runner = FakeHelperRunner(ClaudeCodeFixtures.wrapped(ClaudeFixtures.events(["Dear ", "Sam"])) + [ClaudeCodeFixtures.result("Dear Sam")])
        var texts: [String] = []
        var final: ClaudeReply?
        for try await update in ClaudeCodeEngine(runner: runner).stream(ClaudeRequest(user: "Draft")) {
            switch update {
            case .text(let text): texts.append(text)
            case .finished(let reply): final = reply
            }
        }
        #expect(texts.contains("Dear "))
        #expect(final?.text == "Dear Sam")
    }

    @Test func structuredOutputComesFromTheResultLine() async throws {
        struct Chips: Decodable, Equatable { let replies: [String] }
        let runner = FakeHelperRunner([ClaudeCodeFixtures.result("", stopReason: "tool_use", structured: #"{"replies":["Yes","No"]}"#)])
        let schema: JSONValue = ["type": "object", "properties": ["replies": ["type": "array", "items": ["type": "string"]]],
                                 "required": ["replies"], "additionalProperties": false]
        let chips = try await ClaudeCodeEngine(runner: runner).decode(Chips.self, from: ClaudeRequest(user: "Mail", effort: .low, schema: schema))
        #expect(chips == Chips(replies: ["Yes", "No"]))

        let index = try #require(runner.arguments.firstIndex(of: "--json-schema"))
        let sent = try JSONDecoder().decode(JSONValue.self, from: Data(runner.arguments[index + 1].utf8))
        #expect(sent == schema)
    }

    @Test(arguments: [
        (ClaudeCodeFixtures.result("Not logged in · Please run /login", isError: true), ClaudeError.helperFailed("Not logged in · Please run /login")),
        (ClaudeCodeFixtures.result("limit", isError: true, apiStatus: "429"), .rateLimited),
        (ClaudeCodeFixtures.result("bad key", isError: true, apiStatus: "401"), .authentication),
        (ClaudeCodeFixtures.result("overloaded", isError: true, apiStatus: "529"), .unavailable(status: 529)),
        (ClaudeCodeFixtures.result("", stopReason: "refusal"), .refused(category: nil))
    ])
    func turnsFailuresIntoErrors(resultLine: String, expected: ClaudeError) async throws {
        let runner = FakeHelperRunner([ClaudeCodeFixtures.initLine, resultLine])
        await #expect(throws: expected) { try await ClaudeCodeEngine(runner: runner).send(ClaudeRequest(user: "Hello")) }
    }

    @Test func refusalInTheStreamIsAnError() async throws {
        let runner = FakeHelperRunner(ClaudeCodeFixtures.wrapped(ClaudeFixtures.events(["Half"], stopReason: "refusal"))
            + [ClaudeCodeFixtures.result("Half")])
        await #expect(throws: ClaudeError.refused(category: nil)) { try await ClaudeCodeEngine(runner: runner).send(ClaudeRequest(user: "Hello")) }
    }

    @Test func endWithoutResultIsAnError() async throws {
        let runner = FakeHelperRunner(Array(ClaudeCodeFixtures.wrapped(ClaudeFixtures.events(["Half"])).prefix(3)))
        await #expect(throws: ClaudeError.helperFailed("Claude Code stopped without an answer.")) {
            try await ClaudeCodeEngine(runner: runner).send(ClaudeRequest(user: "Hello"))
        }
    }

    @Test func missingHelperIsReported() async throws {
        let runner = FakeHelperRunner([], failure: .helperMissing)
        await #expect(throws: ClaudeError.helperMissing) { try await ClaudeCodeEngine(runner: runner).send(ClaudeRequest(user: "Hello")) }
    }

    @Test func conversationBecomesOnePrompt() {
        let prompt = ClaudeCodeEngine.prompt(for: [
            ClaudeMessage(role: .user, text: "Draft a reply"),
            ClaudeMessage(role: .assistant, text: "Dear Sam"),
            ClaudeMessage(role: .user, text: "Shorter")
        ])
        #expect(prompt == "User: Draft a reply\n\nAssistant: Dear Sam\n\nUser: Shorter")
    }
}

/// Runs the installed helper for real, through the App Sandbox. Uses the Mac's Claude subscription, so it only runs
/// when asked: `TEST_RUNNER_POSTIE_LIVE_CLAUDE=1 xcodebuild test -only-testing:PostieTests/ClaudeCodeLiveTests`.
@Suite("Claude Code live", .enabled(if: ProcessInfo.processInfo.environment["POSTIE_LIVE_CLAUDE"] == "1"), .timeLimit(.minutes(2)))
struct ClaudeCodeLiveTests {
    @Test func helperAnswersThroughTheSandbox() async throws {
        #expect(ClaudeCodeHelper.status() == .installed)
        let reply = try await ClaudeCodeEngine().send(ClaudeRequest(user: "Reply with the single word OK.", effort: .low))
        #expect(reply.text.contains("OK"))
    }
}

extension ClaudeCodeLiveTests {
    @Test func autoDraftDecisionsMakeSense() async throws {
        let engine = ClaudeCodeEngine()
        func decide(_ body: String, from: String, name: String) async throws -> AutoDraftPolicy.Decision {
            let thread = GmailConversation(id: "live", subject: "Hallo", messages: [
                GmailMessage(id: "m", senderName: name, senderEmail: from, recipient: "alex@example.com", cc: "",
                             date: .now, snippet: "", body: body, labelIDs: ["INBOX", "UNREAD"])
            ])
            let request = ClaudeRequest(system: [AutoDraftPolicy.systemPrompt],
                                        user: AutoDraftPolicy.prompt(for: thread, accountEmail: "alex@example.com", accountName: "Alex"),
                                        effort: .medium, schema: AutoDraftPolicy.schema)
            return try await engine.decode(AutoDraftPolicy.Decision.self, from: request)
        }
        let question = try await decide("Hoi Alex\n\nHast du am Donnerstag um 10 Zeit für einen Kaffee?\n\nGruss\nJames",
                                        from: "james@example.com", name: "James Wilson")
        #expect(question.needsReply)
        #expect(question.reply.contains("Donnerstag") || question.reply.lowercased().contains("kaffee"))
        print("LIVE question:", question)

        let receipt = try await decide("Vielen Dank für Ihre Bestellung #4411. Ihre Zahlung von CHF 42.00 ist eingegangen.",
                                       from: "orders@shop.example", name: "Shop")
        #expect(!receipt.needsReply)
        print("LIVE receipt:", receipt)
    }
}

extension ClaudeCodeLiveTests {
    @Test func chatSuggestionsAreShortAndVaried() async throws {
        let bubbles = [
            ChatBubble(id: "1", accountID: "a", threadID: "t", isMine: true, text: "Bist du nächste Woche in Zürich?", date: .now.addingTimeInterval(-3600)),
            ChatBubble(id: "2", accountID: "a", threadID: "t", isMine: false, text: "Ja! Hättest du am Donnerstag um 10 Zeit für einen Kaffee?", date: .now)
        ]
        let request = ClaudeRequest(system: [ChatSuggestionPrompt.system], user: ChatSuggestionPrompt.prompt(bubbles, name: "James"),
                                    effort: .low, schema: ChatSuggestionPrompt.schema)
        let result = try await ClaudeCodeEngine().decode(ChatSuggestionPrompt.Result.self, from: request)
        #expect(result.replies.count == 3)
        #expect(result.replies.allSatisfy { $0.split(separator: " ").count <= 10 })
        print("LIVE chips:", result.replies)
    }
}
