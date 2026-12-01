import AppKit
import Darwin
import Foundation
import Observation
import os
import Security

/// Postie's end of postie-mcp: decides what Claude may do, asks the user when the policy says so,
/// runs the tool and keeps the activity log. The socket transport lives in `ConnectSocketServer`.
@Observable
final class ClaudeConnect {
    static let shared = ClaudeConnect()

    /// The top of Postie's sandbox container (the sandboxed home folder), where postie-mcp looks for it.
    nonisolated static var socketPath: String { URL.homeDirectory.appending(path: "mcp.sock").path }

    /// When each client last talked to Postie, by MCP client name.
    private(set) var lastSeen: [String: Date] = [:]
    private(set) var activity: [ConnectActivity] = []
    private(set) var isListening = false
    private(set) var listenError: String?

    @ObservationIgnored private let settings: ClaudeSettings
    @ObservationIgnored private let log: ConnectActivityLog?
    @ObservationIgnored private var runner: ConnectToolRunner?
    @ObservationIgnored private var hub: MailHub?
    @ObservationIgnored private var server: ConnectSocketServer?
    /// Asks the user; replaced in tests.
    @ObservationIgnored var approve: (ConnectTool, String, String, String) async -> Bool = ClaudeConnect.askUser
    @ObservationIgnored private let logger = Logger(subsystem: "com.webroids.postie", category: "claude-connect")

    init(settings: ClaudeSettings = .shared, log: ConnectActivityLog? = .standard) {
        self.settings = settings
        self.log = log
        activity = log?.load() ?? []
    }

    /// The helper Claude starts, inside this app.
    static var helperURL: URL { Bundle.main.bundleURL.appending(path: "Contents/MacOS/postie-mcp") }

    /// Seen within the last ten minutes counts as connected.
    var connectedClients: [String] {
        lastSeen.filter { Date.now.timeIntervalSince($0.value) < 600 }.map(\.key).sorted()
    }

    func attach(_ hub: MailHub) {
        self.hub = hub
        runner = ConnectToolRunner(settings: settings) { [weak hub] email in
            guard let hub else { throw ConnectToolError.noAccount }
            let session: AccountSession?
            if let email, !email.isEmpty {
                session = hub.sessions.first { $0.email.caseInsensitiveCompare(email) == .orderedSame }
                if session == nil { throw ConnectToolError.unknownAccount(email) }
            } else {
                session = hub.sessions.first { $0.id == hub.defaultSendingAccount?.id } ?? hub.sessions.first
            }
            guard let session else { throw ConnectToolError.noAccount }
            return GmailConnectMailbox(hub: hub, accountID: session.id, accountEmail: session.email)
        }
        update()
    }

    /// For tests: tools run against fakes.
    func useRunner(_ runner: ConnectToolRunner) { self.runner = runner }

    /// Listens while "Let Claude use Postie" is on; stops and removes the socket when it is off.
    func update() {
        if settings.connectEnabled, server == nil {
            let server = ConnectSocketServer(path: Self.socketPath) { [weak self] request in
                await self?.handle(request) ?? ["ok": false, "error": "Postie is closing."]
            }
            do {
                try server.start()
                self.server = server
                isListening = true
                listenError = nil
            } catch {
                listenError = error.localizedDescription
                logger.error("Could not listen: \(error.localizedDescription, privacy: .public)")
            }
        } else if !settings.connectEnabled, let server {
            server.stop()
            self.server = nil
            isListening = false
        }
    }

    // MARK: Requests

    /// One request from the helper: "hello", "list" or "call".
    func handle(_ request: [String: Any]) async -> [String: Any] {
        let client = request["client"] as? String ?? "unknown"
        lastSeen[client] = .now
        guard settings.connectEnabled else {
            return ["ok": false, "error": "Claude access is turned off in Postie > Settings > Claude.", "tools": []]
        }
        switch request["op"] as? String {
        case "hello":
            return ["ok": true]
        case "list":
            // Tools set to Never are not offered at all.
            let tools = ConnectTool.allCases.filter { settings.policy(for: $0.group) != .never }.map(\.definition)
            return ["ok": true, "tools": tools]
        case "call":
            guard let name = request["tool"] as? String, let tool = ConnectTool(rawValue: name) else {
                return ["ok": false, "error": "Unknown tool."]
            }
            return await call(tool, request["arguments"] as? [String: Any] ?? [:], client: client)
        default:
            return ["ok": false, "error": "Unknown request."]
        }
    }

