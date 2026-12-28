import Foundation
import Testing
@testable import Postie

/// Replies sent from a chat field instead of the composer.
@Suite("Reply with ready text", .timeLimit(.minutes(1)))
@MainActor
struct TextReplyTests {
    typealias F = AutoDraftFixtures

    @Test func goesOutInTheThreadFromTheAccountThatHasTheMail() async throws {
        let a = HubAPI([]), b = HubAPI([])
        let hub = await MailHubTests().makeHub(["a": a, "b": b], order: ["a", "b"])
        #expect(hub.defaultSendingAccount?.id == "a")

        try await hub.sendReply("Thursday works.", to: F.thread("t1", [F.message("m1", body: "Coffee on Thursday at 10?")]), accountID: "b")
        while hub.outbox.items.count > 0 { try await Task.sleep(for: .milliseconds(10)) }

        #expect(await a.sent.isEmpty)
        let sent = try #require(await b.sent.first)
        #expect(sent.from == "b@example.com")
        #expect(sent.to == "james@example.com")
        #expect(sent.threadID == "t1")
        #expect(sent.subject.hasPrefix("Re: "))
        #expect(sent.body.hasPrefix("Thursday works.\n\nOn "))
        #expect(sent.body.hasSuffix("> Coffee on Thursday at 10?"))
    }

    @Test func failsWhenTheAccountIsGone() async {
        let a = HubAPI([])
        let hub = await MailHubTests().makeHub(["a": a])
        await #expect(throws: GmailError.self) { try await hub.sendReply("Hi", to: F.thread(), accountID: "gone") }
        #expect(await a.sent.isEmpty && hub.outbox.items.isEmpty)
    }
}
