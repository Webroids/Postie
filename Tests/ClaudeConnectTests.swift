import Foundation
import Testing
@testable import Postie

/// Plays Gmail for the MCP tools.
@MainActor
final class FakeConnectMailbox: ConnectMailbox {
    let accountID = "acct"
    let accountEmail = AutoDraftFixtures.me
    var threads: [GmailConversation]
    var labelList: [GmailLabel] = []
    private(set) var saved: [ComposeDraft] = []
    private(set) var sent: [String] = []
    private(set) var archived: [String] = []
    private(set) var readChanges: [(String, Bool)] = []

    init(_ threads: [GmailConversation]) { self.threads = threads }

    func search(_ query: String, max: Int) async throws -> [GmailConversation] { Array(threads.prefix(max)) }
    func inbox(max: Int) async throws -> [GmailConversation] { Array(threads.prefix(max)) }
    func conversation(id: String) async throws -> GmailConversation {
        guard let thread = threads.first(where: { $0.id == id }) else { throw GmailError.http(404) }
        return thread
    }
    func labels() async throws -> [GmailLabel] { labelList }
    func signature() async -> String? { "Alex" }
    func saveDraft(_ draft: ComposeDraft) async throws -> GmailDraftRef {
        saved.append(draft)
        return GmailDraftRef(id: "d\(saved.count)", messageID: "dm\(saved.count)", threadID: draft.gmailThreadID ?? "new")
    }
    func draftContent(id: String) async throws -> GmailDraftContent {
        GmailDraftContent(ref: GmailDraftRef(id: id, messageID: "dm", threadID: "t1"), subject: "Re: Coffee", to: "james@example.com",
                          cc: "", bcc: "", text: "Thursday works.", html: nil, attachments: [], isReply: true)
    }
    func sendDraft(id: String) async throws { sent.append(id) }
    func archive(threadID: String) async throws { archived.append(threadID) }
    func setRead(_ read: Bool, threadID: String) async throws { readChanges.append((threadID, read)) }
}

@Suite("Claude on this Mac")
@MainActor
struct ClaudeConnectTests {
    typealias F = AutoDraftFixtures

    func make(policies: [ConnectPermissionGroup: ConnectPolicy] = [:], approve: Bool = true, enabled: Bool = true)
        -> (ClaudeConnect, FakeConnectMailbox, ClaudeSettings, Approvals) {
        let settings = ClaudeSettings(defaults: UserDefaults(suiteName: "postie-connect-\(UUID().uuidString)")!,
                                      keyStore: MemoryClaudeKeyStore(), checkHelper: { .missing })
        settings.connectEnabled = enabled
        for (group, policy) in policies { settings.setPolicy(policy, for: group) }
        let mailbox = FakeConnectMailbox([
            F.thread("t1", [F.message("m1", body: "Coffee on Thursday at 10?")]),
            GmailConversation(id: "t2", subject: "Salary", messages: [F.message("m2", labels: ["INBOX", "Label_9"], body: "Private")])
        ])
        mailbox.labelList = [GmailLabel(id: "Label_9", name: "Finance", type: "user")]
        let connect = ClaudeConnect(settings: settings, log: nil)
        connect.useRunner(ConnectToolRunner(settings: settings) { _ in mailbox })
        let approvals = Approvals(answer: approve)
        connect.approve = { tool, summary, _, _ in approvals.asked.append((tool, summary)); return approvals.answer }
        return (connect, mailbox, settings, approvals)
    }

    final class Approvals {
        let answer: Bool
        var asked: [(ConnectTool, String)] = []
        init(answer: Bool) { self.answer = answer }
    }

    func call(_ connect: ClaudeConnect, _ tool: String, _ arguments: [String: Any] = [:]) async -> [String: Any] {
        await connect.handle(["op": "call", "tool": tool, "arguments": arguments, "client": "claude-ai"])
    }

