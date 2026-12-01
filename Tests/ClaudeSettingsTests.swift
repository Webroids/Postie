import Foundation
import Testing
@testable import Postie

@Suite("Claude settings and privacy gate")
@MainActor
struct ClaudeSettingsTests {
    func makeSettings(key: String? = nil, defaults: UserDefaults? = nil, backend: ClaudeSettings.Backend = .apiKey,
                      helper: ClaudeCodeHelper.Status = .missing) -> (ClaudeSettings, MemoryClaudeKeyStore, UserDefaults) {
        let defaults = defaults ?? UserDefaults(suiteName: "postie-claude-tests-\(UUID().uuidString)")!
        let store = MemoryClaudeKeyStore(key)
        let settings = ClaudeSettings(defaults: defaults, keyStore: store, checkHelper: { helper })
        settings.backend = backend
        return (settings, store, defaults)
    }

    @Test func subscriptionIsTheDefaultAndNeedsTheHelper() throws {
        let defaults = UserDefaults(suiteName: "postie-claude-tests-\(UUID().uuidString)")!
        let missing = ClaudeSettings(defaults: defaults, keyStore: MemoryClaudeKeyStore(), checkHelper: { .missing })
        #expect(missing.backend == .subscription)
        missing.isEnabled = true
        #expect(!missing.isReady)
        #expect(throws: ClaudeError.helperMissing) { try missing.client(forMailLabeled: []) }

        let installed = ClaudeSettings(defaults: defaults, keyStore: MemoryClaudeKeyStore(), checkHelper: { .installed })
        #expect(installed.isReady)
        // Wrapped so every reply is counted in the usage log.
        #expect((try installed.client(forMailLabeled: []) as? MeteredClaudeEngine)?.inner is ClaudeCodeEngine)
    }

    @Test func backendChoiceSurvivesARestart() {
        let (settings, store, defaults) = makeSettings(backend: .apiKey)
        #expect(ClaudeSettings(defaults: defaults, keyStore: store, checkHelper: { .missing }).backend == .apiKey)
        settings.backend = .subscription
        #expect(ClaudeSettings(defaults: defaults, keyStore: store, checkHelper: { .missing }).backend == .subscription)
    }

    @Test func helperScriptKeepsClaudeCodeLockedDown() {
        let script = ClaudeCodeHelper.script
        #expect(script.hasPrefix("#!/bin/zsh\n# postie-claude v\(ClaudeCodeHelper.version)\n"))
        for flag in ["-p", "--safe-mode", "--tools \"\"", "--strict-mcp-config", "--no-session-persistence", "--permission-mode dontAsk"] {
            #expect(script.contains(flag), "missing \(flag)")
        }
        #expect(script.contains("unset ANTHROPIC_API_KEY"))
    }

    @Test func helperStatusReadsTheInstalledScript() throws {
        let folder = URL.temporaryDirectory.appending(path: "postie-helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: ClaudeCodeHelper.fileName)
        #expect(ClaudeCodeHelper.status(at: url) == .missing)

        try Data("#!/bin/zsh\n# postie-claude v0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        #expect(ClaudeCodeHelper.status(at: url) == .outdated)

        try Data(ClaudeCodeHelper.script.utf8).write(to: url)
        #expect(ClaudeCodeHelper.status(at: url) == .installed)
    }

    @Test func offUntilTurnedOn() {
        let (settings, _, _) = makeSettings(key: "sk-ant-x")
        #expect(!settings.isEnabled)
        #expect(!settings.isReady)
        #expect(throws: ClaudeError.disabled) { try settings.client(forMailLabeled: []) }
    }

    @Test func needsAKey() throws {
        let (settings, _, _) = makeSettings()
        settings.isEnabled = true
        #expect(throws: ClaudeError.missingAPIKey) { try settings.client(forMailLabeled: []) }

        settings.saveAPIKey("  sk-ant-new \n")
        #expect(settings.hasAPIKey)
        #expect(settings.isReady)
        _ = try settings.client(forMailLabeled: ["INBOX"])
    }

    @Test func keyLivesInTheKeyStoreOnly() throws {
        let (settings, store, defaults) = makeSettings()
        settings.saveAPIKey("sk-ant-secret")
        #expect(try store.load() == "sk-ant-secret")
        #expect(!defaults.dictionaryRepresentation().values.contains { ($0 as? String)?.contains("sk-ant") == true })

        settings.removeAPIKey()
        #expect(!settings.hasAPIKey)
        #expect(try store.load() == nil)
    }

    @Test func blankKeyIsIgnored() {
        let (settings, _, _) = makeSettings()
        settings.saveAPIKey("   ")
        #expect(!settings.hasAPIKey)
    }

    @Test func excludedLabelsNeverReachClaude() {
        let (settings, _, _) = makeSettings(key: "sk-ant-x")
        settings.isEnabled = true
        settings.addExcludedLabel("Finance")
        settings.addExcludedLabel(" legal ")
        settings.addExcludedLabel("FINANCE")

        #expect(settings.excludedLabels == ["Finance", "legal"])
        #expect(throws: ClaudeError.excludedLabel("finance")) {
            try settings.client(forMailLabeled: ["INBOX", "finance"])
        }
        #expect(throws: ClaudeError.excludedLabel("Legal")) {
            try settings.client(forMailLabeled: ["Legal"])
        }

        settings.removeExcludedLabel("FINANCE")
        #expect(settings.excludedLabels == ["legal"])
    }

    @Test func excludedLabelsWinEvenWhenClaudeIsOff() {
        let (settings, _, _) = makeSettings()
        settings.addExcludedLabel("Finance")
        #expect(throws: ClaudeError.excludedLabel("Finance")) { try settings.client(forMailLabeled: ["Finance"]) }
    }

    @Test func choicesSurviveARestart() {
        let (settings, store, defaults) = makeSettings()
        settings.isEnabled = true
        settings.addExcludedLabel("Finance")
        settings.saveAPIKey("sk-ant-x")

        let reopened = ClaudeSettings(defaults: defaults, keyStore: store, checkHelper: { .missing })
        #expect(reopened.isEnabled)
        #expect(reopened.excludedLabels == ["Finance"])
        #expect(reopened.hasAPIKey)
    }

    @Test func labelIDsBecomeNames() {
        let labels = [GmailLabel(id: "Label_42", name: "Finance", type: "user"), GmailLabel(id: "INBOX", name: "INBOX", type: "system")]
        #expect(GmailLabelDirectory.names(for: ["INBOX", "Label_42", "Label_unknown"], in: labels) == ["INBOX", "Finance", "Label_unknown"])
    }

    @Test func labelDirectoryReadsGmailLabels() async throws {
        let transport = LabelTransport()
        let labels = try await GmailLabelDirectory(transport: transport) { "token" }.labels()
        #expect(labels == [GmailLabel(id: "Label_1", name: "Finance", type: "user")])
        let request = try #require(await transport.requests.first)
        #expect(request.url?.path == "/gmail/v1/users/me/labels")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
    }

    actor LabelTransport: GmailTransport {
        private(set) var requests: [URLRequest] = []
        func send(_ request: URLRequest) async throws -> GmailHTTPResponse {
            requests.append(request)
            return GmailHTTPResponse(data: Data(#"{"labels":[{"id":"Label_1","name":"Finance","type":"user"}]}"#.utf8), statusCode: 200)
        }
    }
}
