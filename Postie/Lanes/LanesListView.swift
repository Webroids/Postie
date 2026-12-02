import SwiftUI

/// All mail of the current folder in one list, grouped by day, with quick filters and Claude's note on top.
struct LanesListView: View {
    @Bindable var state: LanesState

    private var hub: MailHub { state.hub }
    private var isInbox: Bool { hub.mailbox == .inbox && !hub.isSearchActive }

    var body: some View {
        let items = state.listed
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    VStack(alignment: .leading, spacing: 12) {
                        filterBar
                        if isInbox, !state.slot.isOpen { ClaudeInboxNote(state: state) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)

                    ForEach(groups(items), id: \.title) { group in
                        Section {
                            ForEach(group.items) { item in
                                LaneListRow(state: state, item: item, compact: state.slot.isOpen)
                                    .id(item.key)
                                    .onAppear { state.inbox.conversationAppeared(item.key) }
                                Rectangle().fill(LaneTokens.border).frame(height: 1).padding(.leading, 20)
                            }
                        } header: {
                            HStack(spacing: 8) {
                                Text(group.title).font(.system(size: 12, weight: .medium)).foregroundStyle(LaneTokens.primaryText)
                                Text("\(group.items.count)").font(.system(size: 12)).foregroundStyle(LaneTokens.tertiaryText)
                                Spacer()
                            }
                            .padding(.horizontal, 20)
                            .frame(height: 34)
                            .background(LaneTokens.surface)
                            .overlay(alignment: .bottom) { Rectangle().fill(LaneTokens.border).frame(height: 1) }
                        }
                    }
                    if hub.isLoadingMore {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                    }
                }
            }
            .overlay {
                if items.isEmpty, !hub.isLoadingMailbox {
                    ContentUnavailableView(hub.isSearchActive ? "No Results" : "No Mail",
                                           systemImage: hub.isSearchActive ? "magnifyingglass" : "tray",
                                           description: Text(state.filters.isEmpty && state.listCategories.isEmpty
                                                             ? "" : "Try fewer filters."))
                }
            }
            .onChange(of: state.inbox.selectedID) { _, key in
                if let key { withAnimation { proxy.scrollTo(key) } }
            }
        }
        .background(LaneTokens.panel)
    }

    // MARK: Filters

    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(ListFilter.allCases) { filter in
                    chip(selected: state.filters.contains(filter)) {
                        Text(filter.title)
                    } action: {
                        if state.filters.contains(filter) { state.filters.remove(filter) } else { state.filters.insert(filter) }
                    }
                }
                if isInbox {
                    Rectangle().fill(LaneTokens.border).frame(width: 1, height: 20).padding(.horizontal, 2)
                    ForEach(MailCategory.named) { category in
                        let selected = state.listCategories.contains(category)
                        chip(selected: selected) {
                            HStack(spacing: 6) {
                                IconCard(symbol: category.symbol, color: category.color, size: 18)
                                Text(category.title)
                            }
                        } action: {
                            if selected { state.listCategories.remove(category) } else { state.listCategories.insert(category) }
                            state.category = state.listCategories.count == 1 ? state.listCategories.first : nil
                        }
                    }
                }
            }
            .padding(1)
        }
        .scrollIndicators(.never)
    }

    private func chip<Label: View>(selected: Bool, @ViewBuilder label: () -> Label, action: @escaping () -> Void) -> some View {
        Button(action: action) { label() }
            .buttonStyle(ChipStyle(selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Groups

    struct DayGroup {
        let title: String
        let items: [MergedConversation]
    }

    private func groups(_ items: [MergedConversation]) -> [DayGroup] {
        let calendar = Calendar.current
        var result: [DayGroup] = []
        var current: (title: String, items: [MergedConversation])?
        for item in items {
            let title = Self.dayTitle(item.conversation.latestDate, calendar: calendar)
            if current?.title == title { current?.items.append(item) }
            else {
                if let current { result.append(DayGroup(title: current.title, items: current.items)) }
                current = (title, [item])
            }
        }
        if let current { result.append(DayGroup(title: current.title, items: current.items)) }
        return result
    }

    static func dayTitle(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return String(localized: "Today") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day,
           days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.wide).year())
    }
}

/// Filter chip: white with a border, black when on.
struct ChipStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(selected ? LaneTokens.onInk : LaneTokens.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(selected ? LaneTokens.ink : LaneTokens.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? .clear : LaneTokens.border))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

/// "Since yesterday: …" with a button that shows the mail needing a reply.
struct ClaudeInboxNote: View {
    let state: LanesState

