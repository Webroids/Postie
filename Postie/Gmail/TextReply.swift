import Foundation

/// Replies whose text is already written: by Claude, by an MCP client, or in a chat field instead of the composer.
extension ComposeDraft {
    /// The reply Postie's composer would have started, with the text filled in: the text, then the signature, then the quote.
    /// It answers whoever wrote last, stays in the conversation's thread and goes out from the given account.
    static func reply(_ text: String, to conversation: GmailConversation, accountID: String, accountEmail: String,
                      signatureHTML: String?) -> ComposeDraft {
        var draft = ComposeDraft.reply(to: conversation.presentation(includingBodies: true), accountEmail: accountEmail)
        draft.accountID = accountID
        draft.gmailThreadID = conversation.id

        let paragraphs = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
            .map { $0.isEmpty ? HTMLText.emptyLine : "<div>\(HTMLText.escape($0))</div>" }
            .joined()
        let signature = signatureHTML.map { HTMLText.emptyLine + "<div class=\"gmail_signature\">\($0)</div>" } ?? ""
        // A started reply begins with an empty line for typing, followed by the quote.
        let started = draft.html ?? ""
        let quote = started.hasPrefix(HTMLText.emptyLine) ? String(started.dropFirst(HTMLText.emptyLine.count)) : started
        draft.html = paragraphs + signature + HTMLText.emptyLine + quote
        draft.ownText = text
        draft.body = text + draft.quote
        return draft
    }
}

extension MailHub {
    /// Sends the text as a reply from the account that has the conversation, with that account's signature, through the outbox.
    func sendReply(_ text: String, to conversation: GmailConversation, accountID: String) async throws {
        guard let email = self.email(for: accountID) else { throw GmailError.signInRequired }
        try await send(.reply(text, to: conversation, accountID: accountID, accountEmail: email,
                              signatureHTML: await signature(for: accountID)))
    }
}