    private func call(_ tool: ConnectTool, _ arguments: [String: Any], client: String) async -> [String: Any] {
        guard let runner else { return ["ok": false, "error": "Postie is still starting."] }
        let description = await runner.describe(tool, arguments)
        let policy = settings.policy(for: tool.group)
        var outcome = ConnectActivity.Outcome.done
        switch policy {
        case .never:
            record(client, tool, description.summary, .blocked)
            return ["ok": false, "error": "\(tool.group.title) is turned off for Claude in Postie's settings."]
        case .ask:
            guard await approve(tool, description.summary, description.detail, client) else {
                record(client, tool, description.summary, .declined)
                return ["ok": false, "error": "The user declined this in Postie."]
            }
            outcome = .approved
        case .allow:
            break
        }
        do {
            let text = try await runner.run(tool, arguments)
            record(client, tool, description.summary, outcome)
            if tool.group != .read { await hub?.refresh() }
            return ["ok": true, "text": text]
        } catch {
            record(client, tool, description.summary, .failed, detail: error.localizedDescription)
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func record(_ client: String, _ tool: ConnectTool, _ summary: String, _ outcome: ConnectActivity.Outcome, detail: String = "") {
        activity.insert(ConnectActivity(date: .now, client: client, tool: tool.rawValue, summary: summary, outcome: outcome, detail: detail), at: 0)
        if activity.count > ConnectActivityLog.limit { activity.removeLast(activity.count - ConnectActivityLog.limit) }
        do { try log?.save(activity) } catch { logger.error("Could not save the activity log") }
    }

    func clearActivity() {
        activity = []
        try? log?.save([])
    }

    /// Brings Postie forward and asks. The helper waits for the answer.
    /// Return and Escape decline: only a deliberate click on Allow (or Send) says yes, so a key press meant for
    /// another app can never approve something while Postie takes the front.
    static func askUser(_ tool: ConnectTool, summary: String, detail: String, client: String) async -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        let who = ConnectActivity(date: .now, client: client, tool: "", summary: "", outcome: .done).clientTitle
        alert.messageText = String(localized: "\(who) wants to: \(summary)")
        alert.informativeText = detail.isEmpty ? String(localized: "You can change what Claude may do in Settings > Claude.") : detail
        alert.alertStyle = tool == .sendDraft ? .warning : .informational
        let allow = alert.addButton(withTitle: tool == .sendDraft ? String(localized: "Send") : String(localized: "Allow"))
        let decline = alert.addButton(withTitle: String(localized: "Don’t Allow"))
        allow.keyEquivalent = ""
        decline.keyEquivalent = "\r"
        let response = alert.runModal()
        Logger(subsystem: "com.webroids.postie", category: "claude-connect")
            .notice("Approval for \(tool.rawValue, privacy: .public): \(response == .alertFirstButtonReturn ? "allowed" : "declined", privacy: .public)")
        return response == .alertFirstButtonReturn
    }
}

/// A Unix socket in Postie's container, one JSON request and one JSON answer per connection.
/// Only processes signed by this team (postie-mcp, or Postie itself) may connect.
nonisolated final class ConnectSocketServer: @unchecked Sendable {
    typealias Handler = @MainActor ([String: Any]) async -> [String: Any]

    private let path: String
    private let handler: Handler
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "com.webroids.postie.connect")
    private let logger = Logger(subsystem: "com.webroids.postie", category: "claude-connect")

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    struct SocketError: Error, LocalizedError {
        let call: String
        let code: Int32
        var errorDescription: String? { "\(call) failed: \(String(cString: strerror(code)))" }
    }

    func start() throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(call: "socket", code: errno) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); throw SocketError(call: "path", code: ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { let code = errno; close(fd); throw SocketError(call: "bind", code: code) }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { let code = errno; close(fd); throw SocketError(call: "listen", code: code) }
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
        unlink(path)
    }

    private func accept() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        guard Self.isTrustedPeer(client) else {
            logger.error("Refused a connection from a process not signed by this team")
            close(client)
            return
        }
        DispatchQueue.global().async { [self] in serve(client) }
    }

    private func serve(_ fd: Int32) {
        var line = Data()
        var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1, byte != 0x0A { line.append(byte) }
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { close(fd); return }
        let box = Box(request)
        let handler = self.handler
        Task { @MainActor in
            var answer = try? JSONSerialization.data(withJSONObject: await handler(box.value))
            answer?.append(0x0A)
            let data = answer ?? Data("{\"ok\":false,\"error\":\"Postie could not answer.\"}\n".utf8)
            DispatchQueue.global().async {
                _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                close(fd)
            }
        }
    }

    /// Plain JSON objects, handed across once and never mutated.
    private struct Box: @unchecked Sendable { let value: [String: Any]; init(_ value: [String: Any]) { self.value = value } }

    /// The peer's code signature, checked through its audit token: an Apple-issued certificate of this team.
    static func isTrustedPeer(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else { return false }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"R94HN6992C\" and (identifier \"com.webroids.postie.mcp\" or identifier \"com.webroids.postie\")"
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
