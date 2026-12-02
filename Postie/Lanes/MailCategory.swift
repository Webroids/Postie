import Foundation
import Observation
import SwiftUI

/// The lanes of the Overview. Mail gets its category from its Gmail labels (for example "Kunden" → Clients),
/// so sorting happens in Gmail (filters, Claude, by hand) and Postie only reads it.
nonisolated enum MailCategory: String, CaseIterable, Identifiable, Sendable {
    case clients, projects, finance, calendar, tools, personal
    /// Inbox mail without a category label.
    case other

    var id: Self { self }

    /// The six named categories, in sidebar order.
    static let named: [MailCategory] = [.clients, .projects, .finance, .calendar, .tools, .personal]

    var title: String {
        switch self {
        case .clients: String(localized: "Clients", comment: "Mail category")
        case .projects: String(localized: "Projects", comment: "Mail category")
        case .finance: String(localized: "Finance", comment: "Mail category")
        case .calendar: String(localized: "Calendar", comment: "Mail category")
        case .tools: String(localized: "Tools", comment: "Mail category")
        case .personal: String(localized: "Personal", comment: "Mail category")
        case .other: String(localized: "Other", comment: "Mail category for mail without a category label")
        }
    }

    var symbol: String {
        switch self {
        case .clients: "person.2"
        case .projects: "folder"
        case .finance: "creditcard"
        case .calendar: "calendar"
        case .tools: "wrench.and.screwdriver"
        case .personal: "heart"
        case .other: "tray"
        }
    }

    var color: Color {
        switch self {
        case .clients: Color(hex: 0x0A84FF)
        case .projects: Color(hex: 0xBF5AF2)
        case .finance: Color(hex: 0x30D158)
        case .calendar: Color(hex: 0xFF9F0A)
        case .tools: Color(hex: 0x32ADE6)
        case .personal: Color(hex: 0xFF375F)
        case .other: Color(hex: 0x8E8E93)
        }
    }

    /// Gmail label names (lowercased) that put mail in this category. The last part of a nested
    /// label counts too, so "Webroids/Account" is Tools.
    var labelNames: Set<String> {
        switch self {
        case .clients: ["clients", "client", "kunden", "kunde"]
        case .projects: ["projects", "project", "projekte", "projekt"]
        case .finance: ["finance", "finanzen", "rechnungen", "rechnung", "invoices", "buchhaltung"]
        case .calendar: ["calendar", "kalender", "termine", "termin", "meetings"]
        case .tools: ["tools", "tool", "account", "accounts", "notifications"]
        case .personal: ["personal", "privat", "persönlich"]
        case .other: []
        }
    }
}

/// Where one conversation goes.
nonisolated enum CategoryPlacement: Equatable, Sendable {
    case category(MailCategory)
    /// Kept out of the Overview while the marketing filter is on.
    case marketing

    var category: MailCategory? {
        if case .category(let category) = self { category } else { nil }
    }
}

nonisolated enum CategoryRules {
    static let marketingNames: Set<String> = ["marketing", "newsletter", "newsletters", "werbung"]

    /// The placement a label name stands for, if any.
    static func placement(forLabelNamed name: String) -> CategoryPlacement? {
        let full = name.lowercased()
        let last = full.split(separator: "/").last.map(String.init) ?? full
        if marketingNames.contains(full) || marketingNames.contains(last) { return .marketing }
        for category in MailCategory.named where category.labelNames.contains(full) || category.labelNames.contains(last) {
            return .category(category)
        }
        return nil
    }

    /// Category labels win over marketing ones, so a client's newsletter stays with the client.
    static func placement(labelIDs: Set<String>, table: [String: CategoryPlacement]) -> CategoryPlacement {
        let found = labelIDs.compactMap { table[$0] }
        for category in MailCategory.named where found.contains(.category(category)) { return .category(category) }
        if found.contains(.marketing) || labelIDs.contains(MarketingFilter.promotionsLabel) { return .marketing }
        return .category(.other)
    }
}

/// Knows, per account, which Gmail label IDs mean which category. Loaded once per account and on refresh.
@MainActor
@Observable
final class CategoryDirectory {
    /// accountID → labelID → placement.
    private(set) var tables: [String: [String: CategoryPlacement]] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private let loadLabels: (String) async throws -> [GmailLabel]

    init(loadLabels: @escaping (String) async throws -> [GmailLabel]) {
        self.loadLabels = loadLabels
    }

    convenience init(hub: MailHub) {
        let accounts = hub.accounts
        self.init { id in
            try await GmailLabelDirectory(accessToken: { try await accounts.accessToken(for: id) }).labels()
        }
    }

    func load(accountIDs: [String], force: Bool = false) async {
        for id in accountIDs where force || (tables[id] == nil && !loading.contains(id)) {
            loading.insert(id)
            defer { loading.remove(id) }
            guard let labels = try? await loadLabels(id) else { continue }
            var table: [String: CategoryPlacement] = [:]
            for label in labels where label.isUserLabel {
                if let placement = CategoryRules.placement(forLabelNamed: label.name) { table[label.id] = placement }
            }
            tables[id] = table
        }
    }

    func placement(of item: MergedConversation) -> CategoryPlacement {
        CategoryRules.placement(labelIDs: item.conversation.labelIDs, table: tables[item.key.accountID] ?? [:])
    }
}

/// The Overview's lanes: what a conversation asks of the user, not what it is about.
/// The sidebar already sorts by category, so the lanes sort by what to do next.
nonisolated enum MailIntent: String, CaseIterable, Identifiable, Sendable {
    case needsReply, waiting, meetings, receipts, info

    var id: Self { self }

    var title: String {
        switch self {
        case .needsReply: String(localized: "Needs reply", comment: "Overview lane")
        case .waiting: String(localized: "Waiting on them", comment: "Overview lane: the user wrote last")
        case .meetings: String(localized: "Meetings", comment: "Overview lane")
        case .receipts: String(localized: "Receipts & bills", comment: "Overview lane")
        case .info: String(localized: "FYI", comment: "Overview lane: mail to read, nothing to do")
        }
    }

    var symbol: String {
        switch self {
        case .needsReply: "arrowshape.turn.up.left"
        case .waiting: "hourglass"
        case .meetings: "calendar"
        case .receipts: "doc.text"
        case .info: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .needsReply: Color(hex: 0xFF9F0A)
        case .waiting: Color(hex: 0x0A84FF)
        case .meetings: Color(hex: 0xBF5AF2)
        case .receipts: Color(hex: 0x30D158)
        case .info: Color(hex: 0x8E8E93)
        }
    }

    var emptyText: String {
        switch self {
        case .needsReply: String(localized: "All answered", comment: "Empty Overview lane")
        default: String(localized: "Nothing here", comment: "Empty Overview lane")
        }
    }
}
