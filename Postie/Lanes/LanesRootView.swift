import AppKit
import SwiftUI

/// Whether the main window uses the Lanes design or Postie's classic three columns.
enum LanesLayout {
    static let key = "usesLanesLayout"
}

/// The main window in the "Lanes × Tiles" design: top bar on a grey surface, the sidebar panel,
/// and the main panel with lanes or a list and a reader or composer sliding in from the right.
/// Mail behaviour comes from `InboxModel` and `MailHub`, exactly as in `GmailInboxView`.
struct LanesRootView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var screensAwake = true
    @State private var model: InboxModel
    @State private var state: LanesState
    @FocusState private var searchIsFocused: Bool

    /// Debug design preview: which screen to show on launch (reader, list, composer).
    private let previewScreen: String?

    init(hub: MailHub, categories: CategoryDirectory? = nil, previewScreen: String? = nil) {
        self.previewScreen = previewScreen
        #if DEBUG
        // The benchmark opens real mail; it must never mark any of it as read.
        let model = LanesBenchmark.opensMailItself ? InboxModel(hub: hub, autoReadDelay: { throw CancellationError() }) : InboxModel(hub: hub)
        #else
        let model = InboxModel(hub: hub)
        #endif
        // Lanes opens no conversation by itself; the reader slides in only on a click.
        model.select(nil)
        _model = State(initialValue: model)
        _state = State(initialValue: LanesState(inbox: model, categories: categories ?? CategoryDirectory(hub: hub)))
    }

    private var hub: MailHub { model.hub }
    private var readerIsActive: Bool { scenePhase == .active && appearsActive && screensAwake }

    private struct MailboxRequest: Hashable {
        let mailbox: Mailbox
        let accounts: [String]
    }

    private struct SelectionRequest: Hashable {
        let id: ConversationKey?
        let mailboxVersion: Int
        let retry: Int
        let readerIsActive: Bool
    }

    var body: some View {
        let actions = model.mailActions
        VStack(spacing: 0) {
            LanesTopBar(state: state, searchIsFocused: $searchIsFocused)
            HStack(alignment: .top, spacing: LaneTokens.gap) {
                LanesSidebar(state: state)
                LanesMainPanel(state: state)
            }
            .padding([.horizontal, .bottom], LaneTokens.gap)
        }
        .background(LaneTokens.surface)
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        // An (invisible) toolbar makes the title bar as tall as a unified toolbar, so the traffic lights
        // sit centred on the top bar instead of in its top corner.
        .toolbar { ToolbarSpacer(.flexible) }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle(LaneTitle.window(state))
        .focusedSceneValue(\.mailActions, actions)
        .environment(\.composeHandler, ComposeHandler { draft in state.composer = draft })
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        // New, Reply and Forward open in the reader slot; the pop-out button still gives the separate window.
        .onChange(of: model.composer) { _, draft in
            guard let draft else { return }
            state.composer = draft
            model.composer = nil
        }
        .task { EmailWebViewPool.shared.warmUp() }
        .task(id: MailboxRequest(mailbox: hub.mailbox, accounts: hub.sessions.map(\.id))) {
            await hub.refresh()
        }
        .task(id: hub.sessions.map(\.id)) {
            await state.categories.load(accountIDs: hub.sessions.map(\.id))
            showPreviewScreen()
            #if DEBUG
            if LanesBenchmark.isOn { await LanesBenchmark.run(state) }
            await LanesBenchmark.openRequestedThread(state)
            #endif
        }
        .task(id: model.searchRequest) {
            guard model.applySearch() else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await hub.performSearch()
        }
        .onChange(of: readerIsActive, initial: true) { model.setReaderActive(readerIsActive) }
        .onDisappear { model.setReaderActive(false) }
        .onReceive(NotificationCenter.default.publisher(for: MarketingFilter.didChange)) { _ in model.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            screensAwake = false
            model.setReaderActive(false)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            screensAwake = true
        }
        .task(id: SelectionRequest(id: model.selectedID, mailboxVersion: hub.mailboxVersion,
                                   retry: model.selectionRetry, readerIsActive: readerIsActive)) {
            guard !Task.isCancelled else { return }
            model.setReaderActive(readerIsActive)
            await model.openSelection()
        }
        .onChange(of: model.conversationKeys, initial: true) { model.reconcileSelection() }
        .overlay(alignment: .bottom) {
            MailStatusTray(removal: model.removalNotice,
                           dismissRemoval: model.dismissRemovalNotice,
                           queuedNoticeID: hub.queuedMessageNoticeID,
                           showOutbox: { state.chooseOther(.outbox); hub.dismissQueuedMessageNotice() },
                           dismissQueued: hub.dismissQueuedMessageNotice)
                .padding(.bottom, 24)
        }
        .alert("Could not open the draft", isPresented: Binding(get: { model.draftError != nil }, set: { if !$0 { model.draftError = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.draftError ?? "")
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: state.slot.isOpen)
    }
}

extension LaneSlot {
    var isOpen: Bool { self != .none }
}

enum LaneTitle {
    @MainActor static func window(_ state: LanesState) -> String {
        if state.showsLanes, let category = state.category { return category.title }
        return state.hub.mailbox == .inbox ? state.tab.title : state.hub.mailbox.title
    }
}

/// Lets views deep in the window (the Claude draft card) open a draft in the reader slot instead of a window.
struct ComposeHandler {
    let open: (ComposeDraft) -> Void
}

extension EnvironmentValues {
    @Entry var composeHandler: ComposeHandler?
}

/// The big white panel: header, then lanes or list, and the slot on the right.
struct LanesMainPanel: View {
    let state: LanesState

    var body: some View {
        VStack(spacing: 0) {
            LanesPanelHeader(state: state)
            Rectangle().fill(LaneTokens.border).frame(height: 1)
            HStack(spacing: 0) {
                Group {
                    if state.showsLanes {
                        LanesOverview(state: state)
                    } else {
                        LanesListView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if state.slot.isOpen {
                    LanesSlotView(state: state)
                        .frame(width: LaneTokens.readerWidth)
                        .frame(maxHeight: .infinity)
                        .background(LaneTokens.panel)
                        .overlay(alignment: .leading) { Rectangle().fill(LaneTokens.border).frame(width: 1) }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lanePanel()
    }
}

/// Title, a grey stats line and the Lanes | List switch.
struct LanesPanelHeader: View {
    let state: LanesState

    private var hub: MailHub { state.hub }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(LaneTokens.primaryText)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(LaneTokens.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            if hub.isLoadingMailbox {
                ProgressView().controlSize(.small)
            }
            if hub.mailbox == .inbox, !hub.isSearchActive {
                LayoutSwitch(showsLanes: state.tab == .overview) { lanes in
                    state.choose(lanes ? .overview : .allInboxes)
                }
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                if state.tab == .allInboxes, state.accountIDs.count > 1 {
                    AccountSwitcher(state: state)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                }
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 64)
    }

    private var title: String {
        if hub.isSearchActive {
            return hub.searchQuery == MarketingFilter.hiddenMailQuery ? String(localized: "Marketing") : String(localized: "Search")
        }
        return LaneTitle.window(state)
    }

    private var subtitle: String {
        if hub.isSearchActive {
            return hub.searchQuery == MarketingFilter.hiddenMailQuery
                ? String(localized: "Kept out of the Overview by the marketing filter")
                : String(localized: "\(hub.conversations.count) results for “\(hub.searchQuery)”")
        }
        if case .composer = state.slot, state.showsLanes {
            return String(localized: "Writing a new message")
        }
        if state.showsLanes, case .reader = state.slot, let key = state.inbox.selectedID, let item = hub.list[key] {
            return state.category(item).title + " · " + item.conversation.subject
        }
        let items = state.showsLanes ? state.overviewItems : state.visible
        let unread = items.filter(\.conversation.isUnread).count
        switch hub.mailbox {
        case .inbox:
            if state.tab == .allInboxes {
                var parts = [String(localized: "\(items.count) mails"), String(localized: "\(unread) unread")]
                if state.accountIDs.count > 1 { parts.append(String(localized: "\(state.accountIDs.count) accounts")) }
                return parts.joined(separator: "  ·  ")
            }
            let needReply = items.filter(state.needsReply).count
            var parts = [String(localized: "\(unread) unread"), String(localized: "\(needReply) need a reply")]
            if MarketingFilter.isOn, state.marketingCount > 0 {
                parts.append(String(localized: "\(state.marketingCount) marketing filtered"))
            }
            return parts.joined(separator: "  ·  ")
        default:
            return String(localized: "\(items.count) conversations")
        }
    }
}

/// Round account badges next to each other. The selected account has a black ring; tapping it again shows all.
struct AccountSwitcher: View {
    let state: LanesState

    var body: some View {
        HStack(spacing: 6) {
            ForEach(state.accountIDs, id: \.self) { id in
                let selected = state.accountID == nil || state.accountID == id
                Button {
                    state.accountID = state.accountID == id ? nil : id
                } label: {
                    AccountBadge(letter: state.badge(for: id), primary: state.isPrimary(id), size: 26,
                                 ringed: state.accountID == id || state.accountID == nil, faded: !selected)
                }
                .buttonStyle(.plain)
                .help(state.hub.email(for: id) ?? "")
                .accessibilityLabel(state.hub.email(for: id) ?? "")
                .accessibilityAddTraits(state.accountID == id ? .isSelected : [])
            }
        }
    }
}

/// Settings > General: the Lanes design or the classic three columns (which also has the Chat view).
struct LanesLayoutSetting: View {
    @AppStorage(LanesLayout.key) private var usesLanes = true

    var body: some View {
        Toggle(isOn: $usesLanes) {
            Text("Overview with category lanes")
            Text("Off shows the classic folders, list and reader, including the Chat view")
        }
    }
}

private extension LanesRootView {
    func showPreviewScreen() {
        guard let previewScreen else { return }
        let first = hub.conversations.first { $0.key.threadID == "lea" }
        switch previewScreen {
        case "reader":
            state.choose(category: .clients)
            if let first { state.open(first.key) }
        case "outlook":
            state.choose(category: .clients)
            if let david = hub.conversations.first(where: { $0.key.threadID == "david" }) { state.open(david.key) }
        case "chat":
            state.choose(category: .clients)
            if let first {
                state.chatThreads.insert(first.key)
                state.open(first.key)
            }
        case "list":
            state.choose(.allInboxes)
        case "composer":
            state.choose(category: .clients)
            state.composer = ComposeDraft(recipient: "Thomas Gerber <thomas@gerber-holzbau.ch>",
                                          subject: "Startseite v2", accountID: hub.sessions.first?.id)
        default: break
        }
    }
}