    func json(_ answer: [String: Any]) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data((answer["text"] as? String ?? "").utf8)) as! [String: Any]
    }

    @Test func defaultPoliciesMatchTheDesign() {
        #expect(ConnectPermissionGroup.read.defaultPolicy == .allow)
        #expect(ConnectPermissionGroup.draft.defaultPolicy == .allow)
        #expect(ConnectPermissionGroup.organize.defaultPolicy == .ask)
        #expect(ConnectPermissionGroup.send.defaultPolicy == .ask)
        #expect(!ConnectTool.allCases.map(\.rawValue).contains { $0.contains("delete") || $0.contains("trash") })
    }

    @Test func listOffersEverythingExceptNever() async {
        let (connect, _, _, _) = make(policies: [.send: .never])
        let answer = await connect.handle(["op": "list", "client": "claude-ai"])
        let names = (answer["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(names == ["search_mail", "list_inbox", "read_thread", "create_draft", "archive", "mark_read"])
        #expect(connect.connectedClients == ["claude-ai"])
    }

    @Test func nothingWhileAccessIsOff() async {
        let (connect, mailbox, _, _) = make(enabled: false)
        let answer = await call(connect, "list_inbox")
        #expect(answer["ok"] as? Bool == false)
        let list = await connect.handle(["op": "list"])
        #expect((list["tools"] as? [Any])?.isEmpty ?? true)
        #expect(mailbox.sent.isEmpty)
    }

    @Test func readingLeavesOutExcludedMail() async throws {
        let (connect, _, settings, approvals) = make()
        settings.addExcludedLabel("finance")
        let list = try json(await call(connect, "list_inbox"))
        let threads = list["threads"] as? [[String: Any]] ?? []
        #expect(threads.compactMap { $0["thread_id"] as? String } == ["t1"])
        #expect(list["excluded_by_user"] as? Int == 1)
        #expect(approvals.asked.isEmpty)

        let refused = await call(connect, "read_thread", ["thread_id": "t2"])
        #expect(refused["ok"] as? Bool == false)
        #expect((refused["error"] as? String)?.contains("excluded") == true)

        let thread = try json(await call(connect, "read_thread", ["thread_id": "t1"]))
        let messages = thread["messages"] as? [[String: Any]] ?? []
        #expect(messages.first?["body"] as? String == "Coffee on Thursday at 10?")
    }

    @Test func aLabelAddedLaterIsExcludedAtOnce() async throws {
        let (connect, mailbox, settings, _) = make()
        mailbox.labelList = []
        settings.addExcludedLabel("finance")
        #expect(await call(connect, "read_thread", ["thread_id": "t1"])["ok"] as? Bool == true)
        mailbox.labelList = [GmailLabel(id: "Label_9", name: "Finance", type: "user")]
        #expect(await call(connect, "read_thread", ["thread_id": "t2"])["ok"] as? Bool == false)
    }

    @Test func draftsAreRepliesWithSignatureAndNeverSent() async throws {
        let (connect, mailbox, _, _) = make()
        let result = try json(await call(connect, "create_draft", ["thread_id": "t1", "body": "Thursday works."]))
        #expect(result["draft_id"] as? String == "d1")
        #expect(result["sent"] as? Bool == false)
        let draft = try #require(mailbox.saved.first)
        #expect(draft.gmailThreadID == "t1")
        #expect(draft.accountID == "acct")
        #expect(draft.recipient == "james@example.com")
        #expect(draft.html?.contains("gmail_signature") == true)
        #expect(draft.cc.isEmpty)
        #expect(draft.body.hasPrefix("Thursday works.\n\nOn "))
        #expect(mailbox.sent.isEmpty)

        _ = try json(await call(connect, "create_draft", ["thread_id": "t1", "body": "Thursday works.", "cc": "anna@example.com"]))
        #expect(mailbox.saved.last?.cc == "anna@example.com")
        #expect(mailbox.saved.last?.gmailThreadID == "t1")

        let missing = await call(connect, "create_draft", ["body": "Hi"])
        #expect((missing["error"] as? String) == "Missing argument: to.")
    }

    @Test func askFirstWaitsForTheUser() async {
        let (connect, mailbox, _, approvals) = make()
        let answer = await call(connect, "send_draft", ["draft_id": "d7"])
        #expect(answer["ok"] as? Bool == true)
        #expect(approvals.asked.map(\.1) == ["Send “Re: Coffee” to james@example.com"])
        #expect(mailbox.sent == ["d7"])
        #expect(connect.activity.first?.outcome == .approved)
    }

    @Test func declinedMeansNothingHappens() async {
        let (connect, mailbox, _, _) = make(approve: false)
        let answer = await call(connect, "archive", ["thread_id": "t1"])
        #expect(answer["ok"] as? Bool == false)
        #expect(mailbox.archived.isEmpty)
        #expect(connect.activity.first?.outcome == .declined)
    }

    @Test func neverBlocksWithoutAsking() async {
        let (connect, mailbox, _, approvals) = make(policies: [.send: .never])
        let answer = await call(connect, "send_draft", ["draft_id": "d7"])
        #expect(answer["ok"] as? Bool == false)
        #expect(approvals.asked.isEmpty)
        #expect(mailbox.sent.isEmpty)
        #expect(connect.activity.first?.outcome == .blocked)
    }

    @Test func allowRunsWithoutAsking() async {
        let (connect, mailbox, _, approvals) = make(policies: [.organize: .allow])
        _ = await call(connect, "mark_read", ["thread_id": "t1", "read": false])
        #expect(approvals.asked.isEmpty)
        #expect(mailbox.readChanges.map(\.1) == [false])
        #expect(connect.activity.first?.summary == "Mark as unread “Coffee on Thursday?”")
    }

    @Test func toolDefinitionsAreValidMCP() throws {
        for tool in ConnectTool.allCases {
            let definition = tool.definition
            #expect(definition["name"] as? String == tool.rawValue)
            let schema = try #require(definition["inputSchema"] as? [String: Any])
            #expect(schema["type"] as? String == "object")
            #expect(JSONSerialization.isValidJSONObject(definition))
        }
    }

    @Test func claudeDesktopConfigKeepsOtherServers() throws {
        let existing = Data(#"{"mcpServers":{"other":{"command":"/bin/other"}},"globalShortcut":"Cmd+Space"}"#.utf8)
        let merged = try JSONSerialization.jsonObject(with: ClaudeDesktopConfig.merged(existing, helperPath: "/Applications/Postie.app/Contents/MacOS/postie-mcp")) as! [String: Any]
        let servers = try #require(merged["mcpServers"] as? [String: Any])
        #expect((servers["other"] as? [String: Any])?["command"] as? String == "/bin/other")
        #expect((servers["postie"] as? [String: Any])?["command"] as? String == "/Applications/Postie.app/Contents/MacOS/postie-mcp")
        #expect(merged["globalShortcut"] as? String == "Cmd+Space")

        let fresh = try JSONSerialization.jsonObject(with: ClaudeDesktopConfig.merged(nil, helperPath: "/x")) as! [String: Any]
        #expect(((fresh["mcpServers"] as? [String: Any])?["postie"] as? [String: Any])?["command"] as? String == "/x")
        #expect(throws: (any Error).self) { try ClaudeDesktopConfig.merged(Data("not json".utf8), helperPath: "/x") }
    }

    @Test func activityLogSurvivesARestart() throws {
        let log = ConnectActivityLog(url: URL.temporaryDirectory.appending(path: "activity-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: log.url) }
        try log.save([ConnectActivity(date: .now, client: "claude-code", tool: "search_mail", summary: "Searched", outcome: .done)])
        #expect(log.load().first?.clientTitle == "Claude Code")
    }
}
