import Foundation
import os

nonisolated struct ClaudeHTTPResponse: Sendable {
    let statusCode: Int
    /// Header names lowercased.
    var headers: [String: String] = [:]
    var data = Data()
}

/// A streamed response: the status and headers first, then the body line by line.
nonisolated struct ClaudeHTTPStream: Sendable {
    let statusCode: Int
    var headers: [String: String] = [:]
    let lines: AsyncThrowingStream<String, Error>
}

nonisolated protocol ClaudeTransport: Sendable {
    func send(_ request: URLRequest) async throws -> ClaudeHTTPResponse
    func stream(_ request: URLRequest) async throws -> ClaudeHTTPStream
}

nonisolated struct ClaudeURLTransport: ClaudeTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Long answers stream; the per-read timeout only has to cover the pause before the first token.
        configuration.timeoutIntervalForRequest = 300
        session = URLSession(configuration: configuration)
    }

    private static func headers(_ response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { result[key.lowercased()] = value }
        }
        return result
    }

    func send(_ request: URLRequest) async throws -> ClaudeHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ClaudeError.invalidResponse }
        return ClaudeHTTPResponse(statusCode: response.statusCode, headers: Self.headers(response), data: data)
    }

    func stream(_ request: URLRequest) async throws -> ClaudeHTTPStream {
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw ClaudeError.invalidResponse }
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    // `AsyncLineSequence` drops empty lines, which SSE needs as event separators.
                    var line = Data()
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") {
                            if line.last == UInt8(ascii: "\r") { line.removeLast() }
                            continuation.yield(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        } else {
                            line.append(byte)
                        }
                    }
                    if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return ClaudeHTTPStream(statusCode: response.statusCode, headers: Self.headers(response), lines: lines)
    }
}

