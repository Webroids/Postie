import SwiftUI

/// The composer's "Write with Claude" button and popover. Shown only while Claude is on.
struct WriteWithClaudeButton: View {
    let draft: ComposeDraft
    let controller: RichTextController
    @State private var settings = ClaudeSettings.shared
    @State private var isOpen = false

    var body: some View {
        if settings.isEnabled {
            Button { isOpen.toggle() } label: {
                Label("Write with Claude", systemImage: "sparkle")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Color.indigo)
            }
            .help("Write or rewrite this message with Claude")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                WriteWithClaudePopover(draft: draft, controller: controller) { isOpen = false }
            }
        }
    }
}

private struct WriteWithClaudePopover: View {
    let draft: ComposeDraft
    let controller: RichTextController
    let close: () -> Void
    @State private var instruction = ""
    @State private var working: ClaudeWriter.Action?? = nil
    @State private var error: String?
    @FocusState private var focused: Bool

    private var ownText: String {
        draft.ownText ?? draft.body.replacingOccurrences(of: draft.quote, with: "")
    }
    private var hasText: Bool { !ownText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isWorking: Bool { working != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(hasText ? "What should change?" : (draft.quote.isEmpty ? "What should the message say?" : "What should the reply say?"))
                .font(.subheadline.weight(.semibold))
            TextEditor(text: $instruction)
                .font(.body)
                .frame(height: 64)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .focused($focused)
                .accessibilityLabel("Instructions for Claude")
            HStack(spacing: 6) {
                ForEach(ClaudeWriter.Action.allCases) { action in
                    Button { run(action) } label: {
                        if working == .some(action) { ProgressView().controlSize(.mini) } else { Text(action.title) }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(!hasText || isWorking)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Text("⌘Z undoes it")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button { run(nil) } label: {
                    if working == .some(nil) { ProgressView().controlSize(.small) } else { Text("Write") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }
        }
        .padding(14)
        .frame(width: 400)
        .onAppear { focused = true }
    }

    private func run(_ action: ClaudeWriter.Action?) {
        guard let prompt = ClaudeWriter.prompt(instruction: instruction, action: action, draft: ownText, replyingTo: draft.quote) else { return }
        working = .some(action)
        error = nil
        Task {
            defer { working = nil }
            do {
                try await ClaudeWriter.rewrite(prompt: prompt, action: action, draft: draft, controller: controller)
                close()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

extension ClaudeWriter {
    /// Asks Claude and puts the answer into the editor in place of what the person wrote. ⌘Z undoes it.
    @MainActor
    static func rewrite(prompt: String, action: Action?, draft: ComposeDraft, controller: RichTextController) async throws {
        let labels = try await labelNames(accountID: draft.accountID, threadID: draft.gmailThreadID)
        let engine = try ClaudeSettings.shared.client(forMailLabeled: labels)
        let result = try await engine.decode(Result.self, from: ClaudeRequest(
            system: [systemPrompt], user: prompt,
            effort: action == .grammar ? .low : .medium, schema: schema, feature: .write
        ))
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ClaudeError.invalidResponse }
        await controller.replaceOwnText(html(for: text))
    }
}
