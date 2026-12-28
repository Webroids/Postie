import Foundation
import Testing
@testable import Postie

nonisolated enum AutoDraftFixtures {
    static let me = "alex@example.com"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func message(_ id: String, from: String = "james@example.com", name: String = "James Wilson",
                        labels: Set<String> = ["INBOX", "UNREAD"], body: String = "Coffee on Thursday at 10?",
                        age: TimeInterval = 3600) -> GmailMessage {
        GmailMessage(id: id, senderName: name, senderEmail: from, recipient: me, cc: "", date: now.addingTimeInterval(-age),
                     snippet: String(body.prefix(40)), body: body, labelIDs: labels)
    }

    static func thread(_ id: String = "t1", _ messages: [GmailMessage]? = nil) -> GmailConversation {
        GmailConversation(id: id, subject: "Coffee on Thursday?", messages: messages ?? [message(id + "-m1")])
    }
}

@Suite("Auto-draft rules")
struct AutoDraftPolicyTests {
    typealias F = AutoDraftFixtures

    @Test func freshUnreadMailFromSomeoneElseIsACandidate() {
        #expect(AutoDraftPolicy.skipReason(F.thread(), accountEmail: F.me, now: F.now) == nil)
    }

    @Test(arguments: [
        (F.thread("a", [F.message("m", labels: ["UNREAD"])]), AutoDraftPolicy.Skip.notInInbox),
        (F.thread("b", [F.message("m", labels: ["INBOX"])]), .read),
        (F.thread("c", [F.message("m", age: 3 * 24 * 3600)]), .tooOld),
        (F.thread("d", [F.message("m1"), F.message("m2", from: F.me, labels: ["SENT"])]), .lastMessageIsMine),
        (F.thread("e", [F.message("m1"), F.message("m2", from: F.me, labels: ["DRAFT"])]), .hasDraft),
        (F.thread("f", [F.message("m", from: "no-reply@shop.example")]), .automatedSender),
        (F.thread("g", [F.message("m", labels: ["INBOX", "UNREAD", "CATEGORY_PROMOTIONS"])]), .skippedCategory)
    ])
    func skips(thread: GmailConversation, expected: AutoDraftPolicy.Skip) {
        #expect(AutoDraftPolicy.skipReason(thread, accountEmail: "ALEX@example.com", now: F.now) == expected)
    }

    @Test func promptLeavesOutDraftsAndQuotedHistory() {
        let thread = F.thread("t", [
            F.message("m1", from: F.me, labels: ["SENT"], body: "Shall we meet soon?"),
            F.message("m2", body: "Coffee on Thursday at 10?\n\nOn Mon, Alex wrote:\n> Shall we meet soon?"),
            F.message("m3", from: F.me, labels: ["DRAFT"], body: "Half-written draft")
        ])
        let prompt = AutoDraftPolicy.prompt(for: thread, accountEmail: F.me, accountName: "Alex", now: F.now)
        #expect(prompt.contains("The user is Alex <alex@example.com>."))
        #expect(prompt.contains("From: The user"))
        #expect(prompt.contains("From: James Wilson <james@example.com>"))
        #expect(prompt.contains("Coffee on Thursday at 10?"))
        #expect(!prompt.contains("> Shall we meet soon?"))
        #expect(!prompt.contains("Half-written draft"))
    }

    @Test func quotedHistoryIsCut() {
        #expect(AutoDraftPolicy.withoutQuotedHistory("Ja, gerne.\n\nAm 1. Dez. schrieb Sam:\n> Kommst du?") == "Ja, gerne.")
        #expect(AutoDraftPolicy.withoutQuotedHistory("Sure\n> old\nThanks") == "Sure\nThanks")
    }

