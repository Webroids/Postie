import Foundation

/// Decides which mail may go to Claude. Every feature that sends mail content asks here instead of matching labels itself.
///
/// It fails closed: while the user has excluded labels and an account's labels cannot be loaded, nothing from
/// that account passes, because Gmail puts IDs such as "Label_42" on mail and only the label list gives their names.
/// Labels are remembered for the gate's lifetime, so make one per piece of work; a label renamed or added in Gmail
/// counts the next time.
@MainActor
final class ClaudeMailGate {
    private let settings: ClaudeSettings
    private let loadLabels: (_ accountID: String) async throws -> [GmailLabel]
    private var labels: [String: [GmailLabel]] = [:]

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

    /// Whether mail with these Gmail label IDs may be sent. Throws when that cannot be known.
    func allows(labelIDs: Set<String>, accountID: String) async throws -> Bool {
        try await excludedLabel(on: labelIDs, accountID: accountID) == nil
    }

    /// Claude, for a request that contains mail from these threads. Throws `ClaudeError.excludedLabel` when one of them
    /// carries an excluded label.
    func engine(forThreads threads: [(accountID: String, labelIDs: Set<String>)]) async throws -> any ClaudeEngine {
        for thread in threads {
            if let label = try await excludedLabel(on: thread.labelIDs, accountID: thread.accountID) { throw ClaudeError.excludedLabel(label) }
        }
        return try settings.client(forMailLabeled: [])
    }

    private func excludedLabel(on labelIDs: Set<String>, accountID: String) async throws -> String? {
        // Nothing is excluded, so there is nothing to look up and no reason to fail.
        guard !settings.excludedLabels.isEmpty else { return nil }
        let known: [GmailLabel]
        if let loaded = labels[accountID] { known = loaded } else {
            known = try await loadLabels(accountID)
            labels[accountID] = known
        }
        return settings.excludedLabel(in: GmailLabelDirectory.names(for: labelIDs.sorted(), in: known))
    }
}
