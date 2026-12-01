import Foundation
import Testing
@testable import Postie

@Suite("Write with Claude")
struct ClaudeWriterTests {
    let quote = "\n\nOn Mon, Dec 1, 2026 at 11:38, Maya Patel <maya@example.com> wrote:\n> Hi Alex,\n>\n> The first version is ready.\n>\n> -- \n> Maya"

    @Test func writesFromInstructionsWhenTheDraftIsEmpty() throws {
        let prompt = try #require(ClaudeWriter.prompt(instruction: "thank her, notes attached", action: nil, draft: "  ", replyingTo: quote))
        #expect(prompt.contains("Email being answered:\nHi Alex,\n\nThe first version is ready."))
        #expect(!prompt.contains("Maya\n") || !prompt.contains("-- "))
        #expect(prompt.contains("The user's draft is empty."))
        #expect(prompt.contains("Task: Write the email. What it should say: thank her, notes attached\n\nLanguage: Write in English."))
    }

    @Test func actionsWorkOnTheDraft() throws {
        let prompt = try #require(ClaudeWriter.prompt(instruction: "", action: .shorter, draft: "Hi Maya, long text", replyingTo: ""))
        #expect(!prompt.contains("Email being answered"))
        #expect(prompt.contains("The user's draft:\nHi Maya, long text"))
        #expect(prompt.contains("Task: " + ClaudeWriter.Action.shorter.instruction))
    }

    @Test func actionAndInstructionTogether() throws {
        let prompt = try #require(ClaudeWriter.prompt(instruction: "mention Friday", action: .formal, draft: "Hi", replyingTo: ""))
        #expect(prompt.contains("Task: \(ClaudeWriter.Action.formal.instruction) Rewrite the draft. What the user wants: mention Friday"))
    }

    @Test func nothingToDo() {
        #expect(ClaudeWriter.prompt(instruction: "", action: nil, draft: "Hi", replyingTo: "") == nil)
        #expect(ClaudeWriter.prompt(instruction: "", action: .grammar, draft: " \n", replyingTo: quote) == nil)
    }

    @Test func textBecomesEditorMarkup() {
        #expect(ClaudeWriter.html(for: "Hi Maya,\n\nThanks <3\n") == "<div>Hi Maya,</div><div><br></div><div>Thanks &lt;3</div><div><br></div>")
    }
}

@Suite("Answer language")
struct ClaudeLanguageTests {
    @Test func followsTheText() {
        #expect(ClaudeLanguage.instruction(for: ["Hast du am Donnerstag um 10 Zeit für einen Kaffee?"], region: "DE") == "Write in German.")
        #expect(ClaudeLanguage.instruction(for: ["Est-ce que tu es libre jeudi pour un café ?"], region: "CH") == "Write in French.")
        #expect(ClaudeLanguage.instruction(for: ["Could we move the meeting to Friday afternoon?"], region: "CH") == "Write in English.")
    }

    @Test func swissMacsGetSwissSpelling() {
        #expect(ClaudeLanguage.instruction(for: ["Muss ich hier etwas unternehmen? Liebe Grüsse"], region: "CH")
                == "Write in Swiss Standard German (Swiss spelling: ss, never ß).")
    }

    @Test func firstClearTextWins() {
        // An empty draft falls through to the email being answered.
        #expect(ClaudeLanguage.instruction(for: ["", "Bonjour Samuel, merci pour ton message d'hier soir."], region: "CH") == "Write in French.")
    }

    @Test func unclearTextFallsBackToTheMacsLanguage() {
        #expect(ClaudeLanguage.instruction(for: ["ok?", ""], region: "CH", preferredLanguages: ["de-CH"])
                == "Write in Swiss Standard German (Swiss spelling: ss, never ß).")
        #expect(ClaudeLanguage.instruction(for: ["👍"], region: "US", preferredLanguages: ["en-US"]) == "Write in English.")
    }
}

@Suite("Ask in search")
struct ClaudeAskTests {
    @Test(arguments: [
        ("what did maya say about the first version?", ClaudeAsk.Kind.question),
        ("Wann ist das Meeting mit Clemens?", .question),
        ("what did maya say", .maybeQuestion),
        ("Wie viel kostet Webflow", .maybeQuestion),
        ("invoice march", .none),
        ("from:maya first version?", .none),
        ("ok?", .none)
    ])
    func recognisesQuestions(query: String, expected: ClaudeAsk.Kind) {
        #expect(ClaudeAsk.kind(of: query) == expected)
    }

    @Test func answerPromptNumbersTheThreads() {
        let maya = GmailConversation(id: "t1", subject: "The first version is ready", messages: [
            AutoDraftFixtures.message("m1", from: "maya@example.com", name: "Maya Patel",
                                      body: "We focused on the essentials.\n\nOn Mon, Alex wrote:\n> old"),
            AutoDraftFixtures.message("d", from: AutoDraftFixtures.me, labels: ["DRAFT"], body: "unsent")
        ])
        let james = GmailConversation(id: "t2", subject: "Coffee", messages: [AutoDraftFixtures.message("m2")])
        let (prompt, sources) = ClaudeAsk.answerPrompt(question: "What did Maya say?", threads: [
            (ConversationKey(accountID: "a", threadID: "t1"), maya), (ConversationKey(accountID: "a", threadID: "t2"), james)
        ])
        #expect(prompt.hasPrefix("Question: What did Maya say?\n\nEmails:\n\n[1] Subject: The first version is ready\nFrom: Maya Patel <maya@example.com>"))
        #expect(prompt.contains("We focused on the essentials."))
        #expect(!prompt.contains("> old") && !prompt.contains("unsent"))
        #expect(prompt.contains("[2] Subject: Coffee"))
        #expect(sources.map(\.number) == [1, 2])
        #expect(sources.first?.sender == "Maya Patel")
        #expect(sources.first?.key == ConversationKey(accountID: "a", threadID: "t1"))
    }

    @Test func onlyCitedSourcesAreListed() {
        #expect(ClaudeAsk.citedNumbers(in: "Ready for review [2]. No deadline [2][1].") == [2, 1])
        #expect(ClaudeAsk.citedNumbers(in: "Nothing found.").isEmpty)
    }
}
