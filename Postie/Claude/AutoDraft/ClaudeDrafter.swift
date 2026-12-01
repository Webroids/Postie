import Foundation
import Observation
import os

/// Drafts replies to new Inbox mail with Claude and keeps them as real Gmail drafts.
/// It only ever writes drafts: sending and deleting happen on the user's click in the reader.
@Observable
final class ClaudeDrafter {
    static let shared = ClaudeDrafter()

    struct Account: Equatable {
        let id: String
        let email: String
        let name: String?
    }

    /// Claude calls per pass, so a busy morning does not use up the subscription.
    static let callsPerPass = 5
    static let interval: Duration = .seconds(180)

    private(set) var records: [String: ClaudeDraftRecord] = [:]
    private(set) var isRunning = false
    private(set) var lastError: String?

    @ObservationIgnored private let settings: ClaudeSettings
    @ObservationIgnored private let store: ClaudeDraftStore?
    @ObservationIgnored private var hub: MailHub?
    @ObservationIgnored private var makeMailbox: ((Account) -> any AutoDraftMailbox)?
    @ObservationIgnored private var mailboxes: [String: any AutoDraftMailbox] = [:]
    @ObservationIgnored private var writtenTo: [String: Bool] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.webroids.postie", category: "claude-drafts")

    init(settings: ClaudeSettings = .shared, store: ClaudeDraftStore? = .standard) {
        self.settings = settings
        self.store = store
        for record in store?.load() ?? [] { records[record.id] = record }
    }

    /// The app's mail, for Claude features in windows that do not have it (the composer).
    var mailHub: MailHub? { hub }

    // MARK: Running

