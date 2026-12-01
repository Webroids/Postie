import Foundation
import Testing
@testable import Postie

@Suite("Claude models per feature and usage", .serialized)
@MainActor
struct ClaudeFeatureModelTests {
    private func body(_ request: ClaudeRequest, model: String) throws -> [String: Any] {
        let data = try JSONEncoder().encode(ClaudeWireRequest(request, model: model, stream: false))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func haikuLeavesOutTheServerFallback() throws {
        let request = ClaudeRequest(user: "Hi", effort: .low)
        #expect(try body(request, model: "claude-haiku-5-5")["fallbacks"] == nil)
        #expect(try body(request, model: "claude-opus-5-5")["fallbacks"] as? String == "default")
        #expect(try body(request, model: "claude-sonnet-5-5")["fallbacks"] as? String == "default")
    }

    @Test func featureChoosesItsModel() {
        let feature = ClaudeFeature.chatSuggestions
        let before = feature.model
        defer { feature.model = before }
        feature.model = .haiku
        #expect(ClaudeRequest(user: "Hi", feature: feature).model == "claude-haiku-5-5")
        #expect(ClaudeRequest(user: "Hi").model == nil)
    }

    @Test func usageAddsUpPerFeatureAndDay() {
        let log = ClaudeUsageLog(url: nil)
        var usage = ClaudeUsage()
        usage.inputTokens = 1_000
        usage.outputTokens = 500
        log.record(feature: .drafts, model: "claude-opus-5-5", usage: usage)
        log.record(feature: .drafts, model: "claude-opus-5-5", usage: usage)
        log.record(feature: .askAnswer, model: "claude-haiku-5-5", usage: usage)
        let totals = log.totals(days: 1)
        #expect(totals["drafts"]?.calls == 2)
        #expect(totals["drafts"]?.outputTokens == 1_000)
        #expect(totals["askAnswer"]?.calls == 1)
        // Opus: 2 × (1000 × $4 + 500 × $20) / 1M = $0.028
        #expect(abs(log.cost(days: 1, feature: "drafts") - 0.028) < 0.000_001)
    }
}
