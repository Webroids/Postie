import Foundation

/// Something that answers Claude requests: the API (`ClaudeClient`) or Claude Code on this Mac (`ClaudeCodeEngine`).
/// Features talk to this and never care which one runs.
nonisolated protocol ClaudeEngine: Sendable {
    func send(_ request: ClaudeRequest) async throws -> ClaudeReply
    func stream(_ request: ClaudeRequest) -> AsyncThrowingStream<ClaudeStreamUpdate, Error>
}

extension ClaudeEngine {
    /// Asks for JSON matching `request.schema` and decodes it.
    func decode<Value: Decodable>(_ type: Value.Type, from request: ClaudeRequest) async throws -> Value {
        precondition(request.schema != nil, "Structured output needs a schema")
        let reply = try await send(request)
        guard let value = try? JSONDecoder().decode(Value.self, from: Data(reply.text.utf8)) else {
            throw ClaudeError.invalidResponse
        }
        return value
    }
}

extension ClaudeClient: ClaudeEngine {}
