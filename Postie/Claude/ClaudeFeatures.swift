import Foundation
import Observation
import SwiftUI

/// The places Postie asks Claude something. Each can use its own model, chosen in Settings > Claude.
nonisolated enum ClaudeFeature: String, CaseIterable, Identifiable, Codable, Sendable {
    case drafts, askSearch, askAnswer, write, chatSuggestions

    var id: Self { self }

    var title: String {
        switch self {
        case .drafts: String(localized: "Drafted replies", comment: "Claude feature")
        case .askSearch: String(localized: "Ask: finding the mail", comment: "Claude feature")
        case .askAnswer: String(localized: "Ask: the answer", comment: "Claude feature")
        case .write: String(localized: "Write with Claude", comment: "Claude feature")
        case .chatSuggestions: String(localized: "Chat reply suggestions", comment: "Claude feature")
        }
    }

    var detail: String {
        switch self {
        case .drafts: String(localized: "Reads new mail and writes a reply when one is needed")
        case .askSearch: String(localized: "Turns a question into a Gmail search")
        case .askAnswer: String(localized: "Answers from the mail it found")
        case .write: String(localized: "Writes or rewrites the message in the composer")
        case .chatSuggestions: String(localized: "Three short replies above the chat field")
        }
    }

    private var defaultsKey: String { "claudeModel." + rawValue }

    /// The model this feature uses. Opus 5.5 unless changed in Settings.
    var model: ClaudeModelOption {
        get {
            UserDefaults.standard.string(forKey: defaultsKey).flatMap(ClaudeModelOption.init(rawValue:)) ?? .opus
        }
        nonmutating set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// The models offered in Settings. All take effort and JSON-schema output.
nonisolated enum ClaudeModelOption: String, CaseIterable, Identifiable, Sendable {
    case fable = "claude-fable-5-2"
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    var id: Self { self }

    var title: String {
        switch self {
        case .fable: "Fable 5.2"
        case .opus: "Opus 5.5"
        case .sonnet: "Sonnet 5.5"
        case .haiku: "Haiku 5.5"
        }
    }

    var note: String {
        switch self {
        case .fable: String(localized: "Most capable, slowest, most expensive")
        case .opus: String(localized: "Default: best quality for mail")
        case .sonnet: String(localized: "Faster, about half the price")
        case .haiku: String(localized: "Fastest and cheapest, for quick tasks")
        }
    }

    /// API price in US dollars per million tokens: input, output, cache read.
    var price: (input: Double, output: Double, cacheRead: Double) {
        switch self {
        case .fable: (8, 40, 0.2)
        case .opus: (4, 20, 0.2)
        case .sonnet: (2, 10, 0.1)
        case .haiku: (0.1, 0.5, 0.01)
        }
    }

    /// Haiku has no server-side refusal fallback; sending one would be rejected.
    var supportsServerFallback: Bool { self != .haiku }

    static func matching(_ model: String) -> ClaudeModelOption? {
        allCases.first { model.hasPrefix($0.rawValue) }
    }
}

// MARK: - Usage

/// Calls and tokens per day, feature and model, kept on this Mac for 90 days.
nonisolated struct ClaudeUsageRecord: Codable, Equatable, Sendable {
    var day: String
    var feature: String
    var model: String
    var calls = 0
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    var cacheWriteTokens = 0

    /// What these tokens cost at API prices. With the subscription they count toward the plan instead.
    var estimatedCost: Double {
        guard let option = ClaudeModelOption.matching(model) else { return 0 }
        let price = option.price
        // Cache writes cost 1.25× input.
        let cost = Double(inputTokens) * price.input + Double(cacheWriteTokens) * price.input * 1.25
            + Double(cacheReadTokens) * price.cacheRead + Double(outputTokens) * price.output
        return cost / 1_000_000
    }
}

@MainActor
@Observable
final class ClaudeUsageLog {
    static let shared = ClaudeUsageLog()
    static let keepDays = 90

    private(set) var records: [ClaudeUsageRecord] = []
    @ObservationIgnored private let url: URL?

    init(url: URL? = URL.applicationSupportDirectory.appending(path: "Postie/ClaudeUsage.json")) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([ClaudeUsageRecord].self, from: data) {
            records = saved
        }
    }

    static func day(_ date: Date = .now) -> String { date.formatted(.iso8601.year().month().day()) }

    func record(feature: ClaudeFeature?, model: String, usage: ClaudeUsage, date: Date = .now) {
        let day = Self.day(date)
        let featureName = feature?.rawValue ?? "other"
        if let index = records.firstIndex(where: { $0.day == day && $0.feature == featureName && $0.model == model }) {
            add(usage, to: &records[index])
        } else {
            var record = ClaudeUsageRecord(day: day, feature: featureName, model: model)
            add(usage, to: &record)
            records.append(record)
        }
        let oldest = Self.day(Calendar.current.date(byAdding: .day, value: -Self.keepDays, to: date) ?? date)
        records.removeAll { $0.day < oldest }
        save()
    }

    func reset() {
        records = []
        save()
    }

    /// Totals per feature over the last `days` days, today included.
    func totals(days: Int, now: Date = .now) -> [String: ClaudeUsageRecord] {
        let since = Self.day(Calendar.current.date(byAdding: .day, value: -(days - 1), to: now) ?? now)
        var totals: [String: ClaudeUsageRecord] = [:]
        for record in records where record.day >= since {
            var total = totals[record.feature] ?? ClaudeUsageRecord(day: since, feature: record.feature, model: record.model)
            total.calls += record.calls
            total.inputTokens += record.inputTokens
            total.outputTokens += record.outputTokens
            total.cacheReadTokens += record.cacheReadTokens
            total.cacheWriteTokens += record.cacheWriteTokens
            totals[record.feature] = total
        }
        return totals
    }

    /// Estimated API cost over the last `days` days, per feature (models can differ between days).
    func cost(days: Int, feature: String? = nil, now: Date = .now) -> Double {
        let since = Self.day(Calendar.current.date(byAdding: .day, value: -(days - 1), to: now) ?? now)
        return records.filter { $0.day >= since && (feature == nil || $0.feature == feature) }.reduce(0) { $0 + $1.estimatedCost }
    }

    private func add(_ usage: ClaudeUsage, to record: inout ClaudeUsageRecord) {
        record.calls += 1
        record.inputTokens += usage.inputTokens
        record.outputTokens += usage.outputTokens
        record.cacheReadTokens += usage.cacheReadInputTokens
        record.cacheWriteTokens += usage.cacheCreationInputTokens
    }

    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(records).write(to: url, options: .atomic)
    }
}