    @MainActor
    @Test func replyPutsTextThenSignatureThenQuote() {
        let draft = ComposeDraft.reply("Hi James,\n\nThursday <10> works.", to: F.thread(), accountID: "acct", accountEmail: F.me,
                                       signatureHTML: "Alex")

        let html = try! #require(draft.html)
        #expect(html.hasPrefix("<div>Hi James,</div><div><br></div><div>Thursday &lt;10&gt; works.</div>"))
        let signature = try! #require(html.range(of: "gmail_signature"))
        let quote = try! #require(html.range(of: "gmail_quote"))
        #expect(signature.lowerBound < quote.lowerBound)
        #expect(draft.ownText == "Hi James,\n\nThursday <10> works.")
        #expect(draft.body.hasPrefix("Hi James,") && draft.body.contains("> Coffee on Thursday at 10?"))
        #expect(draft.recipient == "james@example.com")
        #expect(draft.subject == "Re: Coffee on Thursday?")
    }
}

/// Plays Gmail for the drafter.
@MainActor
final class FakeAutoDraftMailbox: AutoDraftMailbox {
    var threads: [GmailConversation]
    var labelList: [GmailLabel] = []
    var failsLabels = false
    var knownSenders: Set<String> = ["james@example.com"]
    var existingDrafts: Set<String> = []
    private(set) var saved: [ComposeDraft] = []
    private(set) var sent: [String] = []
    private(set) var deleted: [String] = []
    private(set) var writtenToChecks: [String] = []
    private(set) var fullFetches: [String] = []

    init(_ threads: [GmailConversation]) { self.threads = threads }

    func inbox() async throws -> [GmailConversation] { threads }
    func conversation(id: String) async throws -> GmailConversation {
        fullFetches.append(id)
        return threads.first { $0.id == id }!
    }
    func labels() async throws -> [GmailLabel] {
        if failsLabels { throw GmailError.http(503) }
        return labelList
    }
    func hasWrittenTo(_ address: String) async throws -> Bool {
        writtenToChecks.append(address)
        return knownSenders.contains(address)
    }
    func signature() async -> String? { "Alex" }
    func saveDraft(_ draft: ComposeDraft) async throws -> GmailDraftRef {
        saved.append(draft)
        let ref = GmailDraftRef(id: "draft-\(saved.count)", messageID: "draft-msg-\(saved.count)", threadID: draft.gmailThreadID ?? "")
        existingDrafts.insert(ref.id)
        return ref
    }
    func draftExists(id: String) async throws -> Bool { existingDrafts.contains(id) }
    func sendDraft(id: String) async throws { sent.append(id) }
    func deleteDraft(id: String) async throws { deleted.append(id) }
}

/// Plays Claude: answers every request with the same decision.
final class FakeClaudeEngine: ClaudeEngine, @unchecked Sendable {
    var answer = #"{"needs_reply":true,"reason":"Asks whether Thursday works","reply":"Hi James,\n\nThursday at 10 works.\n\nAlex"}"#
    private(set) var requests: [ClaudeRequest] = []

    func send(_ request: ClaudeRequest) async throws -> ClaudeReply {
        requests.append(request)
        return ClaudeReply(text: answer, model: "fake", stopReason: "end_turn")
    }

    func stream(_ request: ClaudeRequest) -> AsyncThrowingStream<ClaudeStreamUpdate, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

@Suite("Claude drafter")
@MainActor
struct ClaudeDrafterTests {
    typealias F = AutoDraftFixtures
    let account = ClaudeDrafter.Account(id: "acct", email: AutoDraftFixtures.me, name: "Alex")

    func make(_ threads: [GmailConversation], enabled: Bool = true, autoDraft: Bool = true,
              store: ClaudeDraftStore? = nil) -> (ClaudeDrafter, FakeAutoDraftMailbox, FakeClaudeEngine, ClaudeSettings) {
        let engine = FakeClaudeEngine()
        let settings = ClaudeSettings(defaults: UserDefaults(suiteName: "postie-drafter-\(UUID().uuidString)")!,
                                      keyStore: MemoryClaudeKeyStore(), makeCodeEngine: { engine }, checkHelper: { .installed })
        settings.isEnabled = enabled
        settings.autoDraftReplies = autoDraft
        let mailbox = FakeAutoDraftMailbox(threads)
        let drafter = ClaudeDrafter(settings: settings, store: store)
        drafter.useMailboxes { _ in mailbox }
        return (drafter, mailbox, engine, settings)
    }

