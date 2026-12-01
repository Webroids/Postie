import AppKit
import SwiftUI

/// The top bar on the grey surface: app icon, pill tabs, search, New and the avatar.
/// The window's traffic lights sit to its left.
struct LanesTopBar: View {
    @Bindable var state: LanesState
    @FocusState.Binding var searchIsFocused: Bool
    @Environment(\.openSettings) private var openSettings

    private var hub: MailHub { state.hub }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "paperplane")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LaneTokens.onInk)
                .frame(width: 30, height: 30)
                .background(LaneTokens.ink, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            tabs

            Spacer(minLength: 12)

            searchField

            Button { state.inbox.newMessage() } label: {
                Label("New", systemImage: "square.and.pencil")
            }
            .buttonStyle(InkButtonStyle())
            .disabled(!state.inbox.canCompose)
            .help("New message (⌘N)")

            Menu {
                ForEach(hub.sessions) { Text($0.email) }
                Divider()
                Button("Settings…") { openSettings() }
            } label: {
                InitialsAvatar(name: hub.sessions.first?.identity.name ?? hub.sessions.first?.email ?? "", size: 30)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Accounts")
        }
        .padding(.leading, 84)
        .padding(.trailing, LaneTokens.gap + 4)
        // Centred on the traffic lights of the unified title bar (26 pt from the top).
        .frame(height: 52)
        .padding(.bottom, 6)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(LaneTab.allCases) { tab in
                tabButton(tab)
            }
            Menu {
                ForEach([Mailbox.outbox, .junk, .trash]) { mailbox in
                    Button {
                        state.chooseOther(mailbox)
                    } label: {
                        Label(mailbox.title + badgeText(mailbox), systemImage: mailbox.symbol)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOtherFolder ? LaneTokens.primaryText : LaneTokens.secondaryText)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Outbox, Junk and Trash")
        }
        .padding(3)
        .background(LaneTokens.track, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var isOtherFolder: Bool { [.outbox, .junk, .trash].contains(hub.mailbox) }

    private func badgeText(_ mailbox: Mailbox) -> String {
        let count = hub.sidebarBadges[mailbox] ?? 0
        return count > 0 ? "  \(count)" : ""
    }

    private func isSelected(_ tab: LaneTab) -> Bool {
        !isOtherFolder && state.tab == tab
    }

    private func count(for tab: LaneTab) -> Int? {
        switch tab {
        case .allInboxes: hub.unreadInboxCount
        case .drafts: hub.sidebarBadges[.drafts]
        default: nil
        }
    }

    private func tabButton(_ tab: LaneTab) -> some View {
        let selected = isSelected(tab)
        return Button { state.choose(tab) } label: {
            HStack(spacing: 6) {
                Text(tab.title)
                    .font(.system(size: 14, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? LaneTokens.primaryText : LaneTokens.secondaryText)
                if let count = count(for: tab), count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12))
                        .foregroundStyle(LaneTokens.secondaryText)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(LaneTokens.segment)
                        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(LaneTokens.secondaryText)
            TextField("Search all mail", text: Bindable(state.inbox).searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searchIsFocused)
                .onSubmit { searchIsFocused = false }
                .onExitCommand { state.inbox.searchText = ""; searchIsFocused = false }
            if state.inbox.searchText.isEmpty {
                Text("⌘K")
                    .font(.system(size: 12))
                    .foregroundStyle(LaneTokens.tertiaryText)
            } else {
                Button { state.inbox.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(LaneTokens.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 260, height: 36)
        .background(LaneTokens.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(searchIsFocused ? LaneTokens.ink.opacity(0.4) : Color.clear))
        .background {
            Button("Search") { searchIsFocused = true }
                .keyboardShortcut("k", modifiers: .command)
                .hidden()
        }
    }
}
