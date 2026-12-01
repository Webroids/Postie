import AppKit
import SwiftUI

/// Settings > Claude. Later parts add "In the app" and "Claude on this Mac" sections below these.
struct ClaudeSettingsView: View {
    let accounts: AccountStore
    @Bindable var settings: ClaudeSettings

    init(accounts: AccountStore, settings: ClaudeSettings = .shared) {
        self.accounts = accounts
        self.settings = settings
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.isEnabled) {
                    Text("Use Claude in Postie")
                    Text("Off until you turn it on. Mail is sent to Anthropic only when a Claude feature needs it.")
                }
                Picker("Run Claude with", selection: $settings.backend) {
                    Text("My Claude subscription").tag(ClaudeSettings.Backend.subscription)
                    Text("An API key").tag(ClaudeSettings.Backend.apiKey)
                }
                switch settings.backend {
                case .subscription: SubscriptionRow(settings: settings)
                case .apiKey: APIKeyRow(settings: settings)
                }
            } header: {
                Text("Claude")
            }

            Section("In the app") {
                Toggle(isOn: $settings.autoDraftReplies) {
                    Text("Draft replies automatically")
                    Text("For new mail from people you’ve written to before. Drafts are saved in Gmail and never send by themselves.")
                }
                Toggle("Reply suggestions in chat view", isOn: $settings.replySuggestions)
                Toggle(isOn: $settings.askInSearch) {
                    Text("Ask Claude in search")
                    Text("When a search ends with “?”, Claude answers from the matching mail.")
                }
                if settings.isEnabled, settings.autoDraftReplies, let error = ClaudeDrafter.shared.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            .disabled(!settings.isEnabled)

            ClaudeModelsSection()
                .disabled(!settings.isEnabled)
            ClaudeUsageSection(backend: settings.backend)

            ExcludedLabelsSection(accounts: accounts, settings: settings)

            ConnectSettingsSections(settings: settings)
        }
        .formStyle(.grouped)
    }
}

/// Claude Code on this Mac, through the helper script in Postie's Application Scripts folder.
private struct SubscriptionRow: View {
    let settings: ClaudeSettings
    @State private var check: ConnectionCheck = .idle
    @State private var installError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                HStack {
                    if settings.helperStatus != .installed {
                        Button(settings.helperStatus == .missing ? "Install Helper…" : "Update Helper…", action: install)
                    }
                    Button("Test", action: test)
                        .disabled(check == .checking || !settings.isEnabled || settings.helperStatus == .missing)
                        .help(settings.isEnabled ? "Send one short test prompt to Claude" : "Turn on Claude to test")
                }
            } label: {
                Text("Via Claude Code")
                Text(description)
            }
            if let installError {
                Label(installError, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            check.view
        }
        .onAppear { settings.refreshHelperStatus() }
    }

    private var description: String {
        switch settings.helperStatus {
        case .installed: String(localized: "Uses the Claude account Claude Code is signed in to, with all its tools turned off.")
        case .outdated: String(localized: "The helper is out of date. Update it to keep using Claude.")
        case .missing: String(localized: "Needs Claude Code signed in on this Mac, and a small helper Postie may run.")
        }
    }

    private func test() {
        check = .checking
        Task {
            do {
                _ = try await settings.testConnection()
                check = .ok
            } catch {
                check = .failed(error.localizedDescription)
            }
        }
    }

    /// The sandboxed app may not write the scripts folder itself, so the user saves the helper there.
    private func install() {
        guard let directory = ClaudeCodeHelper.directory else { return }
        let panel = NSSavePanel()
        panel.directoryURL = directory
        panel.nameFieldStringValue = ClaudeCodeHelper.fileName
        panel.message = String(localized: "Save the helper in this folder so Postie can run Claude Code.")
        panel.prompt = String(localized: "Install")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
                  url.lastPathComponent == ClaudeCodeHelper.fileName else {
                installError = String(localized: "Save it as “\(ClaudeCodeHelper.fileName)” in the folder that opened.")
                return
            }
            try Data(ClaudeCodeHelper.script.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            installError = nil
        } catch {
            installError = error.localizedDescription
        }
        settings.refreshHelperStatus()
    }
}

