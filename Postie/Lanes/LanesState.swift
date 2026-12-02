import Foundation
import Observation
import SwiftUI

/// The top bar's tabs. Overview and All inboxes both show the Inbox: as lanes, or as one list.
enum LaneTab: Hashable, CaseIterable, Identifiable {
    case overview, allInboxes, drafts, sent, archive

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: String(localized: "Overview", comment: "Top bar tab")
        case .allInboxes: String(localized: "All inboxes", comment: "Top bar tab")
        case .drafts: Mailbox.drafts.title
        case .sent: Mailbox.sent.title
        case .archive: Mailbox.archive.title
        }
    }

    var mailbox: Mailbox {
        switch self {
        case .overview, .allInboxes: .inbox
        case .drafts: .drafts
        case .sent: .sent
        case .archive: .archive
        }
    }
}

/// Quick filters above the All inboxes list.
enum ListFilter: Hashable, CaseIterable, Identifiable {
    case unread, needsReply, hasDraft, attachments
    var id: Self { self }

    var title: String {
        switch self {
        case .unread: String(localized: "Unread", comment: "List filter")
        case .needsReply: String(localized: "Needs reply", comment: "List filter")
        case .hasDraft: String(localized: "Has draft", comment: "List filter")
        case .attachments: String(localized: "Attachments", comment: "List filter")
        }
    }
}

/// What the right-hand slot of the main panel shows.
enum LaneSlot: Equatable {
    case none
    case reader
    case composer(ComposeDraft)
}

/// The Lanes window's own state, on top of `InboxModel` (selection, actions) and `MailHub` (mail).
@MainActor
@Observable
final class LanesState {
    let inbox: InboxModel
    let categories: CategoryDirectory
    /// Set when another folder than the tabs offer is open (Outbox, Junk, Trash).
    var tab: LaneTab = .overview
    /// Nil means all categories.
    var category: MailCategory?
    /// Nil means every account.
    var accountID: String?
    var filters: Set<ListFilter> = []
    var listCategories: Set<MailCategory> = []
    var composer: ComposeDraft?
    /// Threads the user switched to chat view in the reader.
    var chatThreads: Set<ConversationKey> = []
    /// Bumped to scroll the lanes to the chosen category.
    private(set) var laneScrollRequest = 0
    @ObservationIgnored let ownAddresses: () -> Set<String>

    init(inbox: InboxModel, categories: CategoryDirectory) {
        self.inbox = inbox
        self.categories = categories
        let hub = inbox.hub
        ownAddresses = { Set(hub.sessions.map { $0.email.lowercased() }) }
    }

    var hub: MailHub { inbox.hub }

    var slot: LaneSlot {
        if let composer { return .composer(composer) }
        return inbox.selectedID != nil || inbox.selectedIDs.count > 1 ? .reader : .none
    }

    // MARK: Navigation

    func choose(_ tab: LaneTab) {
        self.tab = tab
        if hub.mailbox != tab.mailbox {
            inbox.changeMailbox(tab.mailbox)
            inbox.select(nil)
        }
    }

    /// Outbox, Junk and Trash live in the top bar's More menu.
    func chooseOther(_ mailbox: Mailbox) {
        tab = .allInboxes
        inbox.changeMailbox(mailbox)
        inbox.select(nil)
    }

    func choose(category: MailCategory?) {
        self.category = category
        listCategories = category.map { [$0] } ?? []
        if hub.mailbox != .inbox { choose(.overview) }
        laneScrollRequest += 1
    }

    func open(_ key: ConversationKey) {
        composer = nil
        inbox.select(key)
    }

    func closeSlot() {
        composer = nil
        inbox.select(nil)
    }

    func showMarketing() {
        inbox.searchScope = .allMail
        inbox.searchText = MarketingFilter.hiddenMailQuery
    }

    /// Whether the main panel shows lanes (Overview of the Inbox) rather than a list.
    var showsLanes: Bool { tab == .overview && hub.mailbox == .inbox && !hub.isSearchActive }

    // MARK: Mail

    func placement(_ item: MergedConversation) -> CategoryPlacement { categories.placement(of: item) }

    func category(_ item: MergedConversation) -> MailCategory {
        placement(item).category ?? .other
    }

    /// The conversations the panel lists, before the category and quick filters.
    var visible: [MergedConversation] {
        hub.conversations.filter { item in
            if let accountID, item.key.accountID != accountID { return false }
            if hub.mailbox == .inbox, !hub.isSearchActive, MarketingFilter.isOn, placement(item) == .marketing { return false }
            return true
        }
    }