    var body: some View {
        let calendar = Calendar.current
        let since = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: .now)) ?? .now
        let recent = state.visible.filter { $0.conversation.latestDate >= since }
        let needReply = state.visible.filter(state.needsReply)
        let drafts = state.visible.filter(state.hasClaudeDraft)
        let names = drafts.prefix(3).compactMap { $0.latest?.senderName.split(separator: " ").first.map(String.init) }
        HStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 12)).foregroundStyle(LaneTokens.primaryText)
            Text(summary(recent: recent.count, needReply: needReply.count, drafts: drafts.count, names: names))
                .font(.system(size: 13))
                .foregroundStyle(LaneTokens.primaryText)
                .lineLimit(2)
            Spacer(minLength: 8)
            if !needReply.isEmpty {
                Button("Show the \(needReply.count)") {
                    state.filters = [.needsReply]
                }
                .buttonStyle(OutlineButtonStyle(height: 28))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(LaneTokens.note, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func summary(recent: Int, needReply: Int, drafts: Int, names: [String]) -> String {
        var text = String(localized: "Since yesterday: \(recent) new. \(needReply) need a reply")
        if drafts > 0 {
            text += String(localized: ", \(drafts) drafts are ready")
            if !names.isEmpty { text += " (" + names.joined(separator: ", ") + ")" }
        }
        text += "."
        if MarketingFilter.isOn, state.marketingCount > 0 {
            text += " " + String(localized: "\(state.marketingCount) marketing mails were filtered out.")
        }
        return text
    }
}

/// One mail in the list: dot, avatar, sender, category, subject — preview, draft tag, account, time.
struct LaneListRow: View {
    let state: LanesState
    let item: MergedConversation
    var compact = false
    @State private var isHovering = false

    private var hub: MailHub { state.hub }
    private var isSelected: Bool { state.inbox.selectedIDs.contains(item.key) }

    var body: some View {
        let message = item.latest
        let category = state.category(item)
        let isUnread = item.conversation.isUnread
        let showsRecipient = hub.mailbox == .sent || hub.mailbox == .outbox || hub.mailbox == .drafts
        let name = showsRecipient ? (message?.recipient ?? "") : (message?.senderName.isEmpty == false ? message!.senderName : message?.senderEmail ?? "")
        Button { state.open(item.key) } label: {
            HStack(spacing: 12) {
                Circle().fill(isUnread ? category.color : .clear).frame(width: 7, height: 7)
                InitialsAvatar(name: name, size: 32)
                Text(name)
                    .font(.system(size: 14, weight: isUnread ? .semibold : .medium))
                    .foregroundStyle(LaneTokens.primaryText)
                    .lineLimit(1)
                    .frame(width: compact ? 120 : 150, alignment: .leading)
                if !compact {
                    CategoryChip(category: category).frame(width: 110, alignment: .leading)
                }
                (Text(item.conversation.subject).foregroundStyle(LaneTokens.primaryText)
                 + Text("  —  " + item.previewText).foregroundStyle(LaneTokens.secondaryText))
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if state.hasClaudeDraft(item) { DraftReadyTag(outlined: true) }
                if state.accountIDs.count > 1 {
                    AccountBadge(letter: state.badge(for: item.key.accountID), primary: state.isPrimary(item.key.accountID), size: 20)
                        .help(hub.email(for: item.key.accountID) ?? "")
                }
                if state.inbox.isRemoving(item.key) {
                    ProgressView().controlSize(.mini).frame(width: 46)
                } else {
                    Text(Calendar.current.isDateInToday(item.conversation.latestDate) || Calendar.current.isDateInYesterday(item.conversation.latestDate)
                         ? LaneDate.time(item.conversation.latestDate) : LaneDate.short(item.conversation.latestDate))
                        .font(.system(size: 12))
                        .foregroundStyle(LaneTokens.tertiaryText)
                        .monospacedDigit()
                        .frame(width: 46, alignment: .trailing)
                }
            }
            .padding(.horizontal, 20)
            .frame(height: 52)
            .background(isSelected ? LaneTokens.selectedCard : LaneTokens.panel)
            .overlay(alignment: .leading) {
                if isSelected { Rectangle().fill(LaneTokens.ink).frame(width: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if isHovering {
                HoverArchiveButton(state: state, item: item, background: isSelected ? LaneTokens.selectedCard : LaneTokens.panel,
                                   coverWidth: 46)
                    .padding(.trailing, 20)
            }
        }
        .onHover { isHovering = $0 }
        .prefetchOnHover(hub, item.key)
        .contextMenu { LaneContextMenu(state: state, item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}
