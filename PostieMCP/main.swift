// postie-mcp: lets Claude Desktop and Claude Code use Postie over MCP (stdio, JSON-RPC 2.0, one message per line).
// It holds no tokens and no tool logic: every request goes to the running Postie app over a socket in Postie's
// sandbox container (apps signed by the same team may reach it), and Postie decides what is allowed. Logs go to stderr; stdout carries only MCP messages.

import AppKit
import Darwin
import Foundation

let appBundleID = "com.webroids.postie"
let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
let serverVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

func log(_ message: String) {
    FileHandle.standardError.write(Data("postie-mcp: \(message)\n".utf8))
}

// MARK: - stdout

let outputLock = NSLock()

func send(_ message: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
    data.append(0x0A)
    outputLock.lock()
    FileHandle.standardOutput.write(data)
    outputLock.unlock()
}

func respond(_ id: Any, result: [String: Any]) {
    send(["jsonrpc": "2.0", "id": id, "result": result])
}

func respond(_ id: Any, errorCode: Int, message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": errorCode, "message": message]])
}

// MARK: - Postie

enum LinkError: Error { case unavailable, broken }

/// One request to Postie on its own connection, so a call waiting for the user's approval never blocks the others.
func askPostie(_ request: [String: Any], launchIfNeeded: Bool = true) throws -> [String: Any] {
    let path = socketPath
    var fd = connectSocket(path)
    if fd < 0, launchIfNeeded {
        launchPostie()
        for _ in 0..<40 where fd < 0 {
            Thread.sleep(forTimeInterval: 0.5)
            fd = connectSocket(path)
        }
    }
    guard fd >= 0 else { throw LinkError.unavailable }
    defer { close(fd) }

    var line = try JSONSerialization.data(withJSONObject: request)
    line.append(0x0A)
    let written = line.withUnsafeBytes { buffer in write(fd, buffer.baseAddress, buffer.count) }
    guard written == line.count else { throw LinkError.broken }

    var response = Data()
    var byte: UInt8 = 0
    while read(fd, &byte, 1) == 1 {
        if byte == 0x0A { break }
        response.append(byte)
    }
    guard let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any] else { throw LinkError.broken }
    return object
}

/// Postie's sandbox container; the socket sits at its top so the path stays under the 104-byte limit.
let socketPath: String = {
    let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
    return home + "/Library/Containers/\(appBundleID)/Data/mcp.sock"
}()

func connectSocket(_ path: String) -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8.count < capacity else { close(fd); return -1 }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: path.utf8)
        buffer[path.utf8.count] = 0
    }
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
    }
    if result != 0 { close(fd); return -1 }
    return fd
}

/// Starts Postie in the background: the app this helper lives in, or wherever Postie is installed.
func launchPostie() {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    var app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if app.pathExtension != "app", let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleID) {
        app = installed
    }
    log("Starting Postie at \(app.path)")
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    let done = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
        if let error { log("Could not start Postie: \(error.localizedDescription)") }
        done.signal()
    }
    _ = done.wait(timeout: .now() + 10)
}

// MARK: - MCP

/// JSON values from JSONSerialization are plain Foundation objects that are never mutated after parsing.
struct JSONBox: @unchecked Sendable { let value: Any }

// Written once during initialize, before any request that reads it.
nonisolated(unsafe) var clientName = "unknown"
let work = DispatchGroup()

func handle(_ message: [String: Any]) {
    guard let method = message["method"] as? String else { return }
    // Notifications have no id and get no answer.
    guard let id = message["id"] else { return }
    let params = message["params"] as? [String: Any] ?? [:]

    switch method {
    case "initialize":
        let requested = params["protocolVersion"] as? String ?? supportedProtocolVersions[0]
        if let info = params["clientInfo"] as? [String: Any], let name = info["name"] as? String { clientName = name }
        respond(id, result: [
            "protocolVersion": supportedProtocolVersions.contains(requested) ? requested : supportedProtocolVersions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "postie", "title": "Postie", "version": serverVersion],
            "instructions": "Postie is the user's Gmail app on this Mac. Use these tools to search, read and draft mail. "
                + "Postie may ask the user before archiving or sending, and some tools can be turned off in its settings."
        ])
        // Lets Postie show that Claude is connected, without starting it just for that.
        let name = clientName
        DispatchQueue.global().async { _ = try? askPostie(["op": "hello", "client": name], launchIfNeeded: false) }

    case "ping":
        respond(id, result: [:])

    case "tools/list":
        let id = JSONBox(value: id)
        work.enter()
        DispatchQueue.global().async {
            defer { work.leave() }
            do {
                let answer = try askPostie(["op": "list", "client": clientName])
                respond(id.value, result: ["tools": answer["tools"] as? [[String: Any]] ?? []])
            } catch {
                respond(id.value, errorCode: -32603, message: "Postie is not running and could not be started.")
            }
        }

    case "tools/call":
        guard let name = params["name"] as? String else {
            respond(id, errorCode: -32602, message: "Missing tool name")
            return
        }
        let arguments = JSONBox(value: params["arguments"] as? [String: Any] ?? [:])
        let id = JSONBox(value: id)
        work.enter()
        DispatchQueue.global().async {
            defer { work.leave() }
            do {
                let answer = try askPostie(["op": "call", "tool": name, "arguments": arguments.value, "client": clientName])
                let ok = answer["ok"] as? Bool ?? false
                let text = (ok ? answer["text"] : answer["error"]) as? String ?? "No answer from Postie."
                respond(id.value, result: ["content": [["type": "text", "text": text]], "isError": !ok])
            } catch {
                respond(id.value, result: ["content": [["type": "text", "text": "Postie is not running and could not be started."]], "isError": true])
            }
        }

    default:
        respond(id, errorCode: -32601, message: "Method not found: \(method)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    guard let data = line.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        continue
    }
    // A batch is an array of messages.
    if let batch = object as? [[String: Any]] { batch.forEach(handle) } else if let message = object as? [String: Any] { handle(message) }
}
// The client closed stdin: finish what is in flight, then quit.
_ = work.wait(timeout: .now() + 30)