    /// Fixtures are dated at a fixed moment; the drafter compares with now.
    func fresh(_ id: String = "t1", from: String = "james@example.com", labels: Set<String> = ["INBOX", "UNREAD"]) -> GmailConversation {
        GmailConversation(id: id, subject: "Coffee on Thursday?", messages: [
            GmailMessage(id: id + "-m1", senderName: "James Wilson", senderEmail: from, recipient: F.me, cc: "", date: .now.addingTimeInterval(-600),
                         snippet: "Coffee?", body: "Coffee on Thursday at 10?", labelIDs: labels)
        ])
    }

    @Test func savesADraftForMailFromSomeoneIveWrittenTo() async throws {
        let (drafter, mailbox, engine, _) = make([fresh()])
        await drafter.runPass(accounts: [account])

        #expect(engine.requests.count == 1)
        let request = try #require(engine.requests.first)
        #expect(request.schema == AutoDraftPolicy.schema)
        #expect(request.effort == .medium)
        #expect(request.messages.first?.text.contains("Coffee on Thursday at 10?") == true)

        let saved = try #require(mailbox.saved.first)
        #expect(saved.gmailThreadID == "t1")
        #expect(saved.accountID == "acct")
        #expect(saved.recipient == "james@example.com")
        #expect(saved.html?.contains("Thursday at 10 works.") == true)
        #expect(saved.html?.contains("<div class=\"gmail_signature\">Alex</div>") == true)
        #expect(saved.subject == "Re: Coffee on Thursday?")
        #expect(saved.kind == .reply)
        #expect(saved.body.hasPrefix("Hi James,\n\nThursday at 10 works.\n\nAlex\n\nOn "))
        #expect(saved.body.hasSuffix("> Coffee on Thursday at 10?"))

        let record = try #require(drafter.readyDraft(threadID: "t1"))
        #expect(record.draftID == "draft-1")
        #expect(record.reason == "Asks whether Thursday works")
        #expect(mailbox.sent.isEmpty && mailbox.deleted.isEmpty)
    }

    @Test func asksClaudeOnlyOncePerMessage() async {
        let (drafter, _, engine, _) = make([fresh()])
        engine.answer = #"{"needs_reply":false,"reason":"Just a thank-you","reply":""}"#
        await drafter.runPass(accounts: [account])
        await drafter.runPass(accounts: [account])
        #expect(engine.requests.count == 1)
        #expect(drafter.readyDraft(threadID: "t1") == nil)
    }

    @Test func nothingHappensWhileClaudeOrAutoDraftIsOff() async {
        for (enabled, autoDraft) in [(false, true), (true, false)] {
            let (drafter, mailbox, engine, _) = make([fresh()], enabled: enabled, autoDraft: autoDraft)
            await drafter.runPass(accounts: [account])
            #expect(engine.requests.isEmpty)
            #expect(mailbox.writtenToChecks.isEmpty)
        }
    }

    @Test func strangersGetNoDraft() async {
        let (drafter, mailbox, engine, _) = make([fresh(from: "stranger@example.com")])
        await drafter.runPass(accounts: [account])
        #expect(mailbox.writtenToChecks == ["stranger@example.com"])
        #expect(engine.requests.isEmpty)
        #expect(mailbox.fullFetches.isEmpty)
    }

