import SwiftUI

/// Mail shows conversations; Chat groups the Inbox by person, like a messenger.
enum InboxViewMode: String, CaseIterable, Identifiable {
    case mail, chat
    static let key = "inboxViewMode"
    var id: Self { self }
    var title: LocalizedStringKey { self == .mail ? "Mail" : "Chat" }
}

/// One of the inbox's two right-hand columns. In Chat mode, and only for the Inbox, the chat views take its place.
struct InboxColumn<Mail: View>: View {
    enum Kind { case list, detail }

    let model: InboxModel
    let kind: Kind
    @ViewBuilder let mail: () -> Mail
    @AppStorage(InboxViewMode.key) private var mode = InboxViewMode.mail

    private var hub: MailHub { model.hub }
    static func isChatShown(mode: InboxViewMode, hub: MailHub) -> Bool {
        mode == .chat && hub.mailbox == .inbox && !hub.isSearchActive
    }

    var body: some View {
        if Self.isChatShown(mode: mode, hub: hub) {
            switch kind {
            case .list: ChatPeopleListView(inbox: model)
            case .detail: ChatConversationView(inbox: model)
            }
        } else {
            mail()
        }
    }
}

/// The Mail | Chat switch in the toolbar, shown for the Inbox.
struct InboxViewModeToolbar: ToolbarContent {
    let hub: MailHub
    @AppStorage(InboxViewMode.key) private var mode = InboxViewMode.mail

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if hub.mailbox == .inbox {
                Picker("View", selection: $mode) {
                    ForEach(InboxViewMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Mail shows conversations; Chat groups the Inbox by person")
            }
        }
    }
}

/// Settings > General row.
struct InboxViewModeSetting: View {
    @AppStorage(InboxViewMode.key) private var mode = InboxViewMode.mail

    var body: some View {
        Picker(selection: $mode) {
            ForEach(InboxViewMode.allCases) { Text($0.title).tag($0) }
        } label: {
            Text("Inbox view")
            Text("Chat groups mail by person, like a messenger")
        }
        .pickerStyle(.segmented)
    }
}
