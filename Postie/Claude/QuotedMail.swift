import Foundation

/// Whose mail a draft contains besides what the person typed. The text cannot tell: another app marks quotes its own way,
/// and one stray closing tag in a forwarded mail ends Postie's own quote too early. So a draft remembers it from its start.
nonisolated enum QuotedMail: Codable, Hashable, Sendable {
    /// Started empty in Postie.
    case nothing
    /// Mail from this thread. It stays the same when the person sends from another account.
    case thread(ConversationKey)
    /// There may be mail in it, and nobody can say from which thread.
    case unknown
}

extension ComposeDraft {
    /// What the draft quotes, as far as it is known. Drafts saved before Postie recorded this only know the thread they answer.
    var quotes: QuotedMail {
        if let quotedMail { return quotedMail }
        guard let accountID, let gmailThreadID else { return .unknown }
        return .thread(ConversationKey(accountID: accountID, threadID: gmailThreadID))
    }
}
