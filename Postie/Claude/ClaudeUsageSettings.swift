import SwiftUI

/// Settings > Claude > Models: which model each feature uses.
struct ClaudeModelsSection: View {
    /// Bumped on change, since the choice lives in UserDefaults behind the feature.
    @State private var revision = 0

    var body: some View {
        Section {
            ForEach(ClaudeFeature.allCases) { feature in
                Picker(selection: Binding(
                    get: { _ = revision; return feature.model },
                    set: { feature.model = $0; revision += 1 }
                )) {
                    ForEach(ClaudeModelOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    Text(feature.title)
                    Text(feature.detail)
                }
            }
        } header: {
            Text("Models")
        } footer: {
            Text(ClaudeModelOption.allCases.map { "\($0.title): \($0.note)" }.joined(separator: " · "))
        }
    }
}

/// Settings > Claude > Usage: calls, tokens and the API-price estimate per feature, counted on this Mac.
struct ClaudeUsageSection: View {
    let backend: ClaudeSettings.Backend
    @State private var log = ClaudeUsageLog.shared
    @State private var days = 30
    @State private var confirmsReset = false

    var body: some View {
        let totals = log.totals(days: days)
        Section {
            Picker("Period", selection: $days) {
                Text("Today").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
                Text("90 days").tag(90)
            }
            .pickerStyle(.segmented)

            if totals.isEmpty {
                Text("No Claude calls in this period.")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Feature")
                        Text("Calls").gridColumnAlignment(.trailing)
                        Text("Tokens in").gridColumnAlignment(.trailing)
                        Text("Tokens out").gridColumnAlignment(.trailing)
                        Text("≈ Cost").gridColumnAlignment(.trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(rows(totals), id: \.feature) { row in
                        GridRow {
                            Text(title(row.feature))
                            Text("\(row.calls)").monospacedDigit()
                            Text(tokens(row.inputTokens + row.cacheReadTokens + row.cacheWriteTokens)).monospacedDigit()
                            Text(tokens(row.outputTokens)).monospacedDigit()
                            Text(money(log.cost(days: days, feature: row.feature))).monospacedDigit()
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text("Total").fontWeight(.semibold)
                        Text("\(totals.values.reduce(0) { $0 + $1.calls })").monospacedDigit().fontWeight(.semibold)
                        Text("")
                        Text("")
                        Text(money(log.cost(days: days))).monospacedDigit().fontWeight(.semibold)
                    }
                }
                .font(.callout)
            }

            HStack {
                Link(backend == .subscription ? "Plan usage on claude.ai" : "Usage in the Claude Console",
                     destination: backend == .subscription
                        ? URL(string: "https://claude.ai/settings/usage")!
                        : URL(string: "https://console.anthropic.com/usage")!)
                Spacer()
                Button("Reset…") { confirmsReset = true }
                    .disabled(log.records.isEmpty)
            }
        } header: {
            Text("Usage")
        } footer: {
            Text(backend == .subscription
                 ? "Counted on this Mac. With your subscription these calls count toward your Claude plan; the cost column is what they would cost with an API key."
                 : "Counted on this Mac, at API prices including prompt caching. Your bill in the Claude Console is the exact figure.")
        }
        .confirmationDialog("Reset the usage counts?", isPresented: $confirmsReset) {
            Button("Reset", role: .destructive) { log.reset() }
        } message: {
            Text("This only clears the counts on this Mac.")
        }
    }

    private func rows(_ totals: [String: ClaudeUsageRecord]) -> [ClaudeUsageRecord] {
        let order = ClaudeFeature.allCases.map(\.rawValue) + ["other"]
        return totals.values.sorted { (order.firstIndex(of: $0.feature) ?? 99) < (order.firstIndex(of: $1.feature) ?? 99) }
    }

    private func title(_ feature: String) -> String {
        ClaudeFeature(rawValue: feature)?.title ?? String(localized: "Connection checks and other")
    }

    private func tokens(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName))
    }

    private func money(_ dollars: Double) -> String {
        dollars < 0.01 && dollars > 0 ? "< $0.01" : dollars.formatted(.currency(code: "USD"))
    }
}
