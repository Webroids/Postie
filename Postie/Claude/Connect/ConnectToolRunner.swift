import Foundation

/// The Gmail side of the MCP tools, for one account.
protocol ConnectMailbox {
    var accountEmail: String { get }
    func search(_ query: String, max: Int) async throws -> [GmailConversation]
    func inbox(max: Int) async throws -> [GmailConversation]
    func conversation(id: String) async throws -> GmailConversation
    func labels() async throws -> [GmailLabel]
    func signature() async -> String?
    func saveDraft(_ draft: ComposeDraft) async throws -> GmailDraftRef
    func draftContent(id: String) async throws -> GmailDraftContent
    func sendDraft(id: String) async throws
    func archive(threadID: String) async throws
    func setRead(_ read: Bool, threadID: String) async throws
}

nonisolated enum ConnectToolError: Error, LocalizedError, Equatable {
    case missing(String)
    case excluded
    case unknownAccount(String)
    case noAccount

    var errorDescription: String? {
        switch self {
        case .missing(let name): "Missing argument: \(name)."
        case .excluded: "This mail has a label the user excluded from Claude in Postie's settings."
        case .unknownAccount(let email): "No Postie account for \(email)."
        case .noAccount: "Postie has no Gmail account connected."
        }
    }
}

/// Runs one tool and turns the result into JSON text for Claude. Mail with an excluded label never leaves it.
final class ConnectToolRunner {
    private let settings: ClaudeSettings
    private let mailbox: (String?) throws -> any ConnectMailbox
    /// Labels loaded for the current call. Started afresh with each one, so a label added in Gmail counts at once.
    private var labelCache: [String: [GmailLabel]] = [:]
    private var gates: [String: ClaudeMailGate] = [:]

    init(settings: ClaudeSettings = .shared, mailbox: @escaping (String?) throws -> any ConnectMailbox) {
        self.settings = settings
        self.mailbox = mailbox
    }

    func run(_ tool: ConnectTool, _ arguments: [String: Any]) async throws -> String {
        let box = try mailbox(arguments["account"] as? String)
        labelCache = [:]
        gates = [:]
        switch tool {
        case .searchMail:
            let query = try string("query", in: arguments)
            let threads = try await box.search(query, max: clamp(arguments["max_results"], default: 10))
            return try await summaries(threads, in: box)
        case .listInbox:
            var threads = try await box.inbox(max: 25)
            if arguments["unread_only"] as? Bool == true { threads = threads.filter(\.isUnread) }
            return try await summaries(Array(threads.prefix(clamp(arguments["max_results"], default: 15))), in: box)
        case .readThread:
            let thread = try await allowedThread(try string("thread_id", in: arguments), in: box)
            return Self.json([
                "thread_id": thread.id, "subject": thread.subject,
                "labels": try await labelNames(thread, in: box),
                "messages": thread.messages.map { message in
                    var entry: [String: Any] = [
                        "from": message.senderName.isEmpty ? message.senderEmail : "\(message.senderName) <\(message.senderEmail)>",
                        "to": message.recipient, "date": message.date.formatted(.iso8601),
                        "body": String(message.body.prefix(20_000))
                    ]
                    if !message.cc.isEmpty { entry["cc"] = message.cc }
                    if message.labelIDs.contains("DRAFT") { entry["draft"] = true }
                    if !message.attachments.isEmpty { entry["attachments"] = message.attachments.map(\.filename) }
                    return entry
                }
            ])
        case .createDraft:
            let draft = try await makeDraft(arguments, in: box)
            let ref = try await box.saveDraft(draft)
            return Self.json(["draft_id": ref.id, "thread_id": ref.threadID, "saved": true, "sent": false])
        case .archive:
            let thread = try await allowedThread(try string("thread_id", in: arguments), in: box)
            try await box.archive(threadID: thread.id)
            return Self.json(["thread_id": thread.id, "archived": true])
        case .markRead:
            let thread = try await allowedThread(try string("thread_id", in: arguments), in: box)
            let read = arguments["read"] as? Bool ?? true
            try await box.setRead(read, threadID: thread.id)
            return Self.json(["thread_id": thread.id, "read": read])
        case .sendDraft:
            let id = try string("draft_id", in: arguments)
            let content = try await box.draftContent(id: id)
            if !content.ref.threadID.isEmpty { _ = try await allowedThread(content.ref.threadID, in: box) }
            try await box.sendDraft(id: id)
            return Self.json(["draft_id": id, "sent": true, "to": content.to, "subject": content.subject])
        }
    }

    /// What the user sees in the confirmation and the activity log.
    func describe(_ tool: ConnectTool, _ arguments: [String: Any]) async -> (summary: String, detail: String) {
        let box = try? mailbox(arguments["account"] as? String)
        switch tool {
        case .searchMail:
            return ("Searched for “\(arguments["query"] as? String ?? "")”", "")
        case .listInbox:
            return ("Listed the Inbox", "")
        case .readThread, .archive, .markRead:
            let id = arguments["thread_id"] as? String ?? ""
            let subject = (try? await box?.conversation(id: id))?.subject ?? id
            let verb = tool == .readThread ? "Read" : tool == .archive ? "Archive" : ((arguments["read"] as? Bool ?? true) ? "Mark as read" : "Mark as unread")
            return ("\(verb) “\(subject)”", "")
        case .createDraft:
            let to = arguments["to"] as? String ?? ""
            let body = arguments["body"] as? String ?? ""
            return (to.isEmpty ? "Draft a reply" : "Draft to \(to)", String(body.prefix(400)))
        case .sendDraft:
            guard let id = arguments["draft_id"] as? String, let content = try? await box?.draftContent(id: id) else {
                return ("Send a draft", "")
            }
            return ("Send “\(content.subject)” to \(content.to)", String(content.text.prefix(400)))
        }
    }

