import Foundation

/// The Gmail side of auto-drafting, for one account.
protocol AutoDraftMailbox {
    /// Inbox threads with metadata, newest first.
    func inbox() async throws -> [GmailConversation]
    /// One thread with message bodies.
    func conversation(id: String) async throws -> GmailConversation
    func labels() async throws -> [GmailLabel]
    /// Whether the account has ever sent mail to this address.
    func hasWrittenTo(_ address: String) async throws -> Bool
    func signature() async -> String?
    func saveDraft(_ draft: ComposeDraft) async throws -> GmailDraftRef
    /// Whether the draft still exists in Gmail.
    func draftExists(id: String) async throws -> Bool
    /// Sends the draft exactly as it is saved in Gmail.
    func sendDraft(id: String) async throws
    func deleteDraft(id: String) async throws
}

/// The real thing: its own GmailAPI, so it works whatever folder Postie is showing.
final class GmailAutoDraftMailbox: AutoDraftMailbox {
    private let hub: MailHub
    private let accountID: String
    private let accountEmail: String
    private let api: GmailAPI
    private let tokens: @MainActor @Sendable () async throws -> String

    init(hub: MailHub, accountID: String, accountEmail: String) {
        self.hub = hub
        self.accountID = accountID
        self.accountEmail = accountEmail
        let tokens: @MainActor @Sendable () async throws -> String = { [accounts = hub.accounts] in try await accounts.accessToken(for: accountID) }
        self.tokens = tokens
        api = GmailAPI(accessToken: tokens)
    }

    func inbox() async throws -> [GmailConversation] {
        try await api.mailbox(.inbox, pageToken: nil).conversations
    }

    func conversation(id: String) async throws -> GmailConversation {
        try await api.conversation(id: id)
    }

    func labels() async throws -> [GmailLabel] {
        try await GmailLabelDirectory(accessToken: tokens).labels()
    }

    func hasWrittenTo(_ address: String) async throws -> Bool {
        // Quotes keep an address with unusual characters one search term.
        !(try await api.search("to:\"\(address)\"", in: .sent, pageToken: nil).conversations.isEmpty)
    }

    func signature() async -> String? {
        await hub.signature(for: accountID)
    }

    func saveDraft(_ draft: ComposeDraft) async throws -> GmailDraftRef {
        let message = OutgoingMessage(
            from: accountEmail, to: draft.recipient, cc: draft.cc, bcc: draft.bcc, subject: draft.subject, body: draft.body,
            htmlBody: draft.html.map(Self.htmlDocument), attachments: [], threadID: draft.gmailThreadID
        )
        return try await api.saveDraft(message, draftID: nil)
    }

    func draftExists(id: String) async throws -> Bool {
        do {
            _ = try await api.draftContent(id: id)
            return true
        } catch GmailError.http(404) {
            return false
        }
    }

    func sendDraft(id: String) async throws {
        // GmailAPI.sendDraft saves a message first; this sends what Gmail has, so an edit made elsewhere is kept.
        var request = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/drafts/send")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + (try await tokens()), forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id])
        let response = try await GmailURLTransport().send(request)
        guard (200..<300).contains(response.statusCode) else { throw GmailError.http(response.statusCode) }
    }

    func deleteDraft(id: String) async throws {
        try await api.deleteDraft(id: id)
    }

    private static func htmlDocument(_ fragment: String) -> String {
        "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=UTF-8\"></head><body>\(fragment)</body></html>"
    }
}
