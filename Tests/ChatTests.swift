import Foundation
import Testing
@testable import Postie

@Suite("Quote stripper")
struct QuoteStripperTests {
    @Test(arguments: [
        // Gmail, English
        ("Thursday works!\n\nOn Mon, Dec 1, 2026 at 10:00 AM James Wilson <james@example.com> wrote:\n> Coffee on Thursday?\n> James",
         "Thursday works!"),
        // Gmail wraps a long attribution over two lines
        ("Sounds good.\n\nOn Mon, Dec 1, 2026 at 10:00 AM James Wilson\n<james@example.com> wrote:\n> Coffee?", "Sounds good."),
        // German
        ("Ja, gerne.\n\nAm 01.12.2026 um 10:00 schrieb Sam Muster <sam@example.com>:\n> Kommst du?", "Ja, gerne."),
        // Outlook header block
        ("See attached.\n\nFrom: Maya Patel <maya@example.com>\nSent: Monday, December 1, 2026 10:00\nTo: Alex\nSubject: Draft\n\nOld text",
         "See attached."),
        ("Passt.\n\nVon: Maya Patel\nGesendet: Montag, 1. Dezember 2026 10:00\nAn: Alex", "Passt."),
        ("Thanks\n\n-----Original Message-----\nFrom: x", "Thanks"),
        ("Done.\n________________________________\nFrom: Someone", "Done."),
        // Signature delimiter and phone footers
        ("See you then.\n\n-- \nJames Wilson\nWilson & Co.", "See you then."),
        ("On my way\n\nSent from my iPhone", "On my way"),
        ("Bin unterwegs\n\nVon meinem iPhone gesendet", "Bin unterwegs"),
        // Interleaved quote lines go, own lines stay, blank runs collapse
        ("> Can you do 10?\nYes\n\n\n\n> And bring the notes?\nWill do", "Yes\n\nWill do"),
        // Signatures without a "-- " line: trailing contact paragraphs go
        ("Hoi Samuel\nMuss ich hier etwas unternehmen?\n\nDavid\n\nAbderhalden Drogerie AG\nBahnhofstrasse 9\n9630 Wattwil\nTel:  071 988 13 12\nMail:  info@abderhaldendrogerie.ch\nwww.abderhaldendrogerie.ch",
         "Hoi Samuel\nMuss ich hier etwas unternehmen?\n\nDavid"),
        ("Hoi David\n\nNein nicht zwingend.\n\nGanz liebe Grüsse\nSamuel\n\nSamuel Reutimann\nFounder & Web Designer\n+41 78 735 20 73\nsamuel@webroids.com\nwww.webroids.com",
         "Hoi David\n\nNein nicht zwingend.\n\nGanz liebe Grüsse\nSamuel"),
        // A message that is only contact details stays
        ("Call me: +41 78 000 00 00\nor mail sam@example.com", "Call me: +41 78 000 00 00\nor mail sam@example.com"),
        // Plain message is untouched
        ("Hi Alex,\n\nOn Thursday I'm free all day.\n\nJames", "Hi Alex,\n\nOn Thursday I'm free all day.\n\nJames")
    ])
    func strips(input: String, expected: String) {
        #expect(QuoteStripper.strip(input) == expected)
    }

    @Test func windowsLineEndings() {
        #expect(QuoteStripper.strip("Yes\r\n\r\nOn Mon, James wrote:\r\n> Q") == "Yes")
    }
}

@Suite("Chat people and transcript")
@MainActor
struct ChatPeopleTests {
    typealias F = AutoDraftFixtures

    func merged(_ id: String, _ messages: [GmailMessage], account: String = "acct") -> MergedConversation {
        MergedConversation(key: ConversationKey(accountID: account, threadID: id),
                           conversation: GmailConversation(id: id, subject: "Topic \(id)", messages: messages))
    }

    @Test func groupsThreadsByTheOtherPerson() {
        let people = ChatPeople.group([
            merged("t1", [F.message("a", age: 7200)]),
            merged("t2", [F.message("b", from: "JAMES@example.com", labels: ["INBOX"], age: 60)]),
            merged("t3", [F.message("c", from: "maya@example.com", name: "Maya Patel", age: 3600)]),
            // A thread the user started: the person is whom they wrote to.
            GmailMessage(id: "d", senderName: "Alex", senderEmail: F.me, recipient: "Oliver Brooks <oliver@example.com>", cc: "",
                         date: F.now, snippet: "Notes", body: "Notes", labelIDs: ["INBOX", "SENT"]).wrapped("t4")
        ]) { _ in F.me }

        #expect(people.map(\.address) == ["oliver@example.com", "james@example.com", "maya@example.com"])
        let james = people[1]
        #expect(james.displayName == "James Wilson")
        #expect(james.keys.map(\.threadID) == ["t2", "t1"])
        #expect(james.unreadCount == 1)
        #expect(james.initials == "JW")
        #expect(people[0].displayName == "Oliver Brooks")
    }

