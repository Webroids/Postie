import Foundation
import Testing
@testable import Postie

/// Pins which Overview lane mail lands in, through `LanesState`, the interface the views use.
@Suite("Overview lanes", .timeLimit(.minutes(1)))
@MainActor
struct MailTriageTests {
    static let me = "a@example.com"
    static let labels = [
        GmailLabel(id: "L_clients", name: "Kunden", type: "user"),
        GmailLabel(id: "L_finance", name: "Rechnungen", type: "user"),
        GmailLabel(id: "L_calendar", name: "Termine", type: "user"),
        GmailLabel(id: "L_tools", name: "Webroids/Account", type: "user")
    ]

    static func message(_ id: String = "m", from: String = "lea@client.example", replyTo: String = "", labels: Set<String> = ["INBOX", "UNREAD"],
                        invite: Bool = false) -> GmailMessage {
        var message = GmailMessage(id: id, senderName: "Lea", senderEmail: from, recipient: me, cc: "", date: Date(timeIntervalSince1970: 100),
                                   snippet: "", body: "Hello?", labelIDs: labels)
        message.replyTo = replyTo
        if invite { message.calendarSources = [CalendarSource(partID: "1", data: Data(), attachment: nil, method: nil)] }
        return message
    }

    static func item(_ messages: [GmailMessage], subject: String = "Question") -> MergedConversation {
        MergedConversation(key: ConversationKey(accountID: "a", threadID: "t-\(UUID().uuidString)"),
                           conversation: GmailConversation(id: "t", subject: subject, messages: messages))
    }

    func makeState() async -> LanesState {
        let hub = await MailHubTests().makeHub(["a": HubAPI([]), "b": HubAPI([])])
        let categories = CategoryDirectory { _ in Self.labels }
        await categories.load(accountIDs: ["a", "b"])
        return LanesState(inbox: InboxModel(hub: hub), categories: categories)
    }

    @Test func unreadMailFromAPersonNeedsAReply() async {
        let state = await makeState()
        #expect(state.intent(Self.item([Self.message()])) == .needsReply)
        // Whatever it is about, except Tools.
        for label in ["L_clients", "L_finance", "L_calendar"] {
            #expect(state.intent(Self.item([Self.message(labels: ["INBOX", "UNREAD", label])])) == .needsReply)
        }
        #expect(state.intent(Self.item([Self.message(labels: ["INBOX", "UNREAD", "L_tools"])])) == .info)
    }

    @Test func readMailIsSortedByWhatItIs() async {
        let state = await makeState()
        #expect(state.intent(Self.item([Self.message(labels: ["INBOX"])])) == .info)
        #expect(state.intent(Self.item([Self.message(labels: ["INBOX", "L_finance"])])) == .receipts)
        #expect(state.intent(Self.item([Self.message(labels: ["INBOX", "L_calendar"])])) == .meetings)
    }

    @Test func machinesNeedNoReply() async {
        let state = await makeState()
        #expect(state.intent(Self.item([Self.message(from: "no-reply@shop.example")])) == .info)
        // Relayed by a group: only Reply-To shows the machine.
        #expect(state.intent(Self.item([Self.message(from: "info@client.example", replyTo: "noreply@shop.example")])) == .info)
        #expect(state.intent(Self.item([Self.message(labels: ["INBOX", "UNREAD", "CATEGORY_UPDATES", "L_finance"])])) == .receipts)
    }

    @Test func mailTheUserWroteLastIsWaiting() async {
        let state = await makeState()
        #expect(state.intent(Self.item([Self.message("1"), Self.message("2", from: "A@Example.com", labels: ["SENT"])])) == .waiting)
        // Any of the user's own accounts counts.
        #expect(state.intent(Self.item([Self.message(from: "b@example.com")])) == .waiting)
        // An unsent draft does not.
        #expect(state.intent(Self.item([Self.message("1"), Self.message("2", from: Self.me, labels: ["DRAFT"])])) == .needsReply)
        // Waiting wins over what the mail is about.
        #expect(state.intent(Self.item([Self.message(from: Self.me, labels: ["SENT", "L_finance"])])) == .waiting)
    }

    @Test func invitesAreMeetings() async {
        let state = await makeState()
        #expect(state.intent(Self.item([Self.message(invite: true)])) == .meetings)
        for subject in ["Einladung: Kickoff", "Updated invitation: Kickoff", "ACCEPTED: Kickoff"] {
            #expect(state.intent(Self.item([Self.message()], subject: subject)) == .meetings)
        }
        #expect(state.intent(Self.item([Self.message()], subject: "Your invitation: Kickoff")) == .needsReply)
    }

    @Test func onlyTheInboxNeedsReplies() async {
        let state = await makeState()
        let item = Self.item([Self.message()])
        #expect(state.needsReply(item))
        state.chooseOther(.trash)
        #expect(!state.needsReply(item))
    }

    @Test func aReadyDraftAlwaysNeedsAReply() {
        // Even for read mail in another folder: the draft is waiting for the user.
        let triage = MailTriage(ownAddresses: [Self.me], isInbox: false)
        let read = Self.item([Self.message(labels: ["INBOX"])]).conversation
        #expect(triage.intent(read, category: .tools, hasDraft: true) == .needsReply)
        #expect(triage.intent(read, category: .tools, hasDraft: false) == .info)
    }
}
