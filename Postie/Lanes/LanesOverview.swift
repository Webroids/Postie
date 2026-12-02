import SwiftUI

/// One column per intent (Needs reply, Waiting on them, …), scrolling sideways. The sidebar's category
/// narrows every lane, so the lanes never repeat the sidebar.
struct LanesOverview: View {
    let state: LanesState
    /// Cards per lane before "Show all".
    static let cardLimit = 5

    private var hub: MailHub { state.hub }

    private func scroll(_ proxy: ScrollViewProxy, to intent: MailIntent?) {
        guard let intent else { return }
        // After the reader's slide-in has changed the width.
        Task {
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(intent, anchor: .leading) }
        }
    }

    var body: some View {
        let items = state.overviewItems
        let lanes = Dictionary(grouping: items, by: state.intent)
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(MailIntent.allCases) { intent in
                        // The id sits on the padded lane, so scrolling to it keeps the panel's margin.
                        LaneColumn(state: state, intent: intent, items: lanes[intent] ?? [])
                            .padding(.leading, intent == MailIntent.allCases.first ? 24 : 16)
                            .id(intent)
                    }
                }
                .padding(.trailing, 24)
                .padding(.top, 18)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.automatic)
            .onChange(of: state.laneScrollRequest) {
                scroll(proxy, to: MailIntent.allCases.first)
            }
            // When a card opens the reader, the lanes get narrower: keep the card's lane in view.
            .onChange(of: state.inbox.selectedID) { _, key in
                guard let key, let item = hub.list[key] else { return }
                scroll(proxy, to: state.intent(item))
            }
            .overlay {
                if items.isEmpty, !hub.isLoadingMailbox {
                    ContentUnavailableView("Inbox Zero", systemImage: "tray",
                                           description: Text(state.category == nil
                                               ? "Nothing in the Inbox right now."
                                               : "Nothing in \(state.category!.title) right now."))
                }
            }
        }
    }
}

private struct LaneColumn: View {
    let state: LanesState
    let intent: MailIntent
    let items: [MergedConversation]
    @State private var showsAll = false

    var body: some View {
        let unread = items.filter(\.conversation.isUnread).count
        let shown = showsAll ? items[...] : items.prefix(LanesOverview.cardLimit)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconCard(symbol: intent.symbol, color: intent.color, size: 24)
                Text(intent.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LaneTokens.primaryText)
                    .lineLimit(1)
                Text("\(items.count)")
                    .font(.system(size: 13))
                    .foregroundStyle(LaneTokens.tertiaryText)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if unread > 0 {
                    Text("\(unread) new")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(intent.color)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(intent.color.opacity(0.14), in: Capsule())
                }
            }
            .frame(height: 28)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ScrollView(.vertical) {
                LazyVStack(spacing: 8) {
                    ForEach(shown) { item in
                        LaneCard(state: state, item: item, category: state.category(item))
                    }
                    if items.count > LanesOverview.cardLimit {
                        Button { withAnimation(.easeOut(duration: 0.2)) { showsAll.toggle() } } label: {
                            Text(showsAll ? "Show fewer" : "Show all \(items.count)").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OutlineButtonStyle(height: 32))
                    } else if items.isEmpty {
                        Text(intent.emptyText)
                            .font(.system(size: 12))
                            .foregroundStyle(LaneTokens.tertiaryText)
                            .frame(maxWidth: .infinity, minHeight: 72)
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
}

/// A mail card: unread dot, sender, time, subject, two lines of preview and "Draft ready".
struct LaneCard: View {
    let state: LanesState
    let item: MergedConversation
    let category: MailCategory

    @State private var isHovering = false

    private var isSelected: Bool { state.inbox.selectedIDs.contains(item.key) }
    private var isUnread: Bool { item.conversation.isUnread }

    private var fill: Color {
        isSelected ? LaneTokens.selectedCard : isHovering ? LaneTokens.cardHover : LaneTokens.card
    }

    var body: some View {
        let message = item.latest
        Button { state.open(item.key) } label: {
            VStack(alignment: .leading, spacing: 0) {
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
                .padding(.bottom, 3)
                Text(item.conversation.subject)
                    .font(.system(size: 13, weight: isUnread ? .medium : .regular))
                    .foregroundStyle(LaneTokens.primaryText)
                    .lineLimit(1)
                    .padding(.bottom, 4)
                Text(item.previewText)
                    .font(.system(size: 12))
                    .lineSpacing(1.5)
                    .foregroundStyle(LaneTokens.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                // Lanes sort by intent, so the card names its category unless the sidebar already narrows to one.
                let showsCategory = state.showsLanes && state.category == nil && category != .other
                if showsCategory || state.hasClaudeDraft(item) {
                    HStack(spacing: 8) {
                        if showsCategory {
                            Label(category.title, systemImage: category.symbol)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(category.color)
                                .labelStyle(.titleAndIcon)
                        }
                        if state.hasClaudeDraft(item) { DraftReadyTag() }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous)
                .strokeBorder(isSelected ? LaneTokens.ink.opacity(0.9) : LaneTokens.cardBorder, lineWidth: isSelected ? 1.5 : 1))
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .contentShape(RoundedRectangle(cornerRadius: LaneTokens.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if isHovering { HoverArchiveButton(state: state, item: item, background: fill, coverWidth: 56).padding(.top, 8).padding(.trailing, 10) }
        }
        .onHover { isHovering = $0 }
        .prefetchOnHover(state.hub, item.key)
        .contextMenu { LaneContextMenu(state: state, item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

extension View {
    /// Downloads the conversation once the pointer has rested on it briefly, so the click opens it at once.
    func prefetchOnHover(_ hub: MailHub, _ key: ConversationKey) -> some View {
        modifier(PrefetchOnHover(hub: hub, key: key))
    }
}

private struct PrefetchOnHover: ViewModifier {
    let hub: MailHub
    let key: ConversationKey
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .onHover { isHovering = $0 }
            .task(id: isHovering) {
                guard isHovering else { return }
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                hub.prefetch(key)
            }
    }
}

/// Archives the mail in one click. Shown over the time while the pointer is on a card or row.
struct HoverArchiveButton: View {
    let state: LanesState
    let item: MergedConversation
    /// The card's or row's fill, so the button hides the time beneath it.
    let background: Color
    /// How wide a strip it blanks out, so a long time ("19 Nov") does not peek out beside it.
    var coverWidth: CGFloat = 26
    @State private var isHovering = false

    var body: some View {
        if state.hub.canArchive(item.key), !state.inbox.isRemoving(item.key) {
            Button { state.inbox.remove(item.key, archiving: true) } label: {
                Image(systemName: "archivebox")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovering ? LaneTokens.primaryText : LaneTokens.secondaryText)
                    .frame(width: 26, height: 24)
                    .background(isHovering ? LaneTokens.cardHover : background,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(LaneTokens.cardBorder))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .frame(width: coverWidth, alignment: .trailing)
            .background(background)
            .help("Archive")
            .accessibilityLabel("Archive")
            .transition(.opacity)
        }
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
