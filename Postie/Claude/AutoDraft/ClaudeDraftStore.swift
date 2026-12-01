import Foundation

/// What happened to one received message: Claude was asked once, and the answer is remembered.
nonisolated struct ClaudeDraftRecord: Codable, Equatable, Sendable, Identifiable {
    enum State: String, Codable, Sendable {
        /// A Gmail draft is waiting; the reader shows the card.
        case ready
        /// Claude said no reply is needed, or the thread was skipped after the Claude call.
        case noReplyNeeded
        case dismissed
        case sent
        /// Opened in the composer: from now on it is the user's own draft.
        case edited
        /// The draft disappeared (sent or deleted in another client).
        case gone
        case failed
    }

    let accountID: String
    let threadID: String
    /// The received message the draft answers.
    let messageID: String
    var state: State
    var draftID: String?
    /// The draft's message ID, so the reader can hide the draft while the card shows it.
    var draftMessageID: String?
    var text: String
    var reason: String
    let createdAt: Date

    var id: String { Self.id(accountID: accountID, threadID: threadID, messageID: messageID) }

    static func id(accountID: String, threadID: String, messageID: String) -> String {
        "\(accountID)/\(threadID)/\(messageID)"
    }
}

/// The drafter's memory, in one small JSON file beside Postie's other data. Old entries are dropped.
nonisolated struct ClaudeDraftStore: Sendable {
    let url: URL
    static let keepFor: TimeInterval = 30 * 24 * 3600

    static var standard: ClaudeDraftStore {
        let folder = URL.applicationSupportDirectory.appending(path: "Postie", directoryHint: .isDirectory)
        return ClaudeDraftStore(url: folder.appending(path: "ClaudeDrafts.json"))
    }

    func load(now: Date = .now) -> [ClaudeDraftRecord] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder.iso8601.decode([ClaudeDraftRecord].self, from: data) else { return [] }
        return records.filter { now.timeIntervalSince($0.createdAt) < Self.keepFor }
    }

    func save(_ records: [ClaudeDraftRecord]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.iso8601.encode(records).write(to: url, options: .atomic)
    }
}

private nonisolated extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private nonisolated extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
