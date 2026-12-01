import Observation
import SwiftUI
import os

/// Asks Claude about the mail matching a question, and remembers the answer for the search it came from.
@Observable
final class ClaudeAskModel {
    static let shared = ClaudeAskModel()

    enum State: Equatable {
        case idle
        case working(String)
        case answered(answer: String, sources: [ClaudeAsk.Source], query: String, leftOut: Int)
        case failed(String)
    }

    /// Mail threads read for one answer.
    static let threadLimit = 8

    private(set) var question = ""
    private(set) var state: State = .idle
    /// The threads behind the answer's sources, so clicking one opens it without searching again.
    private(set) var sourceThreads: [MergedConversation] = []
    @ObservationIgnored private let settings: ClaudeSettings
    @ObservationIgnored private let log = Logger(subsystem: "com.webroids.postie", category: "claude-ask")

    init(settings: ClaudeSettings = .shared) { self.settings = settings }

    /// The Gmail query behind the current answer, so showing its sources keeps the card.
    var answerQuery: String? {
        if case .answered(_, _, let query, _) = state { return query }
        return nil
    }

    func ask(_ question: String, hub: MailHub) async {
        guard settings.isEnabled, settings.askInSearch else { return }
        self.question = question
        sourceThreads = []
        do {
            // The question alone goes to Claude first: no mail has been read yet.
            state = .working(String(localized: "Looking for the right mail…"))
            let finder = try settings.client(forMailLabeled: [])
            let query = try await finder.decode(ClaudeAsk.QueryResult.self, from: ClaudeRequest(
                system: [ClaudeAsk.querySystemPrompt()], user: question, effort: .low, schema: ClaudeAsk.querySchema, feature: .askSearch
            )).query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard self.question == question else { return }

            state = .working(String(localized: "Reading \(Self.threadLimit) threads…"))
            var threads: [(key: ConversationKey, conversation: GmailConversation)] = []
            var leftOut = 0
            var names: Set<String> = []
            for session in hub.sessions {
                let accountID = session.id
                let accounts = hub.accounts
                let token: @MainActor @Sendable () async throws -> String = { try await accounts.accessToken(for: accountID) }
                let api = GmailAPI(accessToken: token)
                let ids = try await GmailThreadIDSearch(accessToken: token).ids(matching: query, limit: Self.threadLimit)
                let labels = (try? await GmailLabelDirectory(accessToken: token).labels()) ?? []
                let loaded = try await withThrowingTaskGroup(of: GmailConversation.self) { group in
                    for id in ids { group.addTask { try await api.conversation(id: id) } }
                    var all: [GmailConversation] = []
                    for try await conversation in group { all.append(conversation) }
                    return all
                }
                for conversation in loaded {
                    let threadNames = GmailLabelDirectory.names(for: conversation.labelIDs, in: labels)
                    // Mail with an excluded label never goes to Claude.
                    if settings.excludedLabel(in: threadNames) != nil { leftOut += 1; continue }
                    names.formUnion(threadNames)
                    threads.append((ConversationKey(accountID: accountID, threadID: conversation.id), conversation))
                }
            }
            guard self.question == question else { return }
            threads.sort { $0.conversation.latestDate > $1.conversation.latestDate }
            threads = Array(threads.prefix(Self.threadLimit))
            guard !threads.isEmpty else {
                state = .answered(answer: String(localized: "No mail matches this question."), sources: [], query: query, leftOut: leftOut)
                return
            }

            state = .working(String(localized: "Writing the answer…"))
            let (prompt, sources) = ClaudeAsk.answerPrompt(question: question, threads: threads)
            let engine = try settings.client(forMailLabeled: names)
            let answer = try await engine.decode(ClaudeAsk.AnswerResult.self, from: ClaudeRequest(
                system: [ClaudeAsk.answerSystemPrompt], user: prompt, effort: .medium, schema: ClaudeAsk.answerSchema, feature: .askAnswer
            )).answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard self.question == question else { return }
            let cited = ClaudeAsk.citedNumbers(in: answer)
            let shown = sources.filter { cited.contains($0.number) }
            sourceThreads = shown.compactMap { source in
                threads.first { $0.key == source.key }.map { MergedConversation(key: $0.key, conversation: $0.conversation) }
            }
            state = .answered(answer: answer, sources: shown, query: query, leftOut: leftOut)
        } catch is CancellationError {
            if self.question == question { state = .idle }
        } catch {
            if self.question == question { state = .failed(error.localizedDescription) }
            log.error("Ask failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func reset() {
        question = ""
        state = .idle
        sourceThreads = []
    }
}

/// The answer card above the search results, as in the design.
struct ClaudeSearchAnswer: View {
    let model: InboxModel
    @State private var settings = ClaudeSettings.shared
    private var ask: ClaudeAskModel { .shared }
    private var hub: MailHub { model.hub }

    private var query: String { hub.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var kind: ClaudeAsk.Kind { ClaudeAsk.kind(of: query) }
    /// Still showing the answer while its sources are listed.
    private var showsSourcesOfAnswer: Bool { ask.answerQuery != nil && ask.answerQuery == query }

    var body: some View {
        if settings.isEnabled, settings.askInSearch, hub.isSearchActive, kind != .none || showsSourcesOfAnswer {
            card
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .task(id: query) {
                    if kind == .question, ask.question != query, !showsSourcesOfAnswer { await ask.ask(query, hub: hub) }
                }
        }
    }

    private var isCurrent: Bool { ask.question == query || showsSourcesOfAnswer }

    @ViewBuilder
    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle").foregroundStyle(Color.claudeDraft).accessibilityHidden(true)
                Text("Claude").font(.subheadline.weight(.semibold))
                Spacer()
            }
            if !isCurrent {
                Button("Ask Claude") { Task { await ask.ask(query, hub: hub) } }
                    .controlSize(.small)
            } else {
                switch ask.state {
                case .idle:
                    EmptyView()
                case .working(let step):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(step).font(.callout).foregroundStyle(.secondary)
                    }
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                case .answered(let answer, let sources, let answerQuery, let leftOut):
                    Text(answer)
                        .font(.body)
                        .lineLimit(nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(sources) { source in
                        Button { show(source, query: answerQuery) } label: { SourceRow(source: source) }
                            .buttonStyle(.plain)
                            .help("Show this message")
                    }
                    if leftOut > 0 {
                        Text("\(leftOut) thread(s) with an excluded label were not sent to Claude.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.claudeDraft.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.claudeDraft.opacity(0.18)))
    }

    /// Lists the threads Claude read as the results and opens the one clicked.
    /// No second Gmail search: it could come back without them.
    private func show(_ source: ClaudeAsk.Source, query answerQuery: String) {
        if !hub.conversations.contains(where: { $0.key == source.key }) {
            hub.showSearchResults(ask.sourceThreads, for: answerQuery)
        }
        model.select(source.key)
    }
}

private struct SourceRow: View {
    let source: ClaudeAsk.Source

    var body: some View {
        HStack(spacing: 8) {
            Text(source.number, format: .number)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.indigo)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            Text(source.sender).font(.callout.weight(.medium)).lineLimit(1)
            Text(source.subject).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            Text(source.date, format: .dateTime.day().month()).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
