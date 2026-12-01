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
                    .padding(.bottom, 8)
            }

            ConversationDetailView(model: model)
                .environment(\.hidesConversationHeader, true)
                .environment(\.threadContentInset, 32)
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
