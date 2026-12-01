import SwiftUI

extension EnvironmentValues {
    /// The Lanes reader draws its own subject header above the thread.
    @Entry var hidesConversationHeader = false
    /// Margin around the messages of a thread.
    @Entry var threadContentInset: CGFloat = 20
}

/// What the main window gives a composer shown in its reader slot.
struct InlineComposerChrome {
    /// The W / C letter and whether it is the first account, for the From row.
    var accountBadge: (String?) -> (letter: String, primary: Bool)?
    /// The message was sent, discarded, or closed with its draft kept.
    var close: () -> Void
    /// Continue in a separate window.
    var popOut: (ComposeDraft) -> Void
}

/// The composer laid out for the reader slot: header, From with round account badges, the fields,
/// editor, Claude box and a footer with a black Send button. `ComposerView` owns all behaviour.
struct InlineComposerLayout<Fields: View, Editor: View, Attachments: View, AskClaude: View>: View {
    let chrome: InlineComposerChrome
    let title: String
    let session: DraftSession
    @Binding var draft: ComposeDraft
    let accounts: [SendingAccount]
    let choosesSender: Bool
    let canSend: Bool
    let isSending: Bool
    let sendError: String?
    @ViewBuilder let fields: () -> Fields
    @ViewBuilder let editor: () -> Editor
    @ViewBuilder let attachments: () -> Attachments
    @ViewBuilder let askClaude: () -> AskClaude
    let retrySave: () -> Void
    let attach: () -> Void
    let discard: () -> Void
    let send: () -> Void
    let minimize: () -> Void
    let popOut: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            line
            fromRow
            line
            fields()
            line
            editor()
                .frame(minHeight: 160)
            attachments()
            askClaude()
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            if let sendError {
                Label(sendError, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
                    .onAppear { AccessibilityNotification.Announcement(sendError).post() }
            }
            line
            footer
        }
        .background(LaneTokens.panel)
    }

    private var line: some View { Rectangle().fill(LaneTokens.border).frame(height: 1) }

    private var header: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(LaneTokens.primaryText)
            Spacer(minLength: 8)
            saveStatus
                .font(.system(size: 12))
                .foregroundStyle(LaneTokens.tertiaryText)
            SquareIconButton(symbol: "minus", label: "Close and keep the draft", action: minimize)
            SquareIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Open in a separate window", action: popOut)
            SquareIconButton(symbol: "xmark", label: "Close", action: minimize)
        }
        .padding(.horizontal, 24)
        .frame(height: 62)
    }

    @ViewBuilder
    private var saveStatus: some View {
        switch session.state {
        case .idle: Text("Drafts save automatically")
        case .saving: Text("Saving…")
        case .savedLocally: Text("Saved on this Mac")
        case .saved: Text(session.isSaved(draft) ? "Draft saved \(LaneDate.time(.now))" : "Unsaved changes")
        case .failed(let error):
            Button { retrySave() } label: { Label("Not saved · Retry", systemImage: "exclamationmark.triangle") }
                .buttonStyle(.plain)
                .help(error)
        }
    }

    private var fromRow: some View {
        HStack(spacing: 10) {
            Text("From")
                .font(.system(size: 13))
                .foregroundStyle(LaneTokens.secondaryText)
                .frame(width: 58, alignment: .leading)
            if choosesSender {
                ForEach(accounts) { account in
                    let badge = chrome.accountBadge(account.id)
                    let selected = draft.accountID == account.id
                    Button { draft.accountID = account.id } label: {
                        AccountBadge(letter: badge?.letter ?? "?", primary: badge?.primary ?? true, size: 24,
                                     ringed: selected, faded: !selected)
                    }
                    .buttonStyle(.plain)
                    .help(account.email)
                    .accessibilityLabel(account.email)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text((accounts.first { $0.id == draft.accountID } ?? accounts.first)?.email ?? "")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(LaneTokens.primaryText)
                .padding(.leading, choosesSender ? 4 : 0)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(height: 50)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button(action: discard) {
                Image(systemName: "trash").font(.system(size: 15)).foregroundStyle(LaneTokens.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Discard Draft")
            .accessibilityLabel("Discard Draft")
            Spacer()
            Button(action: attach) {
                Image(systemName: "paperclip").font(.system(size: 15)).foregroundStyle(LaneTokens.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Attach Files")
            .accessibilityLabel("Attach Files")
            Button { if !isSending { send() } } label: {
                HStack(spacing: 8) {
                    if isSending { ProgressView().controlSize(.small).tint(LaneTokens.onInk) }
                    else { Image(systemName: "paperplane") }
                    Text("Send")
                }
            }
            .buttonStyle(InkButtonStyle())
            .opacity(canSend || isSending ? 1 : 0.4)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: [.command])
            .help("Send with Gmail (⌘↩)")
        }
        .padding(.horizontal, 24)
        .frame(height: 60)
    }
}

/// "Ask Claude to write or change this mail…" with quick rewrite chips, inline under the editor.
struct InlineAskClaudeBox: View {
    let draft: ComposeDraft
    let controller: RichTextController
    @State private var settings = ClaudeSettings.shared
    @State private var instruction = ""
    @State private var working: ClaudeWriter.Action?? = nil
    @State private var error: String?

    private var ownText: String { draft.ownText ?? draft.body.replacingOccurrences(of: draft.quote, with: "") }
    private var hasText: Bool { !ownText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        if settings.isEnabled {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").font(.system(size: 12)).foregroundStyle(LaneTokens.primaryText)
                    TextField(hasText ? "Ask Claude to change this mail…" : "Ask Claude to write this mail…", text: $instruction)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .onSubmit { run(nil) }
                    Button { run(nil) } label: {
                        Group {
                            if working == .some(nil) { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "arrow.up").font(.system(size: 12, weight: .semibold)) }
                        }
                        .foregroundStyle(LaneTokens.onInk)
                        .frame(width: 26, height: 26)
                        .background(LaneTokens.ink, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working != nil)
                    .accessibilityLabel("Ask Claude")
                }
                HStack(spacing: 6) {
                    ForEach(ClaudeWriter.Action.allCases) { action in
                        Button { run(action) } label: {
                            if working == .some(action) { ProgressView().controlSize(.mini) } else { Text(action.title) }
                        }
                        .buttonStyle(OutlineButtonStyle(height: 26))
                        .disabled(!hasText || working != nil)
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange)
                }
            }
            .padding(14)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(LaneTokens.ink, lineWidth: 1.5))
        }
    }

    private func run(_ action: ClaudeWriter.Action?) {
        guard let prompt = ClaudeWriter.prompt(instruction: instruction, action: action, draft: ownText, replyingTo: draft.quote) else { return }
        working = .some(action)
        error = nil
        Task {
            defer { working = nil }
            do {
                try await ClaudeWriter.rewrite(prompt: prompt, action: action, draft: draft, controller: controller)
                instruction = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
