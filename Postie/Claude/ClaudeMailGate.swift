import Foundation

/// Decides which mail may go to Claude. Every feature that sends mail content asks here instead of matching labels itself.
///
/// It fails closed: while the user has excluded labels and an account's labels cannot be loaded, nothing from
/// that account passes, because Gmail puts IDs such as "Label_42" on mail and only the label list gives their names.
/// The same goes for a label that is not in the list, and for a draft that may quote mail nobody can name.
/// Labels are remembered for the gate's lifetime, so make one per piece of work; a label renamed in Gmail counts the next time.
@MainActor
final class ClaudeMailGate {
    private let settings: ClaudeSettings
    private let loadLabels: (_ accountID: String) async throws -> [GmailLabel]
    private var labels: [String: [GmailLabel]] = [:]
    /// Label IDs that were still missing after the list was loaded again, per account.
    private var missing: [String: Set<String>] = [:]

    init(settings: ClaudeSettings, loadLabels: @escaping (_ accountID: String) async throws -> [GmailLabel]) {
        self.settings = settings
        self.loadLabels = loadLabels
    }

    /// Labels straight from Gmail.
    convenience init(settings: ClaudeSettings, accounts: AccountStore) {
        self.init(settings: settings) { id in
            try await GmailLabelDirectory { try await accounts.accessToken(for: id) }.labels()
        }
    }

    /// Whether mail with these Gmail label IDs may be sent. Throws when the labels cannot be loaded.
    func allows(labelIDs: Set<String>, accountID: String) async throws -> Bool {
        do {
            try await check(labelIDs, accountID: accountID)
            return true
        } catch ClaudeError.excludedLabel, ClaudeError.unknownLabels {
            return false
        }
    }

    /// Claude, for a request that contains mail from these threads. Throws `ClaudeError.excludedLabel` when one of them
    /// carries an excluded label, and `ClaudeError.unknownLabels` when that cannot be known.
    func engine(forThreads threads: [(accountID: String, labelIDs: Set<String>)]) async throws -> any ClaudeEngine {
        for thread in threads { try await check(thread.labelIDs, accountID: thread.accountID) }
        return try settings.client(forMailLabeled: [])
    }

    /// Claude, for a request that contains a draft with this mail in it.
    func engine(quoting mail: QuotedMail, labelsOfThread: (ConversationKey) async throws -> Set<String>) async throws -> any ClaudeEngine {
        // Nothing is excluded, so it does not matter what the draft quotes.
        guard !settings.excludedLabels.isEmpty else { return try await engine(forThreads: []) }
        switch mail {
        case .nothing: return try await engine(forThreads: [])
        case .thread(let key): return try await engine(forThreads: [(key.accountID, try await labelsOfThread(key))])
        case .unknown: throw ClaudeError.unknownLabels
        }
    }

    private func check(_ labelIDs: Set<String>, accountID: String) async throws {
        // Nothing is excluded, so there is nothing to look up and no reason to fail.
        guard !settings.excludedLabels.isEmpty else { return }
        var known = try await knownLabels(accountID)
        // Gmail's own labels, such as INBOX, are their own name. Only the user's need the list.
        func unnamed() -> Set<String> { labelIDs.filter { id in id.hasPrefix("Label_") && !known.contains { $0.id == id } } }
        if !unnamed().isSubset(of: missing[accountID] ?? []) {
            // Created after the list was loaded.
            labels[accountID] = nil
            known = try await knownLabels(accountID)
            missing[accountID, default: []].formUnion(unnamed())
        }
        if let label = settings.excludedLabel(in: GmailLabelDirectory.names(for: labelIDs.sorted(), in: known)) {
            throw ClaudeError.excludedLabel(label)
        }
        guard unnamed().isEmpty else { throw ClaudeError.unknownLabels }
    }

    private func knownLabels(_ accountID: String) async throws -> [GmailLabel] {
        if let loaded = labels[accountID] { return loaded }
        let loaded = try await loadLabels(accountID)
        labels[accountID] = loaded
        return loaded
    }
}
