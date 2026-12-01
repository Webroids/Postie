import SwiftUI

/// Categories, filtered-out mail and accounts. Every row shows one number: its unread mail.
struct LanesSidebar: View {
    let state: LanesState

    private var hub: MailHub { state.hub }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    header("Categories")
                    row(title: String(localized: "All categories"), symbol: "tray", color: LaneTokens.primaryText,
                        count: state.unreadCount(nil), selected: isInboxShown && state.category == nil) {
                        state.choose(category: nil)
                    }
                    ForEach(MailCategory.named) { category in
                        categoryRow(category)
                    }
                    if state.count(.other) > 0 { categoryRow(.other) }

                    if MarketingFilter.isOn {
                        header("Filtered out").padding(.top, 18)
                        row(title: String(localized: "Marketing"), symbol: "eye.slash", color: LaneTokens.tertiaryText,
                            count: state.marketingCount, selected: hub.searchQuery == MarketingFilter.hiddenMailQuery,
                            faded: true, action: state.showMarketing)
                            .help("Marketing mail kept out of the Overview")
                    }

                    header("Accounts").padding(.top, 18)
                    ForEach(state.accountIDs, id: \.self) { id in
                        accountRow(id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 14)
            }
            .scrollIndicators(.never)

            footer
        }
        .frame(width: LaneTokens.sidebarWidth)
        .frame(maxHeight: .infinity)
        .lanePanel()
    }

    private var isInboxShown: Bool { hub.mailbox == .inbox && !hub.isSearchActive }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(LaneTokens.tertiaryText)
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func categoryRow(_ category: MailCategory) -> some View {
        row(title: category.title, symbol: category.symbol, color: category.color,
            count: state.unreadCount(category), selected: isInboxShown && state.category == category) {
            state.choose(category: category)
        }
    }

    private func row(title: String, symbol: String, color: Color, count: Int, selected: Bool,
                     faded: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconCard(symbol: symbol, color: color, size: 26, faded: faded)
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(faded ? LaneTokens.secondaryText : LaneTokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(faded ? LaneTokens.tertiaryText : selected ? LaneTokens.primaryText : LaneTokens.secondaryText)
                        .monospacedDigit()
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .frame(height: 38)
            .background {
                if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(LaneTokens.selectedRow) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0 ? "\(title), \(count) unread" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func accountRow(_ id: String) -> some View {
        let selected = state.accountID == id
        return Button {
            state.accountID = selected ? nil : id
        } label: {
            HStack(spacing: 10) {
                AccountBadge(letter: state.badge(for: id), primary: state.isPrimary(id), size: 20)
                Text(state.domain(for: id))
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(LaneTokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            .background {
                if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(LaneTokens.selectedRow) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(selected ? "Show mail from every account" : "Show only \(hub.email(for: id) ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        let sorted = state.visible.filter { $0.conversation.isUnread && state.category($0) != .other }.count
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11))
                .foregroundStyle(LaneTokens.secondaryText)
                .padding(.top, 2)
            Group {
                if let refreshed = hub.lastRefreshed {
                    Text("Labels sorted \(sorted) new mails · updated \(LaneDate.time(refreshed))")
                } else {
                    Text("Sorting mail by Gmail labels…")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(LaneTokens.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(LaneTokens.note, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(8)
    }
}
