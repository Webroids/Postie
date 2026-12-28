import Foundation
import Observation

/// The Claude switches from Settings > Claude, and the one place that decides whether Claude may run.
/// Features that send mail content get their client from `ClaudeMailGate`, which checks the excluded labels first.
@Observable
final class ClaudeSettings {
    enum Key {
        static let isEnabled = "claude.enabled"
        static let excludedLabels = "claude.excludedLabels"
        static let backend = "claude.backend"
        static let autoDraftReplies = "claude.autoDraftReplies"
        static let replySuggestions = "claude.replySuggestions"
        static let askInSearch = "claude.askInSearch"
        static let connectEnabled = "claude.connect.enabled"
        static let connectPolicies = "claude.connect.policies"
    }

    /// Who pays: the Claude subscription this Mac is signed in to (through Claude Code), or an API key.
    enum Backend: String, CaseIterable, Identifiable {
        case subscription, apiKey
        var id: Self { self }
    }

    static let shared = ClaudeSettings()

    /// Off until the user turns it on.
    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Key.isEnabled) }
    }

    /// Label names whose mail is never sent to Claude. Matched case-insensitively.
    private(set) var excludedLabels: [String] {
        didSet { defaults.set(excludedLabels, forKey: Key.excludedLabels) }
    }

    var backend: Backend {
        didSet { defaults.set(backend.rawValue, forKey: Key.backend) }
    }

    /// Draft replies to new mail from people the user has written to. Only matters while Claude is on.
    var autoDraftReplies: Bool {
        didSet { defaults.set(autoDraftReplies, forKey: Key.autoDraftReplies) }
    }

    /// Three short reply options above the chat view's input.
    var replySuggestions: Bool {
        didSet { defaults.set(replySuggestions, forKey: Key.replySuggestions) }
    }

    /// A short answer above the search results when the search is a question.
    var askInSearch: Bool {
        didSet { defaults.set(askInSearch, forKey: Key.askInSearch) }
    }

    /// "Let Claude use Postie": Claude Desktop and Claude Code reach Postie through postie-mcp. Off until turned on.
    var connectEnabled: Bool {
        didSet { defaults.set(connectEnabled, forKey: Key.connectEnabled) }
    }

    private var connectPolicies: [String: String] {
        didSet { defaults.set(connectPolicies, forKey: Key.connectPolicies) }
    }

    func policy(for group: ConnectPermissionGroup) -> ConnectPolicy {
        connectPolicies[group.rawValue].flatMap(ConnectPolicy.init) ?? group.defaultPolicy
    }

    func setPolicy(_ policy: ConnectPolicy, for group: ConnectPermissionGroup) {
        connectPolicies[group.rawValue] = policy.rawValue
    }

    private(set) var helperStatus: ClaudeCodeHelper.Status

    private(set) var hasAPIKey = false
    private(set) var keyError: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyStore: any ClaudeKeyStore
    @ObservationIgnored private let makeClient: (@escaping @Sendable () throws -> String) -> any ClaudeEngine
    @ObservationIgnored private let makeCodeEngine: () -> any ClaudeEngine
    @ObservationIgnored private let checkHelper: () -> ClaudeCodeHelper.Status

    init(defaults: UserDefaults = .standard, keyStore: any ClaudeKeyStore = KeychainClaudeKeyStore(),
         makeClient: @escaping (@escaping @Sendable () throws -> String) -> any ClaudeEngine = { ClaudeClient(apiKey: $0) },
         makeCodeEngine: @escaping () -> any ClaudeEngine = { ClaudeCodeEngine() },
         checkHelper: @escaping () -> ClaudeCodeHelper.Status = { ClaudeCodeHelper.status() }) {
        self.defaults = defaults
        self.keyStore = keyStore
        self.makeClient = makeClient
        self.makeCodeEngine = makeCodeEngine
        self.checkHelper = checkHelper
        helperStatus = checkHelper()
        backend = defaults.string(forKey: Key.backend).flatMap(Backend.init) ?? .subscription
        isEnabled = defaults.bool(forKey: Key.isEnabled)
        autoDraftReplies = defaults.object(forKey: Key.autoDraftReplies) as? Bool ?? true
        replySuggestions = defaults.object(forKey: Key.replySuggestions) as? Bool ?? true
        askInSearch = defaults.object(forKey: Key.askInSearch) as? Bool ?? true
        connectEnabled = defaults.bool(forKey: Key.connectEnabled)
        connectPolicies = defaults.dictionary(forKey: Key.connectPolicies) as? [String: String] ?? [:]
        excludedLabels = defaults.stringArray(forKey: Key.excludedLabels) ?? []
        do { hasAPIKey = !(try keyStore.load() ?? "").isEmpty }
        catch { keyError = error.localizedDescription }
    }

    var isReady: Bool {
        guard isEnabled else { return false }
        return switch backend {
        case .subscription: helperStatus == .installed
        case .apiKey: hasAPIKey
        }
    }

    // MARK: Claude Code helper

    /// Looks again, after the user installed or removed the helper.
    func refreshHelperStatus() { helperStatus = checkHelper() }

    /// Runs one tiny prompt through the current backend. Sends no mail.
    func testConnection() async throws -> ClaudeReply {
        try await engine().send(ClaudeRequest(user: "Reply with the single word OK.", effort: .low))
    }

    // MARK: API key

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try keyStore.save(trimmed)
            hasAPIKey = true
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
    }

    func removeAPIKey() {
        do {
            try keyStore.delete()
            hasAPIKey = false
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
    }

    /// Asks Anthropic whether the saved key works. Sends no mail and costs no tokens.
    func verifyAPIKey() async throws {
        guard isEnabled else { throw ClaudeError.disabled }
        try await apiClient().verifyKey()
    }

    // MARK: Privacy

    func addExcludedLabel(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !excludedLabels.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        excludedLabels.append(trimmed)
        excludedLabels.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func removeExcludedLabel(_ name: String) {
        excludedLabels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The first excluded label among `labelNames`, if any.
    func excludedLabel(in labelNames: some Sequence<String>) -> String? {
        let excluded = Set(excludedLabels.map { $0.lowercased() })
        return labelNames.first { excluded.contains($0.lowercased()) }
    }

    // MARK: Gate

    /// A client for work on mail with these labels. Throws when Claude is off, has no key,
    /// or the mail carries an excluded label. Pass label *names*, not Gmail label IDs.
    func client(forMailLabeled labelNames: some Sequence<String>) throws -> any ClaudeEngine {
        if let label = excludedLabel(in: labelNames) { throw ClaudeError.excludedLabel(label) }
        return MeteredClaudeEngine(try engine())
    }

    private func engine() throws -> any ClaudeEngine {
        guard isEnabled else { throw ClaudeError.disabled }
        switch backend {
        case .subscription:
            guard helperStatus != .missing else { throw ClaudeError.helperMissing }
            return makeCodeEngine()
        case .apiKey:
            guard hasAPIKey else { throw ClaudeError.missingAPIKey }
            let store = keyStore
            return makeClient {
                guard let key = try store.load(), !key.isEmpty else { throw ClaudeError.missingAPIKey }
                return key
            }
        }
    }

    private func apiClient() throws -> ClaudeClient {
        guard hasAPIKey else { throw ClaudeError.missingAPIKey }
        let store = keyStore
        return ClaudeClient { [store] in
            guard let key = try store.load(), !key.isEmpty else { throw ClaudeError.missingAPIKey }
            return key
        }
    }
}
