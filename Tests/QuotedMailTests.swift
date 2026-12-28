import Foundation
import Testing
@testable import Postie

/// A Gmail account with one draft in it that another mail app wrote.
actor ForeignDraftAPI: GmailReading, GmailDrafting {
    let thread: GmailConversation
    let content: GmailDraftContent

    init(text: String, html: String? = nil, subject: String = "Fwd: Salary", isReply: Bool = false, original: GmailMessage? = nil) {
        let draft = AutoDraftFixtures.message("draft", from: AutoDraftFixtures.me, labels: ["DRAFT"], body: text)
        thread = GmailConversation(id: "drafted", subject: subject, messages: [original, draft].compactMap(\.self))
        content = GmailDraftContent(ref: GmailDraftRef(id: "d1", messageID: "draft", threadID: "drafted"), subject: subject,
                                    to: "sophie@example.com", cc: "", bcc: "", text: text, html: html, attachments: [], isReply: isReply)
    }

    func mailbox(_ mailbox: Mailbox, pageToken: String?) async throws -> GmailPage {
        GmailPage(conversations: mailbox == .drafts ? [thread] : [], nextPageToken: nil)
    }
    func conversation(id: String) async throws -> GmailConversation { thread }
    func unreadInboxCount() async throws -> Int { 0 }
    func saveDraft(_ message: OutgoingMessage, draftID: String?) async throws -> GmailDraftRef { content.ref }
    func sendDraft(_ message: OutgoingMessage, draftID: String) async throws {}
    func deleteDraft(id: String) async throws {}
    func draftCount() async throws -> Int { 1 }
    func draftID(forMessage messageID: String) async throws -> String? { "d1" }
    func draftContent(id: String) async throws -> GmailDraftContent { content }
}

@Suite("Write with Claude and quoted mail", .timeLimit(.minutes(1)))
@MainActor
struct QuotedMailTests {
    nonisolated static let secret = "Your new salary is 1234"

    /// Labels per thread as Gmail would answer, and which threads were asked for.
    final class Gmail {
        var labels: [String: Set<String>] = ["salary": ["INBOX", "Label_42"], "coffee": ["INBOX", "Label_1"], "drafted": ["INBOX", "DRAFT"]]
        private(set) var asked: [ConversationKey] = []

        func labels(of key: ConversationKey) throws -> Set<String> {
            asked.append(key)
            // A thread belongs to one account; the other one does not know it.
            guard key.accountID == "a", let found = labels[key.threadID] else { throw GmailError.http(404) }
            return found
        }
    }

    let gmail = Gmail()

    func engine(for draft: ComposeDraft, excluding labels: [String] = ["Finance"]) async throws -> any ClaudeEngine {
        let settings = ClaudeSettings(defaults: UserDefaults(suiteName: "postie-quoted-\(UUID().uuidString)")!, keyStore: MemoryClaudeKeyStore(),
                                      makeCodeEngine: { FakeClaudeEngine() }, checkHelper: { .installed })
        settings.isEnabled = true
        labels.forEach(settings.addExcludedLabel)
        let gate = ClaudeMailGate(settings: settings) { _ in
            [GmailLabel(id: "Label_42", name: "Finance", type: "user"), GmailLabel(id: "Label_1", name: "Friends", type: "user")]
        }
        return try await ClaudeWriter.engine(for: draft, gate: gate) { try gmail.labels(of: $0) }
    }

    /// The draft that Reply or Forward opens for this mail.
    func respond(_ kind: ComposeKind, to threadID: String, html: String? = nil) async throws -> ComposeDraft {
        var message = AutoDraftFixtures.message(threadID + "-m", body: Self.secret)
        message.htmlBody = html
        let api = HubAPI([GmailConversation(id: threadID, subject: "Salary", messages: [message])])
        let hub = await MailHubTests().makeHub(["a": api, "b": HubAPI([])])
        let model = InboxModel(hub: hub)
        let key = ConversationKey(accountID: "a", threadID: threadID)
        model.select(key)
        await hub.select(key)
        model.respond(kind)
        return try #require(model.composer)
    }

    func openDraft(_ api: ForeignDraftAPI) async throws -> ComposeDraft {
        let hub = await MailHubTests().makeHub(["a": api])
        hub.changeMailbox(.drafts)
        await hub.refresh()
        return try #require(try await hub.openDraft(ConversationKey(accountID: "a", threadID: "drafted")))
    }

    // MARK: Forwards from Postie

