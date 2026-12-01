import Foundation

/// Every tool call Claude made through postie-mcp, newest first, as Settings shows it.
nonisolated struct ConnectActivity: Codable, Equatable, Identifiable, Sendable {
    enum Outcome: String, Codable, Sendable {
        /// Ran without asking (policy Allow).
        case done
        /// The user clicked Allow.
        case approved
        /// The user clicked Don't Allow.
        case declined
        /// Turned off in Settings (policy Never, or Claude access off).
        case blocked
        case failed

        var title: String {
            switch self {
            case .done: String(localized: "Done")
            case .approved: String(localized: "Allowed by you")
            case .declined: String(localized: "Declined by you")
            case .blocked: String(localized: "Blocked")
            case .failed: String(localized: "Failed")
            }
        }
    }

    var id = UUID()
    let date: Date
    let client: String
    let tool: String
    let summary: String
    let outcome: Outcome
    var detail: String = ""

    /// "claude-ai" is Claude Desktop's MCP client name.
    var clientTitle: String {
        switch client {
        case "claude-ai": "Claude Desktop"
        case "claude-code": "Claude Code"
        default: client
        }
    }
}

nonisolated struct ConnectActivityLog: Sendable {
    let url: URL
    static let limit = 300

    static var standard: ConnectActivityLog {
        ConnectActivityLog(url: URL.applicationSupportDirectory.appending(path: "Postie/ClaudeActivity.json"))
    }

    func load() -> [ConnectActivity] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ConnectActivity].self, from: data)) ?? []
    }

    func save(_ entries: [ConnectActivity]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Array(entries.prefix(Self.limit))).write(to: url, options: .atomic)
    }
}