    // MARK: Helpers

    private func string(_ name: String, in arguments: [String: Any]) throws -> String {
        guard let value = (arguments[name] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw ConnectToolError.missing(name)
        }
        return value
    }

    private func clamp(_ value: Any?, default fallback: Int) -> Int {
        min(max((value as? Int) ?? fallback, 1), 25)
    }

    private func labelNames(_ thread: GmailConversation, in box: any ConnectMailbox) async throws -> [String] {
        GmailLabelDirectory.names(for: thread.labelIDs.sorted(), in: try await labels(of: box))
    }

    private func labels(of box: any ConnectMailbox) async throws -> [GmailLabel] {
        if let loaded = labelCache[box.accountEmail] { return loaded }
        let loaded = try await box.labels()
        labelCache[box.accountEmail] = loaded
        return loaded
    }

    private func isExcluded(_ thread: GmailConversation, in box: any ConnectMailbox) async throws -> Bool {
        let gate = gates[box.accountEmail] ?? ClaudeMailGate(settings: settings) { [weak self] _ in
            let loaded = try await box.labels()
            self?.labelCache[box.accountEmail] = loaded
            return loaded
        }
        gates[box.accountEmail] = gate
        return try await !gate.allows(labelIDs: thread.labelIDs, accountID: box.accountEmail)
    }

    private func allowedThread(_ id: String, in box: any ConnectMailbox) async throws -> GmailConversation {
        let thread = try await box.conversation(id: id)
        if try await isExcluded(thread, in: box) { throw ConnectToolError.excluded }
        return thread
    }

    private func summaries(_ threads: [GmailConversation], in box: any ConnectMailbox) async throws -> String {
        var rows: [[String: Any]] = []
        var leftOut = 0
        for thread in threads {
            if try await isExcluded(thread, in: box) { leftOut += 1; continue }
            let latest = thread.messages.last { !$0.labelIDs.contains("DRAFT") } ?? thread.messages.last
            rows.append([
                "thread_id": thread.id, "subject": thread.subject,
                "from": latest.map { $0.senderName.isEmpty ? $0.senderEmail : "\($0.senderName) <\($0.senderEmail)>" } ?? "",
                "date": thread.latestDate.formatted(.iso8601), "snippet": latest?.snippet ?? "",
                "unread": thread.isUnread, "messages": thread.messages.count
            ])
        }
        var result: [String: Any] = ["account": box.accountEmail, "threads": rows]
        if leftOut > 0 { result["excluded_by_user"] = leftOut }
        return Self.json(result)
    }

    private func makeDraft(_ arguments: [String: Any], in box: any ConnectMailbox) async throws -> ComposeDraft {
        let body = try string("body", in: arguments)
        let signature = await box.signature()
        if let threadID = arguments["thread_id"] as? String, !threadID.isEmpty {
            let thread = try await allowedThread(threadID, in: box)
            var base = ComposeDraft.reply(to: thread.presentation(includingBodies: true), accountEmail: box.accountEmail)
            base.gmailThreadID = thread.id
            if let cc = arguments["cc"] as? String { base.cc = cc }
            return AutoDraftPolicy.reply(body, base: base, signatureHTML: signature)
        }
        let to = try string("to", in: arguments)
        var draft = ComposeDraft(recipient: to, cc: arguments["cc"] as? String ?? "", subject: arguments["subject"] as? String ?? "")
        let signatureHTML = signature.map { HTMLText.emptyLine + "<div class=\"gmail_signature\">\($0)</div>" } ?? ""
        draft.html = ClaudeWriter.html(for: body) + signatureHTML
        draft.body = body
        draft.ownText = body
        return draft
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The real thing: a GmailAPI of its own per account.
final class GmailConnectMailbox: ConnectMailbox {
    let accountEmail: String
    private let accountID: String
    private let hub: MailHub
    private let api: GmailAPI
    private let drafts: GmailAutoDraftMailbox
    private let tokens: @MainActor @Sendable () async throws -> String

    init(hub: MailHub, accountID: String, accountEmail: String) {
        self.hub = hub
        self.accountID = accountID
        self.accountEmail = accountEmail
        let tokens: @MainActor @Sendable () async throws -> String = { [accounts = hub.accounts] in try await accounts.accessToken(for: accountID) }
        self.tokens = tokens
        api = GmailAPI(accessToken: tokens)
        drafts = GmailAutoDraftMailbox(hub: hub, accountID: accountID, accountEmail: accountEmail)
    }

    func search(_ query: String, max: Int) async throws -> [GmailConversation] {
        Array(try await api.search(query, in: nil, pageToken: nil).conversations.prefix(max))
    }

    func inbox(max: Int) async throws -> [GmailConversation] {
        Array(try await api.mailbox(.inbox, pageToken: nil).conversations.prefix(max))
    }

    func conversation(id: String) async throws -> GmailConversation { try await api.conversation(id: id) }
    func labels() async throws -> [GmailLabel] { try await GmailLabelDirectory(accessToken: tokens).labels() }
    func signature() async -> String? { await hub.signature(for: accountID) }
    func saveDraft(_ draft: ComposeDraft) async throws -> GmailDraftRef { try await drafts.saveDraft(draft) }
    func draftContent(id: String) async throws -> GmailDraftContent { try await api.draftContent(id: id) }
    func sendDraft(id: String) async throws { try await drafts.sendDraft(id: id) }
    func archive(threadID: String) async throws { try await api.archive(threadID: threadID) }
    func setRead(_ read: Bool, threadID: String) async throws { try await api.setLabel("UNREAD", on: !read, threadID: threadID) }
}
