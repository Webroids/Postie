import Foundation

/// Sorts Inbox mail by what it asks of the user: which Overview lane a conversation goes in, and whether it needs a reply.
/// Plain values in, a lane out, so every rule can be read and tested here without a window or an account.
nonisolated struct MailTriage {
    /// The user's own addresses, from every account, lowercased.
    let ownAddresses: Set<String>
    /// Whether the open folder is the Inbox: mail elsewhere waits for nothing.
    let isInbox: Bool

    /// Which Overview lane a conversation goes in. First match wins.
    func intent(_ conversation: GmailConversation, category: MailCategory, hasDraft: Bool) -> MailIntent {
        if needsReply(conversation, category: category, hasDraft: hasDraft) { return .needsReply }
        if let last = AutoDraftPolicy.lastReceived(in: conversation), isMine(last) { return .waiting }
        if category == .calendar || Self.isInvite(conversation) { return .meetings }
        if category == .finance { return .receipts }
        return .info
    }

    /// Unread mail from a person (not a machine, not a calendar invite, not Tools) that the user has not answered yet,
    /// or that Claude drafted a reply for.
    func needsReply(_ conversation: GmailConversation, category: MailCategory, hasDraft: Bool) -> Bool {
        if hasDraft { return true }
        guard conversation.isUnread, isInbox, let last = AutoDraftPolicy.lastReceived(in: conversation), !isMine(last) else { return false }
        // Mail relayed by a group ("'Meta' via Info") carries the group's address as sender,
        // so the machine shows only in Reply-To or in Gmail's own Updates/Promotions tabs.
        if AutoDraftPolicy.isAutomated(last.senderEmail) || AutoDraftPolicy.isAutomated(last.replyTo) { return false }
        if !conversation.labelIDs.isDisjoint(with: AutoDraftPolicy.skippedLabels) { return false }
        // Tools mail is machines talking; invites are answered with Accept/Decline, not a reply.
        return category != .tools && !Self.isInvite(conversation)
    }

    private func isMine(_ message: GmailMessage) -> Bool {
        ownAddresses.contains(message.senderEmail.lowercased())
    }

    private static let invitePrefixes = ["invitation:", "updated invitation:", "einladung:", "aktualisierte einladung:",
                                         "accepted:", "declined:", "angenommen:", "abgelehnt:"]

    /// A calendar invite or answer: it has an invite attached, or its subject says so (Google, Outlook).
    private static func isInvite(_ conversation: GmailConversation) -> Bool {
        if conversation.messages.contains(where: { !$0.calendarSources.isEmpty }) { return true }
        let subject = conversation.subject.lowercased()
        return invitePrefixes.contains { subject.hasPrefix($0) }
    }
}
