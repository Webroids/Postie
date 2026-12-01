import Foundation
import Synchronization

/// The helper script that lets the sandboxed app run Claude Code with the Mac's logged-in Claude subscription.
/// macOS runs scripts from ~/Library/Application Scripts/<bundle id>/ outside the App Sandbox (`NSUserUnixTask`);
/// the app itself can only read that folder, so the user installs the script once from Settings.
nonisolated enum ClaudeCodeHelper {
    static let fileName = "postie-claude"
    static let version = 2

    static var directory: URL? {
        try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    static var installedURL: URL? { directory?.appending(path: fileName) }

    enum Status: Equatable { case missing, outdated, installed }

    static func status(at url: URL? = installedURL) -> Status {
        guard let url, FileManager.default.isExecutableFile(atPath: url.path),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return .missing }
        return text.contains(versionMarker) ? .installed : .outdated
    }

    private static var versionMarker: String { "# postie-claude v\(version)" }

    /// Mail content is untrusted, so Claude Code runs with no tools, no MCP servers, no hooks, no CLAUDE.md
    /// and no saved session, in an empty temporary folder. ANTHROPIC_API_KEY is cleared so it always uses the login.
    static var script: String {
        """
        #!/bin/zsh
        \(versionMarker)
        # Runs Claude Code for Postie outside the App Sandbox, with the Claude subscription this Mac is signed in to.
        # Installed from Postie > Settings > Claude. Postie passes the model, effort and system prompt; the prompt comes on stdin.
        export PATH="$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
        if ! command -v claude >/dev/null 2>&1; then
          print -r -- '{"type":"result","is_error":true,"subtype":"helper_error","result":"Claude Code (claude) is not installed."}'
          exit 127
        fi
        workdir=$(mktemp -d -t postie-claude) || exit 1
        trap 'rm -rf "$workdir"' EXIT
        cd "$workdir" || exit 1
        claude -p --safe-mode --tools "" --strict-mcp-config --no-session-persistence --disable-slash-commands \\
          --permission-mode dontAsk --output-format stream-json --verbose --include-partial-messages "$@" <&0 &
        pid=$!
        # Postie cannot stop a script it started, so the script stops Claude Code itself after ten minutes.
        # The watchdog must not hold stdout open, or Postie would wait for it instead of for Claude Code.
        ( sleep 600 && kill $pid ) </dev/null >/dev/null 2>&1 &
        watchdog=$!
        wait $pid
        result=$?
        pkill -P $watchdog 2>/dev/null
        kill $watchdog 2>/dev/null
        exit $result

        """
    }
}

/// Runs the helper and hands back its stdout line by line.
nonisolated protocol ClaudeHelperRunning: Sendable {
    func run(arguments: [String], input: Data) -> AsyncThrowingStream<String, Error>
}

