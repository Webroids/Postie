import SwiftUI

extension EnvironmentValues {
    /// The Lanes reader shows threads with `LanesThreadView` instead of Postie's `ThreadDetailView`.
    @Entry var usesLanesThread = false
}

/// A conversation in the Lanes reader: the newest message open, everything before it folded into
/// one "N earlier messages" row, and quoted history inside a message hidden until asked for.
struct LanesThreadView: View {
    let thread: MailThread
    var accountEmail: String?
    var openDraft: (() -> Void)?
    #if DEBUG
    @State private var showsEarlier = ProcessInfo.processInfo.arguments.contains("-PostieDesignExpandEarlier")
    #else
    @State private var showsEarlier = false
    #endif
    @State private var expanded: Set<String> = []

    private var latest: MailMessage? { thread.latestMessage }
    private var earlier: [MailMessage] { Array(thread.messages.dropLast()) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let openDraft {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.text").foregroundStyle(LaneTokens.secondaryText)
                        Text("This message is an unsent draft.")
                        Spacer(minLength: 8)
                        Button("Open Draft", action: openDraft).buttonStyle(OutlineButtonStyle(height: 28))
                    }
                    .font(.system(size: 13))
                    .padding(12)
                    .background(LaneTokens.note, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if !earlier.isEmpty { earlierMessages }

                if let latest {
                    LanesMessageView(message: latest, accountEmail: accountEmail)
                        .id(latest.id)
                }
                ClaudeDraftCard(threadID: thread.id)
            }
            .padding(.horizontal, 32)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(LaneTokens.panel)
        .onChange(of: thread.id) {
            showsEarlier = false
            expanded = []
        }
    }

    // MARK: Earlier messages

