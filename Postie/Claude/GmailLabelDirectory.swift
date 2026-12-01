import Foundation

nonisolated struct GmailLabel: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    /// "system" or "user".
    let type: String?

    var isUserLabel: Bool { type == "user" }
}

/// Lists an account's Gmail labels, so Settings can offer them and the privacy check can turn
/// a message's label IDs into the names the user excluded. Lives here so Postie's GmailAPI stays untouched.
nonisolated struct GmailLabelDirectory: Sendable {
    private let transport: any GmailTransport
    private let accessToken: @MainActor @Sendable () async throws -> String

    init(transport: any GmailTransport = GmailURLTransport(), accessToken: @escaping @MainActor @Sendable () async throws -> String) {
        self.transport = transport
        self.accessToken = accessToken
    }

    func labels() async throws -> [GmailLabel] {
        struct Page: Decodable { let labels: [GmailLabel]? }
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/labels")!
        components.queryItems = [URLQueryItem(name: "fields", value: "labels(id,name,type)")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw GmailError.http(response.statusCode) }
        guard let page = try? JSONDecoder().decode(Page.self, from: response.data) else { throw GmailError.invalidResponse }
        return page.labels ?? []
    }

    /// Every label on a thread's messages, without loading the messages.
    func labelIDs(ofThread threadID: String) async throws -> Set<String> {
        struct Thread: Decodable { struct Message: Decodable { let labelIds: [String]? }; let messages: [Message]? }
        guard let encoded = threadID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { throw GmailError.invalidResponse }
        var components = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/threads/" + encoded)!
        components.queryItems = [URLQueryItem(name: "format", value: "minimal"), URLQueryItem(name: "fields", value: "messages(labelIds)")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw GmailError.http(response.statusCode) }
        guard let thread = try? JSONDecoder().decode(Thread.self, from: response.data) else { throw GmailError.invalidResponse }
        return Set((thread.messages ?? []).flatMap { $0.labelIds ?? [] })
    }

    /// Names for a message's label IDs. Unknown IDs pass through, so system labels still match by ID.
    static func names(for labelIDs: some Sequence<String>, in labels: [GmailLabel]) -> [String] {
        let byID = Dictionary(labels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return labelIDs.map { byID[$0] ?? $0 }
    }
}