nonisolated struct UserScriptHelperRunner: ClaudeHelperRunning {
    func run(arguments: [String], input: Data) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            guard let url = ClaudeCodeHelper.installedURL, ClaudeCodeHelper.status(at: url) != .missing,
                  let task = try? NSUserUnixTask(url: url) else {
                continuation.finish(throwing: ClaudeError.helperMissing)
                return
            }
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            task.standardInput = stdin.fileHandleForReading
            task.standardOutput = stdout.fileHandleForWriting
            task.standardError = stderr.fileHandleForWriting
            let failure = Mutex<String?>(nil)
            let errorOutput = Mutex(Data())

            let reader = Task.detached {
                var sawOutput = false
                do {
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        sawOutput = true
                        continuation.yield(line)
                    }
                    let message = failure.withLock { $0 }
                        ?? String(decoding: errorOutput.withLock { $0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sawOutput { continuation.finish(throwing: ClaudeError.helperFailed(message.isEmpty ? "No output" : message)) }
                    else { continuation.finish() }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            Task.detached {
                do {
                    for try await byte in stderr.fileHandleForReading.bytes { errorOutput.withLock { $0.append(byte) } }
                } catch {}
            }
            continuation.onTermination = { _ in
                reader.cancel()
                // Closing our end makes Claude Code exit on its next write.
                try? stdout.fileHandleForReading.close()
            }

            task.execute(withArguments: arguments) { error in
                if let error { failure.withLock { $0 = error.localizedDescription } }
                // The child has exited: closing our write ends lets the readers see the end of output.
                try? stdout.fileHandleForWriting.close()
                try? stderr.fileHandleForWriting.close()
            }
            Task.detached {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }
    }
}

/// Answers requests with Claude Code (`claude -p`), billed to the Claude subscription this Mac is signed in to.
/// Claude Code does its own retries and caching; this turns its stream-json output into Postie's replies.
nonisolated struct ClaudeCodeEngine: ClaudeEngine {
    let model: String
    private let runner: any ClaudeHelperRunning

    init(model: String = ClaudeClient.defaultModel, runner: any ClaudeHelperRunning = UserScriptHelperRunner()) {
        self.model = model
        self.runner = runner
    }

    /// Without its own system prompt Claude Code would act as a coding agent.
    static let defaultSystemPrompt = "You help with email inside Postie, a Mac mail app. Answer with the requested text only."

    func arguments(for request: ClaudeRequest) throws -> [String] {
        let system = request.system.isEmpty ? Self.defaultSystemPrompt : request.system.joined(separator: "\n\n")
        var arguments = ["--model", request.model ?? model, "--effort", request.effort.rawValue, "--system-prompt", system]
        if let schema = request.schema {
            arguments += ["--json-schema", String(decoding: try JSONEncoder().encode(schema), as: UTF8.self)]
        }
        return arguments
    }

    /// Claude Code takes one prompt; earlier turns of a conversation are written out before the last message.
    static func prompt(for messages: [ClaudeMessage]) -> String {
        guard messages.count > 1 else { return messages.first?.text ?? "" }
        return messages.map { "\($0.role == .user ? "User" : "Assistant"): \($0.text)" }.joined(separator: "\n\n")
    }

    func send(_ request: ClaudeRequest) async throws -> ClaudeReply {
        var final: ClaudeReply?
        for try await update in stream(request) {
            if case .finished(let reply) = update { final = reply }
        }
        guard let final else { throw ClaudeError.invalidResponse }
        return final
    }

    func stream(_ request: ClaudeRequest) -> AsyncThrowingStream<ClaudeStreamUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let lines = runner.run(arguments: try arguments(for: request), input: Data(Self.prompt(for: request.messages).utf8))
                    var output = ClaudeCodeOutput(structured: request.schema != nil)
                    for try await line in lines {
                        if let text = try output.apply(line) { continuation.yield(.text(text)) }
                    }
                    continuation.yield(.finished(try output.reply()))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Reads Claude Code's stream-json lines: `stream_event` lines carry the API's own events, the `result` line ends the run.
nonisolated struct ClaudeCodeOutput {
    private struct Line: Decodable {
        let type: String
        let event: JSONValue?
        let isError: Bool?
        let subtype: String?
        let result: String?
        let structuredOutput: JSONValue?
        let stopReason: String?
        let apiErrorStatus: Int?
        let usage: ClaudeUsage?
        enum CodingKeys: String, CodingKey {
            case type, event, subtype, result, usage
            case isError = "is_error", structuredOutput = "structured_output"
            case stopReason = "stop_reason", apiErrorStatus = "api_error_status"
        }
    }

    let structured: Bool
    private var accumulator = ClaudeStreamAccumulator()
    private var result: Line?

    init(structured: Bool) { self.structured = structured }

    mutating func apply(_ line: String) throws -> String? {
        guard let decoded = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) else { return nil }
        switch decoded.type {
        case "stream_event":
            guard let event = decoded.event, case .object(let fields) = event, case .string(let name)? = fields["type"] else { return nil }
            let data = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
            let text = try accumulator.apply(ClaudeSSEEvent(name: name, data: data))
            // Structured replies arrive as JSON; showing them half-written helps nobody.
            return structured ? nil : text
        case "result":
            result = decoded
        default:
            break
        }
        return nil
    }

    func reply() throws -> ClaudeReply {
        guard let result else { throw ClaudeError.helperFailed("Claude Code stopped without an answer.") }
        if result.isError == true {
            switch result.apiErrorStatus {
            case 401, 403: throw ClaudeError.authentication
            case 429: throw ClaudeError.rateLimited
            case .some(let status) where status >= 500: throw ClaudeError.unavailable(status: status)
            default: throw ClaudeError.helperFailed(result.result ?? result.subtype ?? "Unknown error")
            }
        }
        if result.stopReason == "refusal" { throw ClaudeError.refused(category: nil) }
        if structured {
            // The JSON comes back as a tool result rather than text blocks.
            let json = try result.structuredOutput.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? result.result
            guard let json else { throw ClaudeError.invalidResponse }
            return ClaudeReply(text: json, model: "", stopReason: result.stopReason ?? "", usage: result.usage ?? ClaudeUsage())
        }
        var reply = try accumulator.reply()
        // The result line adds up every request of the run, so it is the better count.
        if let usage = result.usage { reply.usage = usage }
        return reply
    }
}