    /// Starts drafting in the background for the hub's accounts. Safe to call more than once.
    func start(hub: MailHub) {
        guard loop == nil else { return }
        self.hub = hub
        makeMailbox = { [hub] account in GmailAutoDraftMailbox(hub: hub, accountID: account.id, accountEmail: account.email) }
        loop = Task { [weak self] in
            var lastVersion = -1
            var lastPass = ContinuousClock.now - Self.interval
            while !Task.isCancelled {
                guard let self else { return }
                // A pass when mail changed, or every few minutes, so turning Claude on takes effect soon.
                let version = hub.mailboxVersion
                if version != lastVersion || ContinuousClock.now - lastPass >= Self.interval {
                    lastVersion = version
                    lastPass = .now
                    await self.runPass(accounts: hub.sessions.map { Account(id: $0.id, email: $0.email, name: $0.identity.name) })
                }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    /// For tests: drafts with fake mailboxes instead of Gmail.
    func useMailboxes(_ make: @escaping (Account) -> any AutoDraftMailbox) {
        makeMailbox = make
        mailboxes = [:]
    }

    private func mailbox(for account: Account) -> (any AutoDraftMailbox)? {
        if let existing = mailboxes[account.id] { return existing }
        guard let made = makeMailbox?(account) else { return nil }
        mailboxes[account.id] = made
        return made
    }

    /// One look at every account's Inbox.
    func runPass(accounts: [Account]) async {
        guard settings.isReady, settings.autoDraftReplies, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        var budget = Self.callsPerPass
        do {
            for account in accounts where budget > 0 {
                guard let mailbox = mailbox(for: account) else { continue }
                budget = try await draft(in: account, mailbox: mailbox, budget: budget)
            }
            lastError = nil
        } catch {
            // Claude turned off, no login, offline: try again next pass.
            lastError = error.localizedDescription
            log.error("Auto-draft pass stopped: \(error.localizedDescription, privacy: .public)")
        }
        persist()
    }

    private func draft(in account: Account, mailbox: any AutoDraftMailbox, budget: Int) async throws -> Int {
        var budget = budget
        var labelNames: [GmailLabel]?
        for summary in try await mailbox.inbox() where budget > 0 {
            guard AutoDraftPolicy.skipReason(summary, accountEmail: account.email) == nil,
                  let received = AutoDraftPolicy.lastReceived(in: summary) else { continue }
            let id = ClaudeDraftRecord.id(accountID: account.id, threadID: summary.id, messageID: received.id)
            guard records[id] == nil else { continue }

            // Excluded labels are checked before anything about the mail leaves the Mac.
            if labelNames == nil { labelNames = (try? await mailbox.labels()) ?? [] }
            let names = GmailLabelDirectory.names(for: summary.labelIDs, in: labelNames ?? [])
            guard settings.excludedLabel(in: names) == nil else { continue }

            let sender = received.senderEmail.lowercased()
            if writtenTo[sender] == nil { writtenTo[sender] = try await mailbox.hasWrittenTo(sender) }
            guard writtenTo[sender] == true else { continue }

            let conversation = try await mailbox.conversation(id: summary.id)
            guard AutoDraftPolicy.skipReason(conversation, accountEmail: account.email) == nil else { continue }
            let engine = try settings.client(forMailLabeled: names)
            budget -= 1
            let request = ClaudeRequest(
                system: [AutoDraftPolicy.systemPrompt],
                user: AutoDraftPolicy.prompt(for: conversation, accountEmail: account.email, accountName: account.name),
                effort: .medium, schema: AutoDraftPolicy.schema, feature: .drafts
            )
            let decision: AutoDraftPolicy.Decision
            do {
                decision = try await engine.decode(AutoDraftPolicy.Decision.self, from: request)
            } catch ClaudeError.refused {
                remember(account: account, threadID: summary.id, messageID: received.id, state: .noReplyNeeded, reason: "Claude declined")
                continue
            }
            let text = decision.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard decision.needsReply, !text.isEmpty else {
                remember(account: account, threadID: summary.id, messageID: received.id, state: .noReplyNeeded, reason: decision.reason)
                continue
            }
            var base = ComposeDraft.reply(to: conversation.presentation(includingBodies: true), accountEmail: account.email)
            base.accountID = account.id
            base.gmailThreadID = conversation.id
            let reply = AutoDraftPolicy.reply(text, base: base, signatureHTML: await mailbox.signature())
            let ref = try await mailbox.saveDraft(reply)
            let record = ClaudeDraftRecord(accountID: account.id, threadID: summary.id, messageID: received.id, state: .ready,
                                           draftID: ref.id, draftMessageID: ref.messageID, text: text, reason: decision.reason, createdAt: .now)
            records[record.id] = record
            persist()
            log.info("Saved a Claude draft in one thread")
        }
        return budget
    }

    private func remember(account: Account, threadID: String, messageID: String, state: ClaudeDraftRecord.State, reason: String) {
        let record = ClaudeDraftRecord(accountID: account.id, threadID: threadID, messageID: messageID, state: state,
                                       text: "", reason: reason, createdAt: .now)
        records[record.id] = record
    }

    private func persist() {
        do { try store?.save(Array(records.values)) }
        catch { log.error("Could not save Claude draft records: \(error.localizedDescription, privacy: .public)") }
    }

    #if DEBUG
    /// Design preview only: shows these drafts without saving them.
    func showPreviewDrafts(_ preview: [ClaudeDraftRecord]) {
        for record in preview { records[record.id] = record }
    }
    #endif

    // MARK: Reader

    /// The waiting draft for a thread, if any.
    func readyDraft(threadID: String) -> ClaudeDraftRecord? {
        records.values.filter { $0.threadID == threadID && $0.state == .ready }.max { $0.createdAt < $1.createdAt }
    }

    /// The conversation without the draft the card shows, so it does not appear twice.
    func hidingDraft(in conversation: GmailConversation) -> GmailConversation {
        guard let hidden = readyDraft(threadID: conversation.id)?.draftMessageID, conversation.messages.contains(where: { $0.id == hidden }) else { return conversation }
        return GmailConversation(id: conversation.id, subject: conversation.subject, messages: conversation.messages.filter { $0.id != hidden })
    }

    private func update(_ record: ClaudeDraftRecord, to state: ClaudeDraftRecord.State) {
        records[record.id]?.state = state
        persist()
    }

    private func account(for record: ClaudeDraftRecord) -> Account? {
        guard let session = hub?.sessions.first(where: { $0.id == record.accountID }) else {
            return mailboxes[record.accountID] != nil ? Account(id: record.accountID, email: "", name: nil) : nil
        }
        return Account(id: session.id, email: session.email, name: session.identity.name)
    }

    /// Drops the card when the draft was sent or deleted somewhere else.
    func checkStillThere(_ record: ClaudeDraftRecord) async {
        guard let draftID = record.draftID, let account = account(for: record), let mailbox = mailbox(for: account),
              let exists = try? await mailbox.draftExists(id: draftID), !exists else { return }
        update(record, to: .gone)
    }

    /// Sends the Gmail draft as it is. Only ever called from the user's click.
    func send(_ record: ClaudeDraftRecord) async throws {
        guard let draftID = record.draftID, let account = account(for: record), let mailbox = mailbox(for: account) else {
            throw GmailError.signInRequired
        }
        try await mailbox.sendDraft(id: draftID)
        update(record, to: .sent)
        await hub?.refresh()
    }

    /// Deletes the Gmail draft. Only ever called from the user's click.
    func dismiss(_ record: ClaudeDraftRecord) async throws {
        guard let draftID = record.draftID, let account = account(for: record), let mailbox = mailbox(for: account) else {
            throw GmailError.signInRequired
        }
        try await mailbox.deleteDraft(id: draftID)
        update(record, to: .dismissed)
        await hub?.refresh()
    }

    /// The draft as a message to edit. From then on it is the user's own draft and the card goes away.
    func edit(_ record: ClaudeDraftRecord) async throws -> ComposeDraft? {
        guard let hub else { return nil }
        let draft = try await hub.openDraft(ConversationKey(accountID: record.accountID, threadID: record.threadID))
        update(record, to: .edited)
        return draft
    }
}