/// Talks to the Claude Messages API with plain URLSession. Retries rate limits, overload and server errors;
/// a bad request fails at once. Knows nothing about settings: `ClaudeSettings` decides whether it may run.
actor ClaudeClient {
    static let defaultModel = "claude-opus-5-5"
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let baseURL = URL(string: "https://api.anthropic.com/v1/")!

    private let transport: any ClaudeTransport
    private let apiKey: @Sendable () throws -> String
    private let model: String
    private let retryDelays: [TimeInterval]
    private let log = Logger(subsystem: "com.webroids.postie", category: "claude")

    init(model: String = ClaudeClient.defaultModel, transport: any ClaudeTransport = ClaudeURLTransport(),
         retryDelays: [TimeInterval] = [1, 3, 8], apiKey: @escaping @Sendable () throws -> String) {
        self.model = model
        self.transport = transport
        self.retryDelays = retryDelays
        self.apiKey = apiKey
    }

    // MARK: Requests

    func send(_ request: ClaudeRequest) async throws -> ClaudeReply {
        let urlRequest = try makeRequest(path: "messages", body: ClaudeWireRequest(request, model: request.model ?? model, stream: false))
        let response = try await withRetries { try await self.transport.send(urlRequest) } status: { $0 }
        guard let message = try? JSONDecoder().decode(ClaudeWireMessage.self, from: response.data) else {
            throw ClaudeError.invalidResponse
        }
        let reply = try ClaudeReplyText.reply(from: message)
        logUsage(reply)
        return reply
    }

    /// Streams the reply. Retries only until the first event arrives; after that a failure ends the stream.
    nonisolated func stream(_ request: ClaudeRequest) -> AsyncThrowingStream<ClaudeStreamUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runStream(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runStream(_ request: ClaudeRequest, yield: @Sendable (ClaudeStreamUpdate) -> Void) async throws {
        let urlRequest = try makeRequest(path: "messages", body: ClaudeWireRequest(request, model: request.model ?? model, stream: true))
        let response = try await withRetries { try await self.transport.stream(urlRequest) } status: {
            // An error status carries a JSON body, not events: read it whole so the error can be classified.
            guard !(200..<300).contains($0.statusCode) else { return ClaudeHTTPResponse(statusCode: $0.statusCode, headers: $0.headers) }
            var data = Data()
            for try await line in $0.lines { data.append(Data(line.utf8)) }
            return ClaudeHTTPResponse(statusCode: $0.statusCode, headers: $0.headers, data: data)
        }
        var parser = ClaudeSSEParser()
        var accumulator = ClaudeStreamAccumulator()
        func handle(_ event: ClaudeSSEEvent) throws {
            if let text = try accumulator.apply(event) { yield(.text(text)) }
        }
        for try await line in response.lines {
            try Task.checkCancellation()
            if let event = parser.feed(line) { try handle(event) }
        }
        if let event = parser.finish() { try handle(event) }
        let reply = try accumulator.reply()
        logUsage(reply)
        yield(.finished(reply))
    }

    /// Checks the key without spending tokens: looks up the model Postie uses.
    func verifyKey() async throws {
        var lookup = try makeRequest(path: "models/" + model, body: Optional<ClaudeWireRequest>.none)
        lookup.httpMethod = "GET"
        let request = lookup
        _ = try await withRetries { try await self.transport.send(request) } status: { $0 }
    }

    // MARK: Plumbing

    private func makeRequest(path: String, body: ClaudeWireRequest?) throws -> URLRequest {
        let key = try apiKey().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ClaudeError.missingAPIKey }
        var request = URLRequest(url: Self.baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if body == nil || body?.fallbacks != nil { request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        return request
    }

    /// Runs `attempt`, waiting and trying again on 429, 5xx and dropped connections.
    /// `status` reduces the attempt to a response whose error status can be checked.
    private func withRetries<Response: Sendable>(
        _ attempt: @Sendable () async throws -> Response,
        status: (Response) async throws -> ClaudeHTTPResponse
    ) async throws -> Response {
        var delays = retryDelays.makeIterator()
        while true {
            try Task.checkCancellation()
            let response: Response
            do {
                response = try await attempt()
            } catch {
                guard MailNetworkFailure.isTransient(error), let delay = delays.next() else { throw error }
                log.info("Connection to Claude failed, retrying in \(delay, privacy: .public)s")
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            let checked = try await status(response)
            if (200..<300).contains(checked.statusCode) { return response }
            let failure = Self.failure(checked)
            guard failure.retryable, let delay = delays.next() else { throw failure.error }
            let wait = min(max(delay, failure.retryAfter ?? 0), 30)
            log.warning("Claude returned HTTP \(checked.statusCode, privacy: .public), retrying in \(wait, privacy: .public)s")
            try await Task.sleep(for: .seconds(wait))
        }
    }

    static func failure(_ response: ClaudeHTTPResponse) -> (error: ClaudeError, retryable: Bool, retryAfter: TimeInterval?) {
        let body = try? JSONDecoder().decode(ClaudeWireError.self, from: response.data)
        let retryAfter = response.headers["retry-after"].flatMap(TimeInterval.init)
        let serverSaysNo = response.headers["x-should-retry"] == "false"
        switch response.statusCode {
        case 400, 404, 413:
            return (.invalidRequest(body?.error.message ?? "HTTP \(response.statusCode)"), false, nil)
        case 401, 403:
            return (.authentication, false, nil)
        case 429:
            // A monthly spend cap also comes back as 429, without Retry-After; retrying never helps.
            if body?.error.details?.errorCode == "enforced_spend_limit_reached" { return (.spendLimitReached, false, nil) }
            return (.rateLimited, !serverSaysNo, retryAfter)
        case 500...:
            return (.unavailable(status: response.statusCode), !serverSaysNo, retryAfter)
        default:
            return (.invalidResponse, false, nil)
        }
    }

    private func logUsage(_ reply: ClaudeReply) {
        let usage = reply.usage
        log.debug("Claude \(reply.model, privacy: .public): in \(usage.inputTokens) (cached \(usage.cacheReadInputTokens)), out \(usage.outputTokens)")
    }
}