    @Test func excludedLabelsNeverReachClaude() async {
        let (drafter, mailbox, engine, settings) = make([fresh(labels: ["INBOX", "UNREAD", "Label_7"])])
        mailbox.labelList = [GmailLabel(id: "Label_7", name: "Finance", type: "user")]
        settings.addExcludedLabel("finance")
        await drafter.runPass(accounts: [account])
        #expect(engine.requests.isEmpty)
        #expect(mailbox.fullFetches.isEmpty)
        #expect(mailbox.writtenToChecks.isEmpty)
    }

    @Test func unknownLabelsStopThePassWhileLabelsAreExcluded() async {
        let (drafter, mailbox, engine, settings) = make([fresh(labels: ["INBOX", "UNREAD", "Label_7"])])
        settings.addExcludedLabel("finance")
        mailbox.failsLabels = true
        await drafter.runPass(accounts: [account])
        #expect(engine.requests.isEmpty)
        #expect(drafter.lastError != nil)

        // Gmail answers again: the label turns out to be a harmless one, and the thread was not forgotten.
        mailbox.failsLabels = false
        mailbox.labelList = [GmailLabel(id: "Label_7", name: "Friends", type: "user")]
        await drafter.runPass(accounts: [account])
        #expect(engine.requests.count == 1)
    }

    @Test func limitsClaudeCallsPerPass() async {
        let threads = (1...8).map { fresh("t\($0)") }
        let (drafter, mailbox, engine, _) = make(threads)
        await drafter.runPass(accounts: [account])
        #expect(engine.requests.count == ClaudeDrafter.callsPerPass)
        #expect(mailbox.saved.count == ClaudeDrafter.callsPerPass)
        // The sender check is remembered within a pass.
        #expect(mailbox.writtenToChecks == ["james@example.com"])
    }

    @Test func readerHidesTheDraftTheCardShows() async throws {
        let (drafter, _, _, _) = make([fresh()])
        await drafter.runPass(accounts: [account])
        let withDraft = GmailConversation(id: "t1", subject: "Coffee", messages: [
            F.message("t1-m1"), F.message("draft-msg-1", from: F.me, labels: ["DRAFT"])
        ])
        #expect(drafter.hidingDraft(in: withDraft).messages.map(\.id) == ["t1-m1"])
        #expect(drafter.hidingDraft(in: F.thread("other")).messages.count == 1)
    }

    @Test func sendAndDismissOnlyHappenOnRequest() async throws {
        let (drafter, mailbox, _, _) = make([fresh("t1"), fresh("t2")])
        await drafter.runPass(accounts: [account])
        let first = try #require(drafter.readyDraft(threadID: "t1"))
        let second = try #require(drafter.readyDraft(threadID: "t2"))

        try await drafter.send(first)
        #expect(mailbox.sent == [first.draftID!])
        #expect(drafter.readyDraft(threadID: "t1") == nil)

        try await drafter.dismiss(second)
        #expect(mailbox.deleted == [second.draftID!])
        #expect(drafter.readyDraft(threadID: "t2") == nil)
    }

    @Test func cardGoesAwayWhenTheDraftWasDeletedElsewhere() async throws {
        let (drafter, mailbox, _, _) = make([fresh()])
        await drafter.runPass(accounts: [account])
        let record = try #require(drafter.readyDraft(threadID: "t1"))
        mailbox.existingDrafts.removeAll()
        await drafter.checkStillThere(record)
        #expect(drafter.readyDraft(threadID: "t1") == nil)
    }

    @Test func rememberedAcrossLaunches() async throws {
        let store = ClaudeDraftStore(url: URL.temporaryDirectory.appending(path: "claude-drafts-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: store.url) }
        let (drafter, _, _, settings) = make([fresh()], store: store)
        await drafter.runPass(accounts: [account])
        #expect(drafter.readyDraft(threadID: "t1") != nil)

        let reopened = ClaudeDrafter(settings: settings, store: store)
        #expect(reopened.readyDraft(threadID: "t1")?.draftID == "draft-1")
    }
}
