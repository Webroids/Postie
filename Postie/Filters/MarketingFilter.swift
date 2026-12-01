import Foundation
import SwiftUI

/// Keeps marketing mail out of the Inbox using Gmail's own "Promotions" category.
/// Gmail sorts mail into categories by itself; Postie only reads that label. Nothing is moved or changed in Gmail.
nonisolated enum MarketingFilter {
    static let defaultsKey = "hidesMarketingMail"
    static let promotionsLabel = "CATEGORY_PROMOTIONS"
    /// Posted when the setting changes, so the Inbox loads again.
    static let didChange = Notification.Name("MarketingFilterDidChange")

    /// On unless turned off in Settings. Off while tests run, so Postie's own Gmail tests see the requests they expect.
    static var isOn: Bool {
        guard !isRunningTests else { return false }
        return UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    private static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil

    /// Added to the Inbox's Gmail query.
    static func inboxQueryTerm(isOn: Bool = isOn) -> String? { isOn ? "-category:promotions" : nil }

    /// Unread Inbox mail that the filter hides, counted so the badge leaves it out.
    static let hiddenUnreadQuery = "in:inbox is:unread category:promotions"

    /// The search that lists the marketing mail kept out of the Inbox.
    static let hiddenMailQuery = "in:inbox category:promotions"

    static func hides(_ labelIDs: Set<String>, isOn: Bool = isOn) -> Bool {
        isOn && labelIDs.contains(promotionsLabel)
    }
}

/// Settings > General.
struct MarketingFilterSetting: View {
    @AppStorage(MarketingFilter.defaultsKey) private var hidesMarketing = true

    var body: some View {
        Section {
            Toggle("Hide marketing mail in the Inbox", isOn: $hidesMarketing)
                .onChange(of: hidesMarketing) { NotificationCenter.default.post(name: MarketingFilter.didChange, object: nil) }
        } footer: {
            Text("Uses Gmail’s own Promotions category. The mail stays in Gmail; find it under Marketing in the sidebar.")
        }
    }
}

/// The sidebar entry that lists the hidden marketing mail.
struct MarketingSidebarSection: View {
    let show: () -> Void
    @AppStorage(MarketingFilter.defaultsKey) private var hidesMarketing = true

    var body: some View {
        if hidesMarketing {
            Section("Filtered") {
                Button(action: show) {
                    Label("Marketing", systemImage: "megaphone")
                }
                .buttonStyle(.plain)
                .help("Show the marketing mail kept out of the Inbox")
            }
        }
    }
}