    private var earlierMessages: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showsEarlier.toggle() }
            } label: {
                HStack(spacing: 10) {
                    AvatarStack(names: uniqueSenders)
                    Text(earlier.count == 1 ? String(localized: "1 earlier message") : String(localized: "\(earlier.count) earlier messages"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LaneTokens.primaryText)
                    if let first = earlier.first {
                        Text("since \(first.date.formatted(.dateTime.day().month(.abbreviated)))")
                            .font(.system(size: 12))
                            .foregroundStyle(LaneTokens.secondaryText)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LaneTokens.secondaryText)
                        .rotationEffect(.degrees(showsEarlier ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsEarlier ? String(localized: "Expanded") : String(localized: "Collapsed"))

            if showsEarlier {
                ForEach(earlier) { message in
                    Rectangle().fill(LaneTokens.border).frame(height: 1)
                    if expanded.contains(message.id) {
                        LanesMessageView(message: message, accountEmail: accountEmail) {
                            withAnimation(.easeOut(duration: 0.2)) { _ = expanded.remove(message.id) }
                        }
                        .padding(12)
                    } else {
                        EarlierMessageRow(message: message) {
                            withAnimation(.easeOut(duration: 0.2)) { _ = expanded.insert(message.id) }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .background(LaneTokens.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(LaneTokens.border))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var uniqueSenders: [String] {
        var names: [String] = []
        for message in earlier.reversed() where !names.contains(message.senderName) { names.append(message.senderName) }
        return Array(names.prefix(3))
    }
}

/// Up to three small overlapping initials avatars.
private struct AvatarStack: View {
    let names: [String]

    var body: some View {
        HStack(spacing: -8) {
            ForEach(names, id: \.self) { name in
                InitialsAvatar(name: name, size: 24)
                    .overlay(Circle().strokeBorder(LaneTokens.panel, lineWidth: 2))
            }
        }
    }
}

/// One folded earlier message: who, the first line of what they wrote, and when.
private struct EarlierMessageRow: View {
    let message: MailMessage
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                InitialsAvatar(name: message.senderName, size: 24)
                Text(message.senderName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LaneTokens.primaryText)
                    .lineLimit(1)
                    .fixedSize()
                Text(QuoteSplit.firstLine(of: message.body))
                    .font(.system(size: 13))
                    .foregroundStyle(LaneTokens.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(message.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                    .font(.system(size: 12))
                    .foregroundStyle(LaneTokens.tertiaryText)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(message.senderEmail)
    }
}

/// One open message: sender row, invitation, body with its quoted history folded, attachments.
struct LanesMessageView: View {
    let message: MailMessage
    let accountEmail: String?
    var collapse: (() -> Void)?
    @AppStorage(SettingsKey.messageTextSize) private var messageTextSize = MessageTextSize.defaultSize
    @State private var showsQuote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                InitialsAvatar(name: message.senderName, size: 36, dark: true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(message.senderName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(LaneTokens.primaryText)
                        Text(message.senderEmail)
                            .font(.system(size: 12))
                            .foregroundStyle(LaneTokens.secondaryText)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    MessageRecipientsView(message: message, accountEmail: accountEmail)
                        .font(.system(size: 12))
                }
                Spacer(minLength: 8)
                Text(message.date.formatted(Calendar.current.isDateInToday(message.date)
                                            ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.system(size: 12))
                    .foregroundStyle(LaneTokens.secondaryText)
                if let collapse {
                    Button(action: collapse) {
                        Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold)).foregroundStyle(LaneTokens.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Collapse message")
                }
            }

            if !message.calendarSources.isEmpty {
                CalendarInvitationList(messageID: message.id)
            }

            if let html = message.htmlBody {
                HTMLMessageBody(html: html, plainText: message.body, messageTextSize: messageTextSize)
                    .id(message.id)
            } else {
                plainBody
            }

            if !message.attachments.isEmpty {
                AttachmentList(attachments: message.attachments)
            }
        }
    }

    @ViewBuilder
    private var plainBody: some View {
        let split = QuoteSplit.split(message.body)
        VStack(alignment: .leading, spacing: 8) {
            Text(split.own)
                .font(.system(size: CGFloat(MessageTextSize.clamped(messageTextSize))))
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: 680, alignment: .leading)
            if let quoted = split.quoted {
                Button { showsQuote.toggle() } label: {
                    Text("···")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(LaneTokens.secondaryText)
                        .padding(.horizontal, 8)
                        .frame(height: 18)
                        .background(LaneTokens.track, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(showsQuote ? "Hide quoted text" : "Show quoted text")
                .accessibilityLabel(showsQuote ? "Hide quoted text" : "Show quoted text")
                if showsQuote {
                    Text(quoted)
                        .font(.system(size: CGFloat(MessageTextSize.clamped(messageTextSize))))
                        .foregroundStyle(LaneTokens.secondaryText)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: 680, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Splits a plain-text body into what the sender wrote and the quoted history below it.
nonisolated enum QuoteSplit {
    static func split(_ text: String) -> (own: String, quoted: String?) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            let next = Array(lines[(index + 1)...].prefix(4))
            let quoteStarts = QuoteStripper.startsQuotedHistory(trimmed, next: next)
                || (trimmed.hasPrefix(">") && lines[index...].allSatisfy { line in
                    let line = line.trimmingCharacters(in: .whitespaces)
                    return line.isEmpty || line.hasPrefix(">")
                })
            if quoteStarts {
                let own = lines[..<index].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                // A message that is only a quote (a plain forward) shows as is.
                guard !own.isEmpty else { return (text, nil) }
                return (own, lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }

    /// The opening of a message after its greeting, for a one-line row.
    static func firstLine(of text: String) -> String {
        let own = split(text).own
        return own.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The thread as chat bubbles: quotes and signatures stripped, own messages on the right, with a reply field.
struct LanesThreadChatView: View {
    let hub: MailHub
    let key: ConversationKey
    let conversation: GmailConversation
    @State private var text = ""
    @State private var isSending = false
    @State private var sendError: String?
    @State private var pending: [ChatBubble] = []
    @FocusState private var inputFocused: Bool

    private var bubbles: [ChatBubble] {
        let emails = hub.email(for: key.accountID).map { [key.accountID: $0] } ?? [:]
        var all = ChatTranscript.bubbles(from: [(key.accountID, conversation)], accountEmails: emails)
        // One thread has one subject; the reader's header already shows it.
        for index in all.indices { all[index].subject = nil }
        let known = Set(all.map(\.text))
        return all + pending.filter { !known.contains($0.text) }
    }

    private var otherName: String {
        conversation.messages.last { $0.senderEmail.caseInsensitiveCompare(hub.email(for: key.accountID) ?? "") != .orderedSame }?
            .senderName.split(separator: " ").first.map(String.init) ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(ChatTranscript.days(bubbles), id: \.day) { day in
                        Text(day.day, format: .dateTime.weekday(.wide).day().month())
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LaneTokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(LaneTokens.track, in: Capsule())
                            .padding(.top, 8)
                        ForEach(day.bubbles) { ChatBubbleView(bubble: $0) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .defaultScrollAnchor(.bottom)
            .background(LaneTokens.note)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(otherName.isEmpty ? "Reply" : "Reply to \(otherName)", text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...6)
                        .focused($inputFocused)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(LaneTokens.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(LaneTokens.border))
                    Button(action: send) {
                        Group {
                            if isSending { ProgressView().controlSize(.small) }
                            else { Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold)) }
                        }
                        .foregroundStyle(LaneTokens.onInk)
                        .frame(width: 34, height: 34)
                        .background(LaneTokens.ink, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel("Send")
                }
                if let sendError {
                    Label(sendError, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange)
                } else {
                    Text("Sends as an email reply with your signature (⌘↩).")
                        .font(.system(size: 11))
                        .foregroundStyle(LaneTokens.tertiaryText)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .overlay(alignment: .top) { Rectangle().fill(LaneTokens.border).frame(height: 1) }
        }
        .onChange(of: key) { pending = []; text = ""; sendError = nil }
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isSending, let email = hub.email(for: key.accountID) else { return }
        isSending = true
        sendError = nil
        Task {
            defer { isSending = false }
            do {
                var base = ComposeDraft.reply(to: conversation.presentation(includingBodies: true), accountEmail: email)
                base.accountID = key.accountID
                base.gmailThreadID = key.threadID
                let draft = AutoDraftPolicy.reply(message, base: base, signatureHTML: await hub.signature(for: key.accountID))
                try await hub.send(draft)
                pending.append(ChatBubble(id: "pending-\(UUID().uuidString)", accountID: key.accountID, threadID: key.threadID,
                                          isMine: true, text: message, date: .now, isSending: true))
                text = ""
            } catch {
                sendError = error.localizedDescription
            }
        }
    }
}