    @Test("A stray closing tag puts forwarded mail outside the quote, so its labels have to be checked")
    func strayClosingTag() async throws {
        var draft = try await respond(.forward, to: "salary", html: "<div>Hello</div></div><div>\(Self.secret)</div>")
        let harness = EditorHarness(html: try #require(draft.html))
        await harness.waitUntilReady()
        draft.ownText = try await harness.snapshot().ownText
        // This is what Claude would be asked to rewrite.
        #expect(draft.ownText?.contains(Self.secret) == true)
        await #expect(throws: ClaudeError.excludedLabel("Finance")) { _ = try await engine(for: draft) }
    }

    @Test("A forward keeps its source when it is saved, reopened or sent from another account")
    func forwardKeepsItsSource() async throws {
        var draft = try await respond(.forward, to: "salary")
        draft.accountID = "b"
        let reopened = try JSONDecoder().decode(ComposeDraft.self, from: JSONEncoder().encode(draft))
        await #expect(throws: ClaudeError.excludedLabel("Finance")) { _ = try await engine(for: reopened) }
        #expect(gmail.asked == [ConversationKey(accountID: "a", threadID: "salary")])
        // It still starts a conversation of its own.
        #expect(reopened.gmailThreadID == nil)
    }

    @Test("Forwards and replies of mail without an excluded label still work", arguments: [ComposeKind.forward, .reply, .replyAll])
    func allowedMail(kind: ComposeKind) async throws {
        _ = try await engine(for: try await respond(kind, to: "coffee"))
        #expect(gmail.asked == [ConversationKey(accountID: "a", threadID: "coffee")])
    }

    // MARK: Drafts from another mail app

    @Test("A forward another app started names no source, so nothing is sent", arguments: [
        nil,
        "<div>See below</div><blockquote type=\"cite\">Begin forwarded message:<br>\(secret)</blockquote>",
        "<div>See below</div><div>-----Original Message-----<br>\(secret)</div>"
    ])
    func foreignForward(html: String?) async throws {
        let text = "See below\n\nBegin forwarded message:\n\n\(Self.secret)"
        for subject in ["Fwd: Salary", "WG: Lohn", "Salary"] {
            let draft = try await openDraft(ForeignDraftAPI(text: text, html: html, subject: subject))
            await #expect(throws: ClaudeError.self) { _ = try await engine(for: draft) }
        }
    }

    @Test("A reply whose original is not in the thread names no source either")
    func replyWithoutOriginal() async throws {
        let draft = try await openDraft(ForeignDraftAPI(text: "Yes\n\n> \(Self.secret)", subject: "Re: Salary", isReply: true))
        await #expect(throws: ClaudeError.self) { _ = try await engine(for: draft) }
    }

    @Test("A reply draft in its original's thread follows that thread's labels")
    func replyWithOriginal() async throws {
        let api = ForeignDraftAPI(text: "Yes", subject: "Re: Salary", isReply: true, original: AutoDraftFixtures.message("original"))
        let draft = try await openDraft(api)
        _ = try await engine(for: draft)
        gmail.labels["drafted"] = ["INBOX", "DRAFT", "Label_42"]
        await #expect(throws: ClaudeError.excludedLabel("Finance")) { _ = try await engine(for: draft) }
    }

    @Test("A forward an older Postie saved on this Mac names no source")
    func olderSavedForward() async throws {
        let old = ComposeDraft(subject: "Fwd: Salary", body: Self.secret, accountID: "a", kind: .forward)
        await #expect(throws: ClaudeError.self) { _ = try await engine(for: old) }
    }

    @Test("Without excluded labels an unknown source is no reason to refuse")
    func nothingExcluded() async throws {
        let draft = try await openDraft(ForeignDraftAPI(text: Self.secret))
        _ = try await engine(for: draft, excluding: [])
        #expect(gmail.asked.isEmpty)
    }

    // MARK: New messages

    @Test("A new message quotes nothing, also after it was saved or taken back from the outbox")
    func newMessage() async throws {
        let hub = await MailHubTests().makeHub(["a": HubAPI([])])
        let model = InboxModel(hub: hub)
        model.newMessage()
        let draft = try #require(model.composer)
        _ = try await engine(for: draft)
        _ = try await engine(for: try JSONDecoder().decode(ComposeDraft.self, from: JSONEncoder().encode(draft)))

        // No such account is connected, so the message stays in the outbox.
        try await hub.outbox.enqueue(draft, accountID: "gone")
        let id = try #require(hub.outbox.items.first?.id)
        let taken = try #require(try await hub.editOutboxItem(ConversationKey(accountID: "gone", threadID: id)))
        _ = try await engine(for: taken)
        #expect(gmail.asked.isEmpty)
    }
}
