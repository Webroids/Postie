import SwiftUI

/// One column per category, scrolling sideways. Each lane shows its newest mail as cards.
struct LanesOverview: View {
    let state: LanesState
    /// Cards per lane before "Show all".
    static let cardLimit = 5

    private var hub: MailHub { state.hub }

    private var lanes: [MailCategory] {
        let items = state.visible
        var lanes = MailCategory.named
        if !state.lane(.other, in: items).isEmpty { lanes.append(.other) }
        return lanes
    }

    private func scroll(_ proxy: ScrollViewProxy, to category: MailCategory?) {
        guard let category else { return }
        // After the reader's slide-in has changed the width.
        Task {
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(category, anchor: .leading) }
        }
    }

    var body: some View {
        let items = state.visible
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(lanes) { category in
                        // The id sits on the padded lane, so scrolling to it keeps the panel's margin.
                        LaneColumn(state: state, category: category, items: state.lane(category, in: items))
                            .padding(.leading, category == lanes.first ? 20 : 16)
                            .id(category)
                    }
                }
                .padding(.trailing, 20)
                .padding(.vertical, 20)
            }
            .scrollIndicators(.automatic)
            .onChange(of: state.laneScrollRequest) {
                scroll(proxy, to: state.category ?? MailCategory.named.first)
            }
            // When a card opens the reader, the lanes get narrower: keep the card's lane in view.
            .onChange(of: state.inbox.selectedID) { _, key in
                guard let key, let item = hub.list[key] else { return }
                scroll(proxy, to: state.category(item))
            }
            .overlay {
                if items.isEmpty, !hub.isLoadingMailbox {
                    ContentUnavailableView("Inbox Zero", systemImage: "tray",
                                           description: Text("Nothing in the Inbox right now."))
                }
            }
        }
    }
}

private struct LaneColumn: View {
    let state: LanesState
    let category: MailCategory
    let items: [MergedConversation]

    var body: some View {
        let unread = items.filter(\.conversation.isUnread).count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconCard(symbol: category.symbol, color: category.color, size: 24)
                Text(category.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LaneTokens.primaryText)
                Text("\(items.count)")
                    .font(.system(size: 13))
                    .foregroundStyle(LaneTokens.tertiaryText)
                Spacer(minLength: 4)
                if unread > 0 {
                    Text("\(unread) new")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(category.color, in: Capsule())
                }
            }
            .frame(height: 28)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ScrollView(.vertical) {
                LazyVStack(spacing: 10) {
                    ForEach(items.prefix(LanesOverview.cardLimit)) { item in
                        LaneCard(state: state, item: item, category: category)
                    }
                    if items.count > LanesOverview.cardLimit {
                        Button { showAll() } label: {
                            Text("Show all \(items.count)").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OutlineButtonStyle(height: 32))
                    } else if items.isEmpty {
                        Text("Nothing here")
                            .font(.system(size: 12))
                            .foregroundStyle(LaneTokens.tertiaryText)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .overlay(RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous)
                                .strokeBorder(LaneTokens.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.never)
            .padding(-2)
        }
        .frame(width: LaneTokens.laneWidth)
    }

    private func showAll() {
        state.category = category
        state.listCategories = [category]
        state.choose(.allInboxes)
    }
}

/// A mail card: unread dot, sender, time, subject, two lines of preview and "Draft ready".
struct LaneCard: View {
    let state: LanesState
    let item: MergedConversation
    let category: MailCategory

    private var isSelected: Bool { state.inbox.selectedIDs.contains(item.key) }
    private var isUnread: Bool { item.conversation.isUnread }

    var body: some View {
        let message = item.latest
        Button { state.open(item.key) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isUnread {
                        Circle().fill(category.color).frame(width: 7, height: 7)
                    }
                    Text(message?.senderName.isEmpty == false ? message!.senderName : message?.senderEmail ?? "")
                        .font(.system(size: 14, weight: isUnread ? .semibold : .medium))
                        .foregroundStyle(LaneTokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if state.hub.isLoadingConversation(item.key) == false, state.inbox.isRemoving(item.key) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(LaneDate.short(item.conversation.latestDate))
                            .font(.system(size: 12))
                            .foregroundStyle(LaneTokens.tertiaryText)
                    }
                }
                Text(item.conversation.subject)
                    .font(.system(size: 13))
                    .foregroundStyle(LaneTokens.primaryText)
                    .lineLimit(1)
                Text(item.previewText)
                    .font(.system(size: 12))
                    .foregroundStyle(LaneTokens.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if state.hasClaudeDraft(item) {
                    DraftReadyTag().padding(.top, 4)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? LaneTokens.selectedCard : LaneTokens.panel,
                        in: RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous)
                .strokeBorder(isSelected ? LaneTokens.ink : LaneTokens.border, lineWidth: isSelected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu { LaneContextMenu(state: state, item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Archive, Trash, read and star from a card or row.
struct LaneContextMenu: View {
    let state: LanesState
    let item: MergedConversation

    var body: some View {
        let hub = state.hub
        Button(item.conversation.isUnread ? "Mark as Read" : "Mark as Unread") { state.inbox.toggleRead(item) }
            .disabled(!hub.canModifyLabels(item.key))
        Button(item.conversation.isStarred ? "Unflag" : "Flag") { state.inbox.toggleStar(item) }
            .disabled(!hub.canModifyLabels(item.key))
        Divider()
        Button("Archive") { state.inbox.remove(item.key, archiving: true) }
            .disabled(!hub.canArchive(item.key))
        Button("Move to Trash") { state.inbox.remove(item.key, archiving: false) }
            .disabled(!hub.canTrash(item.key))
    }
}
