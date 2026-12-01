import SwiftUI

/// The people column of the chat view.
struct ChatPeopleListView: View {
    let inbox: InboxModel
    private var chat: ChatModel { .shared }
    private var hub: MailHub { inbox.hub }

    private var people: [ChatPerson] { ChatPeople.group(hub.conversations) { hub.email(for: $0) } }

    var body: some View {
        @Bindable var chat = chat
        List(selection: $chat.selectedAddress) {
            ForEach(people) { person in
                ChatPersonRow(person: person)
                    .tag(person.address)
                    .listRowSeparator(.hidden)
            }
            Text("Newsletters and automated mail stay in Mail view.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .selectionDisabled()
        }
        .listStyle(.inset)
        .overlay {
            if people.isEmpty, !hub.isPreparing {
                ContentUnavailableView("No People", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Mail from people in your Inbox shows up here."))
            }
        }
        .onAppear { chat.attach(hub) }
    }
}

struct ChatPersonRow: View {
    let person: ChatPerson

    var body: some View {
        HStack(spacing: 12) {
            ChatAvatar(person: person, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(person.displayName).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(person.latestDate, format: Self.dateStyle(person.latestDate))
                        .font(.caption)
                        .foregroundStyle(person.unreadCount > 0 ? Color.accentColor : .secondary)
                        .fontWeight(person.unreadCount > 0 ? .semibold : .regular)
                }
                HStack(spacing: 8) {
                    Text(person.preview)
                        .font(.subheadline)
                        .foregroundStyle(person.unreadCount > 0 ? .primary : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if person.unreadCount > 0 {
                        Text(person.unreadCount, format: .number)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Color.accentColor, in: Capsule())
                            .accessibilityLabel("\(person.unreadCount) unread")
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    static func dateStyle(_ date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.day().month()
    }
}

struct ChatAvatar: View {
    let person: ChatPerson
    var size: CGFloat = 40

    /// Soft background and strong text pairs from the design.
    private static let palette: [(Color, Color)] = [
        (Color(red: 0.87, green: 0.91, blue: 0.96), Color(red: 0.14, green: 0.25, blue: 0.43)),
        (Color(red: 0.94, green: 0.91, blue: 0.97), Color(red: 0.29, green: 0.17, blue: 0.47)),
        (Color(red: 0.91, green: 0.96, blue: 0.93), Color(red: 0.10, green: 0.36, blue: 0.22)),
        (Color(red: 0.99, green: 0.93, blue: 0.88), Color(red: 0.48, green: 0.24, blue: 0.04)),
        (Color(red: 0.94, green: 0.94, blue: 0.95), Color(red: 0.28, green: 0.28, blue: 0.29))
    ]

    var body: some View {
        // A stable pick per address; String.hashValue changes between launches.
        let index = person.address.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % Self.palette.count
        let (background, foreground) = Self.palette[index]
        Text(person.initials)
            .font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(background, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The conversation with one person: bubbles, Claude's reply chips, and the input.
struct ChatConversationView: View {
    let inbox: InboxModel
    @AppStorage(InboxViewMode.key) private var mode = InboxViewMode.mail
    @State private var text = ""
    @State private var sendError: String?
    @State private var isSending = false
    @FocusState private var inputFocused: Bool

    private var chat: ChatModel { .shared }
    private var hub: MailHub { inbox.hub }
    private var person: ChatPerson? {
        guard let address = chat.selectedAddress else { return nil }
        return ChatPeople.group(hub.conversations) { hub.email(for: $0) }.first { $0.address == address }
    }

    var body: some View {
        if let person {
            let transcript = chat.transcripts[person.address]
            VStack(spacing: 0) {
                header(person)
                Divider()
                bubbles(person, transcript: transcript)
                Divider()
                composer(person)
            }
            .task(id: TaskKey(address: person.address, version: hub.mailboxVersion)) {
                chat.attach(hub)
                await chat.load(person)
                await chat.markRead(person, in: hub.conversations)
                await chat.suggest(for: person)
            }
        } else {
            ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
        }
    }

    private struct TaskKey: Hashable { let address: String; let version: Int }

    private func header(_ person: ChatPerson) -> some View {
        HStack(spacing: 12) {
            ChatAvatar(person: person, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(person.displayName).font(.headline)
                Text(person.address).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open as Email") {
                guard let key = person.keys.first else { return }
                mode = .mail
                inbox.select(key)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func bubbles(_ person: ChatPerson, transcript: ChatModel.Transcript?) -> some View {
        let all = (transcript?.bubbles ?? []) + (chat.pending[person.address] ?? [])
        return ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(ChatTranscript.days(all), id: \.day) { day in
                    Text(day.day, format: .dateTime.weekday(.wide).day().month())
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.quaternary, in: Capsule())
                        .padding(.top, 8)
                    ForEach(day.bubbles) { ChatBubbleView(bubble: $0) }
                }
                if transcript?.isLoading == true, all.isEmpty {
                    ProgressView().padding(40)
                }
                if let error = transcript?.error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .defaultScrollAnchor(.bottom)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func composer(_ person: ChatPerson) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let entry = chat.suggestions[person.address], !entry.replies.isEmpty,
               chat.transcripts[person.address]?.bubbles.last?.id == entry.bubbleID {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle")
                        .foregroundStyle(Color.claudeDraft)
                        .accessibilityHidden(true)
                    ForEach(entry.replies, id: \.self) { reply in
                        Button(reply) {
                            text = reply
                            inputFocused = true
                        }
                        .buttonStyle(ChatChipStyle())
                        .help("Put this in the message field")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Claude’s reply suggestions")
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message \(person.displayName.split(separator: " ").first.map(String.init) ?? person.displayName)",
                          text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.separator))
                    .onSubmit { send(person) }
                Button { send(person) } label: {
                    Group {
                        if isSending { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold)) }
                    }
                    .frame(width: 34, height: 34)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(isSending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || chat.transcripts[person.address]?.replyThread == nil)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
            }
            if let sendError {
                Label(sendError, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            } else if let subject = chat.replySubject(for: person) {
                Text("Sends as an email reply to “\(subject)” with your signature.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func send(_ person: ChatPerson) {
        let message = text
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isSending else { return }
        isSending = true
        sendError = nil
        Task {
            defer { isSending = false }
            do {
                text = ""
                try await chat.send(message, to: person)
            } catch {
                text = message
                sendError = error.localizedDescription
            }
        }
    }
}

struct ChatBubbleView: View {
    let bubble: ChatBubble
    /// Bubbles hug their text, up to about two thirds of a typical reading column, as in the design.
    static let maximumWidth: CGFloat = 480

    var body: some View {
        HStack(spacing: 0) {
            if bubble.isMine { Spacer(minLength: 60) }
            content
                .frame(maxWidth: Self.maximumWidth, alignment: bubble.isMine ? .trailing : .leading)
            if !bubble.isMine { Spacer(minLength: 60) }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let subject = bubble.subject {
                Text(subject)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(bubble.isMine ? Color.white.opacity(0.85) : .secondary)
            }
            if bubble.isInvitation {
                Label(bubble.text, systemImage: "calendar")
                    .help("Open as Email to answer the invitation")
            } else {
                Text(bubble.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !bubble.attachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(bubble.attachments, id: \.self) { name in
                        Label(name, systemImage: "paperclip")
                            .font(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(bubble.isMine ? Color.white.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
            }
            // Room for the time, which sits in the bottom corner without widening the bubble.
            Color.clear.frame(width: 64, height: 10)
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 4) {
                Text(bubble.date, format: .dateTime.hour().minute())
                if bubble.isMine {
                    Image(systemName: bubble.isSending ? "clock" : "checkmark")
                        .accessibilityLabel(bubble.isSending ? "Sending" : "Sent")
                }
            }
            .font(.caption2)
            .foregroundStyle(bubble.isMine ? Color.white.opacity(0.8) : .secondary)
            .fixedSize()
        }
        .foregroundStyle(bubble.isMine ? Color.white : .primary)
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 6)
        .background(bubble.isMine ? Color.accentColor : Color(nsColor: .controlBackgroundColor),
                    in: UnevenRoundedRectangle(cornerRadii: bubble.isMine
                        ? .init(topLeading: 18, bottomLeading: 18, bottomTrailing: 6, topTrailing: 18)
                        : .init(topLeading: 18, bottomLeading: 6, bottomTrailing: 18, topTrailing: 18)))
        .shadow(color: .black.opacity(bubble.isMine ? 0 : 0.06), radius: 1, y: 1)
        .opacity(bubble.isSending ? 0.7 : 1)
    }
}

struct ChatChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // System indigo adapts to light and dark, so the text stays readable in both.
            .foregroundStyle(Color.indigo)
            .background(Color.indigo.opacity(configuration.isPressed ? 0.22 : 0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.indigo.opacity(0.35)))
    }
}
