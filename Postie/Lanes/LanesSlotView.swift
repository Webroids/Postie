import SwiftUI

/// The right-hand slot of the main panel: the open conversation, or the composer.
struct LanesSlotView: View {
    let state: LanesState
    @Environment(\.openWindow) private var openWindow

    private var hub: MailHub { state.hub }

    var body: some View {
        switch state.slot {
        case .composer(let draft):
            ComposerView(draft: draft, drafts: hub.draftStorage, send: hub.send,
                         accounts: hub.sendingAccounts, suggestContacts: hub.contacts, signature: hub.signature,
                         inline: InlineComposerChrome(
                            accountBadge: { id in
                                guard let id else { return nil }
                                return (state.badge(for: id), state.isPrimary(id))
                            },
                            close: { state.composer = nil },
                            popOut: { draft in
                                state.composer = nil
                                openWindow(id: "composer", value: draft)
                            }))
                .id(draft.id)
        case .reader:
            LanesReader(state: state)
        case .none:
            EmptyView()
        }
    }
}

/// The open conversation: a row of icon buttons, category and status, the subject, then the messages.
struct LanesReader: View {
    let state: LanesState

    private var hub: MailHub { state.hub }
    private var model: InboxModel { state.inbox }

    var body: some View {
        let actions = model.mailActions
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SquareIconButton(symbol: "archivebox", label: "Archive", action: actions.archive)
                SquareIconButton(symbol: "trash", label: "Move to Trash", action: actions.trash)
                SquareIconButton(symbol: "arrowshape.turn.up.left", label: "Reply", action: actions.reply)
                SquareIconButton(symbol: "arrowshape.turn.up.left.2", label: "Reply All", action: actions.replyAll)
                SquareIconButton(symbol: "arrowshape.turn.up.right", label: "Forward", action: actions.forward)
                Spacer(minLength: 8)
                if let key = model.selectedID {
                    ReaderModeSwitch(isChat: state.chatThreads.contains(key)) { chat in
                        if chat { state.chatThreads.insert(key) } else { state.chatThreads.remove(key) }
                    }
                }
                SquareIconButton(symbol: "clock", label: "Snooze (not available yet)", action: nil)
                SquareIconButton(symbol: model.selected?.conversation.isStarred == true ? "star.fill" : "star",
                                 label: "Flag", action: actions.toggleFlag)
                SquareIconButton(symbol: "xmark", label: "Close", action: state.closeSlot)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)
            .padding(.bottom, 14)

            if let key = model.selectedID, let item = hub.list[key] {
                header(item)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 12)
            }

            if let key = model.selectedID, state.chatThreads.contains(key) {
                if let conversation = hub.openConversation(for: key), conversation.messages.allSatisfy(\.bodyLoaded) {
                    LanesThreadChatView(hub: hub, key: key, conversation: conversation)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ConversationDetailView(model: model)
                    .environment(\.usesLanesThread, true)
            }
        }
    }

    private func header(_ item: MergedConversation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if hub.mailbox == .inbox || hub.isSearchActive {
                    CategoryChip(category: state.category(item), bordered: true)
                }
                if state.needsReply(item) {
                    Text("Needs a reply")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(MailCategory.clients.color, in: Capsule())
                }
                let count = item.conversation.messages.count
                Text(count == 1 ? String(localized: "1 message") : String(localized: "\(count) messages"))
                    .font(.system(size: 12))
                    .foregroundStyle(LaneTokens.secondaryText)
                if state.accountIDs.count > 1 {
                    Spacer(minLength: 4)
                    AccountBadge(letter: state.badge(for: item.key.accountID), primary: state.isPrimary(item.key.accountID), size: 18)
                    Text(hub.email(for: item.key.accountID) ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(LaneTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Text(item.conversation.subject)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(LaneTokens.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Mail | Chat for the open thread: chat shows the same messages as bubbles, without quotes and signatures.
private struct ReaderModeSwitch: View {
    let isChat: Bool
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment("envelope", "Mail", selected: !isChat) { choose(false) }
            segment("bubble.left.and.bubble.right", "Chat", selected: isChat) { choose(true) }
        }
        .padding(2)
        .background(LaneTokens.track, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help("Show this thread as mail or as a chat")
    }

    private func segment(_ symbol: String, _ title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? LaneTokens.primaryText : LaneTokens.secondaryText)
                .frame(width: 34, height: 28)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LaneTokens.segment)
                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
