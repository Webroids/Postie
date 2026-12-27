import Foundation
import Testing
@testable import Postie

@Suite("Which mail may go to Claude")
@MainActor
struct ClaudeMailGateTests {
    /// Plays Gmail's label list and counts how often it is asked.
    final class Labels {
        var lists: [String: [GmailLabel]] = [
            "a": [GmailLabel(id: "Label_42", name: "Finance", type: "user"), GmailLabel(id: "Label_1", name: "Friends", type: "user")],
            // The same ID means something else in another account.
            "b": [GmailLabel(id: "Label_42", name: "Travel", type: "user")]
        ]
        var fails = false
        private(set) var loads: [String] = []

        func load(_ accountID: String) throws -> [GmailLabel] {
            loads.append(accountID)
            if fails { throw GmailError.http(503) }
            return lists[accountID] ?? []
        }
    }

    func make(excluding labels: [String] = ["finance"], enabled: Bool = true) -> (ClaudeMailGate, Labels) {
        let settings = ClaudeSettings(defaults: UserDefaults(suiteName: "postie-gate-\(UUID().uuidString)")!, keyStore: MemoryClaudeKeyStore(),
                                      makeCodeEngine: { FakeClaudeEngine() }, checkHelper: { .installed })
        settings.isEnabled = enabled
        labels.forEach(settings.addExcludedLabel)
        let gmail = Labels()
        return (ClaudeMailGate(settings: settings) { try gmail.load($0) }, gmail)
    }

    @Test func matchesLabelNamesPerAccount() async throws {
        let (gate, gmail) = make()
        #expect(try await !gate.allows(labelIDs: ["INBOX", "Label_42"], accountID: "a"))
        #expect(try await gate.allows(labelIDs: ["INBOX", "Label_1"], accountID: "a"))
        #expect(try await gate.allows(labelIDs: ["INBOX", "Label_42"], accountID: "b"))
        // Asked once per account.
        #expect(gmail.loads == ["a", "b"])
    }

    @Test func nothingPassesWhileLabelsCannotBeLoaded() async throws {
        let (gate, gmail) = make()
        gmail.fails = true
        await #expect(throws: GmailError.http(503)) { try await gate.allows(labelIDs: ["Label_42"], accountID: "a") }
        await #expect(throws: GmailError.http(503)) { _ = try await gate.engine(forThreads: [("a", ["Label_1"])]) }
        // A failure is not remembered as "no labels".
        gmail.fails = false
        #expect(try await !gate.allows(labelIDs: ["Label_42"], accountID: "a"))
    }

    @Test func withoutExcludedLabelsGmailIsNotAsked() async throws {
        let (gate, gmail) = make(excluding: [])
        gmail.fails = true
        #expect(try await gate.allows(labelIDs: ["Label_42"], accountID: "a"))
        _ = try await gate.engine(forThreads: [("a", ["Label_42"])])
        #expect(gmail.loads.isEmpty)
    }

    @Test func oneExcludedThreadBlocksTheRequest() async throws {
        let (gate, _) = make()
        _ = try await gate.engine(forThreads: [("a", ["Label_1"]), ("b", ["Label_42"])])
        await #expect(throws: ClaudeError.excludedLabel("Finance")) {
            _ = try await gate.engine(forThreads: [("a", ["Label_1"]), ("a", ["Label_42"])])
        }
    }

    @Test func aLabelCreatedAfterTheListWasLoadedIsLookedUpAgain() async throws {
        let (gate, gmail) = make()
        #expect(try await gate.allows(labelIDs: ["Label_1"], accountID: "a"))
        // Someone creates a second excluded label in Gmail while the same piece of work is still running.
        gmail.lists["a"]?.append(GmailLabel(id: "Label_77", name: "finance", type: "user"))
        #expect(try await !gate.allows(labelIDs: ["INBOX", "Label_77"], accountID: "a"))
        #expect(gmail.loads == ["a", "a"])
    }

    @Test func aLabelNobodyKnowsIsRefused() async throws {
        let (gate, gmail) = make()
        #expect(try await !gate.allows(labelIDs: ["INBOX", "Label_88"], accountID: "a"))
        await #expect(throws: ClaudeError.self) { _ = try await gate.engine(forThreads: [("a", ["Label_88"])]) }
        // Other mail still passes, and Gmail is not asked over and over.
        #expect(try await gate.allows(labelIDs: ["INBOX", "Label_1"], accountID: "a"))
        #expect(gmail.loads.count <= 2)
    }

    @Test func givesNoClientWhileClaudeIsOff() async {
        let (gate, _) = make(enabled: false)
        await #expect(throws: ClaudeError.disabled) { _ = try await gate.engine(forThreads: []) }
    }

    @Test func chatChecksEveryThreadThePromptRepeats() throws {
        func bubble(_ index: Int, thread: String) -> ChatBubble {
            ChatBubble(id: "\(index)", accountID: "a", threadID: thread, isMine: false, text: "Text", date: Date(timeIntervalSince1970: Double(index)))
        }
        var transcript = ChatModel.Transcript()
        // The oldest bubble is beyond what the prompt repeats.
        transcript.bubbles = [bubble(0, thread: "old")] + (1...7).map { bubble($0, thread: "salary") } + [bubble(8, thread: "coffee")]
        transcript.labelIDs = [
            ConversationKey(accountID: "a", threadID: "old"): ["Label_9"],
            ConversationKey(accountID: "a", threadID: "salary"): ["Label_42"],
            ConversationKey(accountID: "a", threadID: "coffee"): ["INBOX"]
        ]
        let threads = try #require(transcript.promptThreads)
        #expect(Set(threads.map(\.labelIDs)) == [["Label_42"], ["INBOX"]])

        // A thread whose labels are unknown is no reason to guess.
        transcript.labelIDs[ConversationKey(accountID: "a", threadID: "salary")] = nil
        #expect(transcript.promptThreads == nil)
    }
}