    @Test func newslettersAndNoReplyStayInMail() {
        let people = ChatPeople.group([
            merged("n1", [F.message("a", from: "news@letter.example", labels: ["INBOX", "CATEGORY_PROMOTIONS"])]),
            merged("n2", [F.message("b", from: "no-reply@service.example")]),
            merged("p", [F.message("c")])
        ]) { _ in F.me }
        #expect(people.map(\.address) == ["james@example.com"])
    }

    @Test func transcriptShowsWhatEachPersonWrote() {
        let thread1 = GmailConversation(id: "t1", subject: "Catching up", messages: [
            F.message("m1", body: "Around next week?", age: 3 * 86400),
            GmailMessage(id: "m2", senderName: "Alex", senderEmail: F.me, recipient: "james@example.com", cc: "",
                         date: F.now.addingTimeInterval(-3 * 86400 + 600), snippet: "", labelIDs: ["SENT"]).with(body: "Yes!\n\nOn Mon, James wrote:\n> Around next week?")
        ])
        let thread2 = GmailConversation(id: "t2", subject: "Re: Coffee on Thursday?", messages: [
            F.message("m3", body: "Coffee on Thursday?\n\n-- \nJames", age: 600),
            F.message("m4", from: F.me, labels: ["DRAFT"], body: "unsent")
        ])
        let bubbles = ChatTranscript.bubbles(from: [("acct", thread2), ("acct", thread1)], accountEmails: ["acct": F.me])

        #expect(bubbles.map(\.id) == ["m1", "m2", "m3"])
        #expect(bubbles.map(\.isMine) == [false, true, false])
        #expect(bubbles.map(\.text) == ["Around next week?", "Yes!", "Coffee on Thursday?"])
        // The subject shows only where the topic changes, without "Re:".
        #expect(bubbles.map(\.subject) == ["Catching up", nil, "Coffee on Thursday?"])
        #expect(ChatTranscript.days(bubbles).count == 2)
    }

    @Test func invitationsBecomeOneShortBubble() {
        var invite = F.message("i", body: "Join with Google Meet\nhttps://meet.google.com/abc\n\nMore phone numbers…")
        invite.attachments = [
            MailAttachment(messageID: "i", partID: "1", attachmentID: "a", filename: "invite.ics", mimeType: "text/calendar", size: 1),
            MailAttachment(messageID: "i", partID: "2", attachmentID: "b", filename: "invite.ics", mimeType: "application/ics", size: 1)
        ]
        let bubbles = ChatTranscript.bubbles(from: [("acct", GmailConversation(id: "t", subject: "Invitation: Meeting", messages: [invite]))],
                                             accountEmails: ["acct": F.me])
        #expect(bubbles.first?.isInvitation == true)
        #expect(bubbles.first?.text == "Calendar invitation")
        #expect(bubbles.first?.subject == "Invitation: Meeting")
        #expect(bubbles.first?.attachments.isEmpty == true)
    }

    @Test func subjectPrefixesAreIgnored() {
        #expect(ChatTranscript.normalizedSubject("AW: Re: Fwd: Plan") == "plan")
        #expect(ChatTranscript.normalizedSubject("Re[2]: WG: Plan") == "plan")
    }
}

private extension GmailMessage {
    func wrapped(_ threadID: String) -> MergedConversation {
        MergedConversation(key: ConversationKey(accountID: "acct", threadID: threadID),
                           conversation: GmailConversation(id: threadID, subject: "Notes", messages: [self]))
    }

    init(id: String, senderName: String, senderEmail: String, recipient: String, cc: String, date: Date, snippet: String, labelIDs: Set<String>) {
        self.init(id: id, senderName: senderName, senderEmail: senderEmail, recipient: recipient, cc: cc, date: date,
                  snippet: snippet, body: "", labelIDs: labelIDs)
    }

    func with(body: String) -> GmailMessage {
        GmailMessage(id: id, senderName: senderName, senderEmail: senderEmail, recipient: recipient, cc: cc, date: date,
                     snippet: snippet, body: body, labelIDs: labelIDs)
    }
}

@Suite("Chat reply suggestions")
struct ChatSuggestionPromptTests {
    @Test func promptIsTheRecentConversation() {
        let bubbles = (1...10).map { index in
            ChatBubble(id: "\(index)", accountID: "a", threadID: "t", isMine: index.isMultiple(of: 2), text: "Message \(index)",
                       date: Date(timeIntervalSince1970: Double(index)))
        }
        let prompt = ChatSuggestionPrompt.prompt(bubbles, name: "James")
        #expect(!prompt.contains("Message 2\n"))
        #expect(prompt.hasPrefix("James: Message 3"))
        #expect(prompt.contains("User: Message 10\n\nLanguage: Write in"))
        #expect(prompt.contains("James: Message 9"))
    }
}
