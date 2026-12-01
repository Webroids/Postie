import AppKit
import SwiftUI

/// Claude Desktop's config file: adds Postie to `mcpServers`, keeping everything else as it is.
nonisolated enum ClaudeDesktopConfig {
    static let fileName = "claude_desktop_config.json"

    static func merged(_ existing: Data?, helperPath: String) throws -> Data {
        var root: [String: Any] = [:]
        if let existing, !existing.isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            root = object
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers["postie"] = ["command": helperPath, "args": [String]()]
        root["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The user's real home folder; inside the sandbox the usual APIs point to Postie's container.
    static var realHome: URL {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return URL.homeDirectory }
        return URL(fileURLWithPath: String(cString: directory))
    }

    static var folder: URL { realHome.appending(path: "Library/Application Support/Claude", directoryHint: .isDirectory) }

    static func claudeCodeCommand(helperPath: String) -> String {
        "claude mcp add --scope user postie -- \"\(helperPath)\""
    }
}

/// Settings > Claude: "Claude on this Mac" and "Claude may", as in the design, plus the activity log.
struct ConnectSettingsSections: View {
    @Bindable var settings: ClaudeSettings
    private var connect: ClaudeConnect { .shared }
    @AppStorage("claude.connect.desktopAdded") private var desktopAdded = false
    @State private var message: String?
    @State private var showsActivity = false

    private var helperPath: String { ClaudeConnect.helperURL.path }

    var body: some View {
        Section {
            Toggle(isOn: $settings.connectEnabled) {
                Text("Let Claude use Postie")
                Text("Claude Desktop and Claude Code connect through a helper inside Postie. No extra server.")
            }
            .onChange(of: settings.connectEnabled) { connect.update() }
            if let error = connect.listenError {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            LabeledContent("Claude Desktop") {
                HStack {
                    status(client: "claude-ai", added: desktopAdded)
                    Button(desktopAdded ? "Add Again…" : "Add to Claude Desktop…", action: addToClaudeDesktop)
                }
            }
            LabeledContent("Claude Code") {
                HStack {
                    status(client: "claude-code", added: false)
                    Button("Copy Command") { copy(ClaudeDesktopConfig.claudeCodeCommand(helperPath: helperPath), note: String(localized: "Copied. Run it in Terminal.")) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Or add it to any MCP client yourself").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy") { copy(helperPath, note: String(localized: "Copied the helper’s path.")) }.controlSize(.small)
                }
                Text(helperPath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("Claude on this Mac")
        }

        Section {
            ForEach(ConnectPermissionGroup.allCases) { group in
                Picker(group.title, selection: Binding(get: { settings.policy(for: group) }, set: { settings.setPolicy($0, for: group) })) {
                    ForEach(ConnectPolicy.allCases) { Text($0.title).tag($0) }
                }
            }
            Button("Activity…") { showsActivity = true }
                .disabled(connect.activity.isEmpty)
        } header: {
            Text("Claude may")
        } footer: {
            Text("“Ask first” shows a confirmation in Postie before anything happens. Claude can never delete mail.")
        }
        .disabled(!settings.connectEnabled)
        .sheet(isPresented: $showsActivity) { ConnectActivityView(connect: connect) }
    }

    @ViewBuilder
    private func status(client: String, added: Bool) -> some View {
        if connect.connectedClients.contains(client) {
            Label("Connected", systemImage: "circle.fill")
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .foregroundStyle(.green)
                .imageScale(.small)
        } else if added {
            Text("Added").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func copy(_ text: String, note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        message = note
    }

    /// The sandbox only lets Postie change Claude's config file after the user picks its folder.
    private func addToClaudeDesktop() {
        let panel = NSOpenPanel()
        panel.directoryURL = ClaudeDesktopConfig.folder.deletingLastPathComponent()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Add Postie")
        panel.message = String(localized: "Choose the “Claude” folder. Postie adds itself to Claude Desktop’s settings file there.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let file = folder.appending(path: ClaudeDesktopConfig.fileName)
        do {
            let existing = try? Data(contentsOf: file)
            try ClaudeDesktopConfig.merged(existing, helperPath: helperPath).write(to: file, options: .atomic)
            desktopAdded = true
            message = String(localized: "Added. Quit and reopen Claude Desktop to connect.")
        } catch {
            message = error.localizedDescription
        }
    }
}

struct ConnectActivityView: View {
    let connect: ClaudeConnect
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Claude activity").font(.headline).padding()
            List(connect.activity) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.summary).lineLimit(1)
                        Spacer()
                        Text(entry.outcome.title)
                            .font(.caption)
                            .foregroundStyle(entry.outcome == .failed || entry.outcome == .declined ? .orange : .secondary)
                    }
                    Text("\(entry.clientTitle) · \(entry.tool) · \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !entry.detail.isEmpty {
                        Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            HStack {
                Button("Clear", role: .destructive) { connect.clearActivity() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 520, height: 420)
    }
}

/// The sidebar footer from the design: shown while Claude may use Postie.
struct ClaudeConnectFooter: View {
    @State private var settings = ClaudeSettings.shared
    private var connect: ClaudeConnect { .shared }

    var body: some View {
        if settings.connectEnabled {
            let connected = !connect.connectedClients.isEmpty
            SettingsLink {
                HStack(spacing: 8) {
                    Circle()
                        .fill(connected ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(connected ? "Claude connected" : "Claude ready")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(connected ? "Claude Desktop or Claude Code used Postie in the last few minutes" : "Waiting for Claude Desktop or Claude Code")
        }
    }
}

/// The welcome screen's optional Claude note, as in the design. Nothing is turned on from here.
struct ClaudeWelcomeNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.claudeDraft)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Use with Claude (optional)").font(.callout.weight(.semibold))
                Text("Claude can draft replies in Postie, and Claude Desktop and Claude Code can read and draft your mail. Turn it on later in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: 400)
        .background(Color.claudeDraft.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.claudeDraft.opacity(0.18)))
        .accessibilityElement(children: .combine)
    }
}