    func lane(_ category: MailCategory, in items: [MergedConversation]) -> [MergedConversation] {
        items.filter { self.category($0) == category }
    }

    var listed: [MergedConversation] {
        visible.filter { item in
            if hub.mailbox == .inbox, !hub.isSearchActive, !listCategories.isEmpty, !listCategories.contains(category(item)) { return false }
            return filters.allSatisfy { matches($0, item) }
        }
    }

    func matches(_ filter: ListFilter, _ item: MergedConversation) -> Bool {
        switch filter {
        case .unread: item.conversation.isUnread
        case .needsReply: needsReply(item)
        case .hasDraft: hasClaudeDraft(item)
        case .attachments: item.conversation.messages.contains { !$0.attachments.isEmpty }
        }
    }

    func hasClaudeDraft(_ item: MergedConversation) -> Bool {
        ClaudeDrafter.shared.readyDraft(threadID: item.key.threadID) != nil
    }

    /// Unread mail from a person (not a machine, not a calendar invite, not Tools) that the user has not answered yet, or that Claude drafted a reply for.
    func needsReply(_ item: MergedConversation) -> Bool {
        if hasClaudeDraft(item) { return true }
        guard item.conversation.isUnread, hub.mailbox == .inbox,
              let last = AutoDraftPolicy.lastReceived(in: item.conversation) else { return false }
        if ownAddresses().contains(last.senderEmail.lowercased()) { return false }
        // Mail relayed by a group ("'Meta' via Info") carries the group's address as sender,
        // so the machine shows only in Reply-To or in Gmail's own Updates/Promotions tabs.
        if AutoDraftPolicy.isAutomated(last.senderEmail) || AutoDraftPolicy.isAutomated(last.replyTo) { return false }
        if !item.conversation.labelIDs.isDisjoint(with: AutoDraftPolicy.skippedLabels) { return false }
        // Tools mail is machines talking; invites are answered with Accept/Decline, not a reply.
        if category(item) == .tools { return false }
        return !isInvite(item)
    }

    private static let invitePrefixes = ["invitation:", "updated invitation:", "einladung:", "aktualisierte einladung:",
                                         "accepted:", "declined:", "angenommen:", "abgelehnt:"]

    /// A calendar invite or answer: it has an invite attached, or its subject says so (Google, Outlook).
    func isInvite(_ item: MergedConversation) -> Bool {
        if item.conversation.messages.contains(where: { !$0.calendarSources.isEmpty }) { return true }
        let subject = item.conversation.subject.lowercased()
        return Self.invitePrefixes.contains { subject.hasPrefix($0) }
    }

    /// Which Overview lane a conversation goes in. First match wins.
    func intent(_ item: MergedConversation) -> MailIntent {
        if needsReply(item) { return .needsReply }
        if let last = AutoDraftPolicy.lastReceived(in: item.conversation),
           ownAddresses().contains(last.senderEmail.lowercased()) { return .waiting }
        let category = category(item)
        if category == .calendar || isInvite(item) { return .meetings }
        if category == .finance { return .receipts }
        return .info
    }

    /// The Overview's mail: the visible Inbox, narrowed to the sidebar's category.
    var overviewItems: [MergedConversation] {
        guard let category else { return visible }
        return visible.filter { self.category($0) == category }
    }

    func unreadCount(_ category: MailCategory?) -> Int {
        visible.filter { $0.conversation.isUnread && (category == nil || self.category($0) == category) }.count
    }

    func count(_ category: MailCategory) -> Int { visible.filter { self.category($0) == category }.count }

    var marketingCount: Int {
        hub.conversations.filter { placement($0) == .marketing }.count
    }

    /// The account's short badge letter: W for webroids.com, C for c-pictures.ch.
    func badge(for accountID: String) -> String {
        guard let email = hub.email(for: accountID) else { return "?" }
        let domain = email.split(separator: "@").last.map(String.init) ?? email
        return String(domain.prefix(1)).uppercased()
    }

    func domain(for accountID: String) -> String {
        guard let email = hub.email(for: accountID) else { return "" }
        return email.split(separator: "@").last.map(String.init) ?? email
    }

    /// Accounts in the order they were added; the first one gets the black badge.
    var accountIDs: [String] { hub.sessions.map(\.id) }

    func isPrimary(_ accountID: String) -> Bool { accountIDs.first == accountID }

    func scrollLanes() { laneScrollRequest += 1 }
}
