import SwiftUI

extension Color {
    /// The ✦ colour from the design.
    static let claudeDraft = Color(red: 0x5E / 255, green: 0x5C / 255, blue: 0xE6 / 255)
}

/// ✦ in a list row when Claude has a draft ready for the thread.
struct ClaudeDraftMark: View {
    let threadID: String
    var size: CGFloat = 11
    private var drafter: ClaudeDrafter { .shared }

    var body: some View {
        if drafter.readyDraft(threadID: threadID) != nil {
            Image(systemName: "sparkle")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Color.claudeDraft)
                .help("Claude draft ready")
                .accessibilityLabel("Claude draft ready")
        }
    }
}

/// The draft under the conversation, as in the design: Send, Edit, Dismiss. Nothing happens without a click.
struct ClaudeDraftCard: View {
    let threadID: String
    private var drafter: ClaudeDrafter { .shared }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.composeHandler) private var composeHandler
    @State private var busy: Action?
    @State private var error: String?

    enum Action { case send, edit, dismiss }

    var body: some View {
        if let record = drafter.readyDraft(threadID: threadID) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("Claude drafted a reply")
                        .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 8)
                    if !record.reason.isEmpty {
                        Text(record.reason)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(record.text)
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 8) {
                    Button("Dismiss", role: .destructive) { run(.dismiss, record) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button { run(.edit, record) } label: { label("Edit", for: .edit) }
                        .buttonStyle(DraftCardButtonStyle(prominent: false))
                    Button { run(.send, record) } label: { label("Send", for: .send) }
                        .buttonStyle(DraftCardButtonStyle(prominent: true))
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                }
                .disabled(busy != nil)
            }
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary, lineWidth: 1.5))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Claude’s draft")
            .task(id: record.id) { await drafter.checkStillThere(record) }
        }
    }

    @ViewBuilder
    private func label(_ title: LocalizedStringKey, for action: Action) -> some View {
        if busy == action { ProgressView().controlSize(.small) } else { Text(title) }
    }

    private func run(_ action: Action, _ record: ClaudeDraftRecord) {
        busy = action
        error = nil
        Task {
            defer { busy = nil }
            do {
                switch action {
                case .send: try await drafter.send(record)
                case .dismiss: try await drafter.dismiss(record)
                case .edit:
                    if let draft = try await drafter.edit(record) {
                        if let composeHandler { composeHandler.open(draft) } else { openWindow(id: "composer", value: draft) }
                    }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Black Send and white Edit, as in the design.
private struct DraftCardButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(prominent ? Color(nsColor: .textBackgroundColor) : .primary)
            .padding(.horizontal, 14)
            .frame(minWidth: 64, minHeight: 30)
            .background(prominent ? AnyShapeStyle(.primary) : AnyShapeStyle(.background), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(prominent ? .clear : Color.secondary.opacity(0.35)))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

#Preview("Claude draft card") {
    ClaudeDraftCard(threadID: "preview")
        .padding()
        .frame(width: 560)
}
