import Foundation

/// What a tool may do, as the "Claude may" section in Settings groups it.
nonisolated enum ConnectPermissionGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case read, draft, organize, send
    var id: Self { self }

    var title: String {
        switch self {
        case .read: String(localized: "Read and search mail")
        case .draft: String(localized: "Write drafts")
        case .organize: String(localized: "Archive and mark as read")
        case .send: String(localized: "Send mail")
        }
    }

    /// Reading and drafting change nothing anyone else sees; archiving and sending do.
    var defaultPolicy: ConnectPolicy {
        switch self {
        case .read, .draft: .allow
        case .organize, .send: .ask
        }
    }
}

nonisolated enum ConnectPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case allow, ask, never
    var id: Self { self }

    var title: String {
        switch self {
        case .allow: String(localized: "Allow")
        case .ask: String(localized: "Ask first")
        case .never: String(localized: "Never")
        }
    }
}

/// The tools Claude gets. Postie is the single source: the helper only passes this list on.
/// There is deliberately no delete tool.
nonisolated enum ConnectTool: String, CaseIterable, Sendable {
    case searchMail = "search_mail"
    case listInbox = "list_inbox"
    case readThread = "read_thread"
    case createDraft = "create_draft"
    case archive
    case markRead = "mark_read"
    case sendDraft = "send_draft"

    var group: ConnectPermissionGroup {
        switch self {
        case .searchMail, .listInbox, .readThread: .read
        case .createDraft: .draft
        case .archive, .markRead: .organize
        case .sendDraft: .send
        }
    }

    var title: String {
        switch self {
        case .searchMail: "Search mail"
        case .listInbox: "List Inbox"
        case .readThread: "Read thread"
        case .createDraft: "Create draft"
        case .archive: "Archive"
        case .markRead: "Mark as read"
        case .sendDraft: "Send draft"
        }
    }

    var description: String {
        switch self {
        case .searchMail:
            "Search the user's Gmail with Gmail search syntax (from:, to:, subject:, after:YYYY/MM/DD, has:attachment, quotes, OR). Returns matching threads, newest first."
        case .listInbox:
            "List the newest threads in the user's Inbox."
        case .readThread:
            "Read one thread: every message with sender, recipients, date and plain-text body."
        case .createDraft:
            "Save a draft in Gmail, as a reply in a thread (give thread_id) or as a new message (give to and subject). The user's signature is added. It is not sent."
        case .archive:
            "Archive a thread: remove it from the Inbox. Nothing is deleted."
        case .markRead:
            "Mark a thread as read, or as unread with read set to false."
        case .sendDraft:
            "Send a Gmail draft exactly as it is saved. Postie may ask the user first."
        }
    }

    private static let account: JSONValue = ["type": "string", "description": "Email address of the account to use. Defaults to the default account."]

    var inputSchema: JSONValue {
        switch self {
        case .searchMail:
            ["type": "object", "properties": [
                "query": ["type": "string", "description": "Gmail search query."],
                "max_results": ["type": "integer", "description": "1 to 25, default 10."],
                "account": Self.account
            ], "required": ["query"]]
        case .listInbox:
            ["type": "object", "properties": [
                "max_results": ["type": "integer", "description": "1 to 25, default 15."],
                "unread_only": ["type": "boolean"],
                "account": Self.account
            ]]
        case .readThread:
            ["type": "object", "properties": ["thread_id": ["type": "string"], "account": Self.account], "required": ["thread_id"]]
        case .createDraft:
            ["type": "object", "properties": [
                "body": ["type": "string", "description": "Plain text. No signature, no quoted text."],
                "thread_id": ["type": "string", "description": "Reply in this thread; recipients and subject follow the thread."],
                "to": ["type": "string", "description": "Comma-separated addresses, for a new message."],
                "cc": ["type": "string"],
                "subject": ["type": "string", "description": "For a new message."],
                "account": Self.account
            ], "required": ["body"]]
        case .archive:
            ["type": "object", "properties": ["thread_id": ["type": "string"], "account": Self.account], "required": ["thread_id"]]
        case .markRead:
            ["type": "object", "properties": [
                "thread_id": ["type": "string"], "read": ["type": "boolean", "description": "Default true."], "account": Self.account
            ], "required": ["thread_id"]]
        case .sendDraft:
            ["type": "object", "properties": ["draft_id": ["type": "string"], "account": Self.account], "required": ["draft_id"]]
        }
    }

    /// The MCP tool definition, as tools/list returns it.
    var definition: [String: Any] {
        var annotations: [String: Any] = ["title": title, "readOnlyHint": group == .read, "destructiveHint": self == .sendDraft]
        if group == .read { annotations["openWorldHint"] = false }
        return ["name": rawValue, "description": description, "inputSchema": inputSchema.foundationObject, "annotations": annotations]
    }
}

extension JSONValue {
    /// The value as Foundation objects for JSONSerialization.
    nonisolated var foundationObject: Any {
        switch self {
        case .string(let value): value
        case .number(let value): value.rounded() == value && abs(value) < 1e15 ? Int(value) as Any : value
        case .bool(let value): value
        case .array(let values): values.map(\.foundationObject)
        case .object(let values): values.mapValues(\.foundationObject)
        case .null: NSNull()
        }
    }
}
