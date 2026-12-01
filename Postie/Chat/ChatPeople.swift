import Foundation

/// One person in the chat view: every Inbox thread with them, newest first.
nonisolated struct ChatPerson: Identifiable, Equatable, Sendable {
    /// Lowercased address.
    let address: String
    var name: String
    var latestDate: Date
    var preview: String
    /// Unread Inbox threads with this person.
    var unreadCount: Int
    /// Their Inbox threads, newest first.
    var keys: [ConversationKey]

    var id: String { address }
    var displayName: String { name.isEmpty ? address : name }

    var initials: String {
        let words = displayName.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" }).prefix(2)
        return words.compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }
}

/// Turns Inbox conversations into people. Mail that is not from a person stays in Mail view.
nonisolated enum ChatPeople {
    /// The person a thread is with: whoever wrote last other than the account, or whom the account wrote to.
    static func otherParty(in conversation: GmailConversation, accountEmail: String) -> (name: String, email: String)? {
        let messages = conversation.messages.filter { !$0.labelIDs.contains("DRAFT") }
        if let received = messages.last(where: { $0.senderEmail.caseInsensitiveCompare(accountEmail) != .orderedSame }) {
            return (received.senderName, received.senderEmail)
        }
        guard let mine = messages.last else { return nil }
        return ContactBook.parse(mine.recipient).first { $0.email.caseInsensitiveCompare(accountEmail) != .orderedSame }
    }

    static func isFromAPerson(_ conversation: GmailConversation, address: String) -> Bool {
        conversation.labelIDs.isDisjoint(with: AutoDraftPolicy.skippedLabels) && !AutoDraftPolicy.isAutomated(address)
    }

    @MainActor
    static func group(_ items: [MergedConversation], accountEmail: (String) -> String?) -> [ChatPerson] {
        var people: [String: ChatPerson] = [:]
        var threadDates: [ConversationKey: Date] = [:]
        for item in items {
            guard let me = accountEmail(item.key.accountID),
                  let party = otherParty(in: item.conversation, accountEmail: me),
                  isFromAPerson(item.conversation, address: party.email) else { continue }
            let address = party.email.lowercased()
            let latest = item.conversation.messages.last { !$0.labelIDs.contains("DRAFT") }
            let date = latest?.date ?? item.conversation.latestDate
            var person = people[address] ?? ChatPerson(address: address, name: party.name, latestDate: .distantPast,
                                                       preview: "", unreadCount: 0, keys: [])
            person.keys.append(item.key)
            threadDates[item.key] = date
            if item.conversation.isUnread { person.unreadCount += 1 }
            if date > person.latestDate {
                person.latestDate = date
                person.preview = latest?.snippet ?? ""
                if !party.name.isEmpty { person.name = party.name }
            }
            people[address] = person
        }
        return people.values.map { person in
            var person = person
            person.keys.sort { threadDates[$0, default: .distantPast] > threadDates[$1, default: .distantPast] }
            return person
        }.sorted { $0.latestDate > $1.latestDate }
    }
}

/// One message in a chat: what the sender wrote, without quotes or signature.
nonisolated struct ChatBubble: Identifiable, Equatable, Sendable {
    let id: String
    let accountID: String
    let threadID: String
    let isMine: Bool
    let text: String
    let date: Date
    /// Set when the subject changes from the bubble before, so a new topic is visible.
    var subject: String?
    var attachments: [String] = []
    var isInvitation = false
    var isSending = false
}

nonisolated enum ChatTranscript {
    /// Every message with the person across threads, oldest first. Drafts are left out.
    static func bubbles(from threads: [(accountID: String, conversation: GmailConversation)], accountEmails: [String: String]) -> [ChatBubble] {
        var seen = Set<String>()
        var bubbles: [ChatBubble] = []
        for (accountID, conversation) in threads {
            let me = accountEmails[accountID] ?? ""
            for message in conversation.messages where !message.labelIDs.contains("DRAFT") && seen.insert(message.id).inserted {
                let stripped = QuoteStripper.strip(message.body)
                // An invitation's text is a wall of links; answering it belongs in Mail view's invitation card.
                let isInvitation = !message.calendarSources.isEmpty
                    || message.attachments.contains { $0.filename.lowercased().hasSuffix(".ics") }
                var names: [String] = []
                for name in message.attachments.map(\.filename) where !names.contains(name) { names.append(name) }
                bubbles.append(ChatBubble(
                    id: message.id, accountID: accountID, threadID: conversation.id,
                    isMine: message.senderEmail.caseInsensitiveCompare(me) == .orderedSame,
                    text: isInvitation ? String(localized: "Calendar invitation") : (stripped.isEmpty ? message.snippet : stripped),
                    date: message.date, subject: conversation.subject,
                    attachments: isInvitation ? [] : names, isInvitation: isInvitation
                ))
            }
        }
        bubbles.sort { $0.date < $1.date }
        var previous: String?
        for index in bubbles.indices {
            let topic = normalizedSubject(bubbles[index].subject ?? "")
            let changed = topic != previous && !topic.isEmpty
            bubbles[index].subject = changed || bubbles[index].isInvitation ? bubbles[index].subject.map(stripPrefixes) : nil
            previous = topic
        }
        return bubbles
    }

    /// Bubbles grouped by calendar day, for the day separators.
    static func days(_ bubbles: [ChatBubble], calendar: Calendar = .current) -> [(day: Date, bubbles: [ChatBubble])] {
        var result: [(day: Date, bubbles: [ChatBubble])] = []
        for bubble in bubbles {
            let day = calendar.startOfDay(for: bubble.date)
            if result.last?.day == day { result[result.count - 1].bubbles.append(bubble) }
            else { result.append((day, [bubble])) }
        }
        return result
    }

    private static let prefixPattern = #"^\s*((re|aw|fwd?|wg|sv|antw)\s*(\[\d+\])?\s*:\s*)+"#

    static func stripPrefixes(_ subject: String) -> String {
        subject.replacingOccurrences(of: prefixPattern, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
    }

    static func normalizedSubject(_ subject: String) -> String { stripPrefixes(subject).lowercased() }
}