/// Wraps an engine so every finished reply is counted in the usage log.
nonisolated struct MeteredClaudeEngine: ClaudeEngine {
    let inner: any ClaudeEngine
    let record: @Sendable (ClaudeFeature?, String, ClaudeUsage) -> Void

    init(_ inner: any ClaudeEngine,
         record: @escaping @Sendable (ClaudeFeature?, String, ClaudeUsage) -> Void = { feature, model, usage in
             Task { @MainActor in ClaudeUsageLog.shared.record(feature: feature, model: model, usage: usage) }
         }) {
        self.inner = inner
        self.record = record
    }

    func send(_ request: ClaudeRequest) async throws -> ClaudeReply {
        let reply = try await inner.send(request)
        record(request.feature, Self.model(reply, request), reply.usage)
        return reply
    }

    func stream(_ request: ClaudeRequest) -> AsyncThrowingStream<ClaudeStreamUpdate, Error> {
        let upstream = inner.stream(request)
        let record = record
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await update in upstream {
                        if case .finished(let reply) = update { record(request.feature, Self.model(reply, request), reply.usage) }
                        continuation.yield(update)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The model that answered (after a fallback it differs), else the one asked for.
    private static func model(_ reply: ClaudeReply, _ request: ClaudeRequest) -> String {
        reply.model.isEmpty ? (request.model ?? ClaudeClient.defaultModel) : reply.model
    }
}