/// The result of a Check or Test button.
private enum ConnectionCheck: Equatable {
    case idle, checking, ok, failed(String)

    @ViewBuilder var view: some View {
        switch self {
        case .idle: EmptyView()
        case .checking: ProgressView().controlSize(.small).accessibilityLabel("Checking…")
        case .ok: Label("Claude answered.", systemImage: "checkmark.circle").font(.callout).foregroundStyle(.green)
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
        }
    }
}

private struct APIKeyRow: View {
    let settings: ClaudeSettings
    @State private var draft = ""
    @State private var check: CheckState = .idle

    enum CheckState: Equatable { case idle, checking, ok, failed(String) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if settings.hasAPIKey {
                LabeledContent {
                    HStack {
                        Button("Check") { verify() }
                            .disabled(check == .checking || !settings.isEnabled)
                            .help(settings.isEnabled ? "Ask Anthropic whether the key works" : "Turn on Claude to check the key")
                        Button("Remove", role: .destructive) {
                            settings.removeAPIKey()
                            check = .idle
                        }
                    }
                } label: {
                    Text("API key")
                    Text("Saved in your Keychain")
                }
            } else {
                LabeledContent {
                    HStack {
                        SecureField("sk-ant-…", text: $draft)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 180)
                            .onSubmit(save)
                        Button("Save", action: save)
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } label: {
                    Text("API key")
                    Text("From console.anthropic.com. Stored only in your Keychain.")
                }
            }
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        switch check {
        case .idle: if let error = settings.keyError { statusText(error, systemImage: "exclamationmark.triangle", color: .orange) }
        case .checking: ProgressView().controlSize(.small).accessibilityLabel("Checking key…")
        case .ok: statusText(String(localized: "The key works."), systemImage: "checkmark.circle", color: .green)
        case .failed(let message): statusText(message, systemImage: "exclamationmark.triangle", color: .orange)
        }
    }

    private func statusText(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(color)
    }

    private func save() {
        settings.saveAPIKey(draft)
        draft = ""
        check = .idle
    }

    private func verify() {
        check = .checking
        Task {
            do {
                try await settings.verifyAPIKey()
                check = .ok
            } catch {
                check = .failed(error.localizedDescription)
            }
        }
    }
}

private struct ExcludedLabelsSection: View {
    let accounts: AccountStore
    let settings: ClaudeSettings
    @State private var available: [String] = []
    @State private var typed = ""

    private var offered: [String] {
        available.filter { name in !settings.excludedLabels.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
    }

    var body: some View {
        Section {
            ForEach(settings.excludedLabels, id: \.self) { label in
                HStack {
                    Label(label, systemImage: "tag")
                    Spacer()
                    Button {
                        settings.removeExcludedLabel(label)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Stop excluding \(label)")
                }
            }
            HStack {
                TextField("Label name", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addTyped)
                Button("Add", action: addTyped)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                if !offered.isEmpty {
                    Menu("Choose") {
                        ForEach(offered, id: \.self) { name in
                            Button(name) { settings.addExcludedLabel(name) }
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel("Choose a Gmail label")
                }
            }
        } header: {
            Text("Never send to Claude")
        } footer: {
            Text("Mail with any of these Gmail labels stays on this Mac, for every Claude feature.")
        }
        .task(id: accounts.accounts.map(\.id)) { await loadLabels() }
    }

    private func addTyped() {
        settings.addExcludedLabel(typed)
        typed = ""
    }

    private func loadLabels() async {
        var names = Set<String>()
        for account in accounts.accounts where !account.needsReconnect {
            let id = account.id
            let directory = GmailLabelDirectory { [accounts] in try await accounts.accessToken(for: id) }
            // Settings works without the list; typing a name is always possible.
            guard let labels = try? await directory.labels() else { continue }
            names.formUnion(labels.filter(\.isUserLabel).map(\.name))
        }
        available = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

#Preview("Claude settings") {
    ClaudeSettingsView(accounts: AccountStore(vault: MemoryAccountVault()), settings: ClaudeSettings(
        defaults: UserDefaults(suiteName: "claude-preview")!, keyStore: MemoryClaudeKeyStore()
    ))
    .frame(width: 520, height: 420)
}
