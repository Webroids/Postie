#if DEBUG
import AppKit
import Foundation
import SwiftUI

/// Launch with -PostieDesignPreview to see the Lanes design with the Figma file's sample mail:
/// two local accounts, no credentials, no network, nothing saved.
@MainActor
final class DesignPreviewMail: GmailSyncReading, GmailMutating, GmailSearching {
    nonisolated static let webroids = "preview-webroids"
    nonisolated static let cpictures = "preview-cpictures"

    private var mail: [String: GmailConversation]
    private var version = 100
    private var changes: [(version: Int, id: String)] = []

    init(_ conversations: [GmailConversation]) {
        mail = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
    }

    static let labels: [GmailLabel] = [
        GmailLabel(id: "L_clients", name: "Kunden", type: "user"),
        GmailLabel(id: "L_projects", name: "Projekte", type: "user"),
        GmailLabel(id: "L_finance", name: "Rechnungen", type: "user"),
        GmailLabel(id: "L_calendar", name: "Termine", type: "user"),
        GmailLabel(id: "L_tools", name: "Webroids/Account", type: "user"),
        GmailLabel(id: "L_personal", name: "Privat", type: "user"),
        GmailLabel(id: "L_marketing", name: "Marketing", type: "user"),
    ]

    static func makeHub() async throws -> (MailHub, CategoryDirectory) {
        let cache = try await GmailCache.inMemory()
        let all = sample()
        var apis: [String: DesignPreviewMail] = [:]
        var stored: [StoredAccount] = []
        for (id, email, name) in [(webroids, "samuel@webroids.com", "Samuel Reutimann"), (cpictures, "samuel@c-pictures.ch", "Samuel Reutimann")] {
            let api = DesignPreviewMail(all.filter { $0.account == id }.map(\.conversation))
            apis[id] = api
            let session = try await cache.session(for: CachedGmailAccount(id: id, email: email))
            let inbox = try await api.mailbox(.inbox, pageToken: nil)
            try await session.applySync(GmailSyncBatch(snapshots: [.inbox: inbox], expectedHistoryID: nil, historyID: "100"))
            stored.append(StoredAccount(
                identity: GoogleIdentity(id: id, email: email, name: name),
                credentials: GoogleCredentials(refreshToken: "", accessToken: "", expiresAt: .distantFuture,
                                               scopes: Set(GoogleOAuthClient.requiredScopes)),
                addedAt: Date(timeIntervalSince1970: id == webroids ? 1_700_000_000 : 1_700_000_100)
            ))
        }
        let accounts = AccountStore(vault: MemoryAccountVault(stored))
        accounts.restore()
        let hub = MailHub(accounts: accounts, persistsMail: false, syncsInBackground: false, cache: cache) { apis[$0]! }
        await hub.prepare()
        await hub.reconcile()
        ClaudeDrafter.shared.showPreviewDrafts([
            draft(webroids, "lea", "Grüezi Frau Brunner, die überarbeitete Offerte schicke ich Ihnen bis Donnerstag. Das Training verschieben wir gerne in den Januar …", "Wants the revised offer by Friday"),
            draft(cpictures, "marco", "Hallo Marco, parkieren könnt ihr direkt beim Hintereingang. Bis Montag!", "Asks where to park"),
        ])
        let categories = CategoryDirectory { _ in labels }
        return (hub, categories)
    }

    private static func draft(_ account: String, _ thread: String, _ text: String, _ reason: String) -> ClaudeDraftRecord {
        ClaudeDraftRecord(accountID: account, threadID: thread, messageID: "m-" + thread, state: .ready, draftID: nil,
                          draftMessageID: nil, text: text, reason: reason, createdAt: .now)
    }

    // MARK: Sample mail (from the Figma file)

    private struct Sample { let account: String; let conversation: GmailConversation }

    private static func sample() -> [Sample] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(byAdding: DateComponents(day: -daysAgo, hour: hour, minute: minute), to: today)!
        }
        func make(_ id: String, _ account: String, _ name: String, _ email: String, _ subject: String, _ snippet: String,
                  _ date: Date, _ label: String?, unread: Bool = false, body: String? = nil, attachment: String? = nil) -> Sample {
            var labels: Set<String> = ["INBOX"]
            if let label { labels.insert(label) }
            if unread { labels.insert("UNREAD") }
            let files = attachment.map { [MailAttachment(messageID: "m-" + id, partID: "1", attachmentID: "a", filename: $0,
                                                         mimeType: "application/pdf", size: 240_000)] } ?? []
            let message = GmailMessage(id: "m-" + id, senderName: name, senderEmail: email, recipient: "samuel@webroids.com", cc: "",
                                       date: date, snippet: snippet, body: body ?? snippet, attachments: files, labelIDs: labels)
            return Sample(account: account, conversation: GmailConversation(id: id, subject: subject, messages: [message]))
        }
        let w = webroids, c = cpictures
        let leaBody = """
        Grüezi Herr Reutimann

        Vielen Dank für die erste Version der Offerte. Wir haben sie im Team besprochen und sind grundsätzlich sehr zufrieden.

        Könnten Sie uns die überarbeitete Offerte bis Freitag schicken? Zwei Punkte dazu:
        – Das CMS-Training würden wir gerne in den Januar verschieben.
        – Bitte die Mehrsprachigkeit (DE/FR) separat ausweisen.

        Freundliche Grüsse
        Lea Brunner
        Keller Metallbau AG
        """
        let leaHTML = "<div><p>Grüezi Herr Reutimann</p><p>Vielen Dank für die erste Version der Offerte. Wir haben sie im Team besprochen und sind grundsätzlich sehr zufrieden.</p><p>Könnten Sie uns die überarbeitete Offerte bis Freitag schicken?</p><p>Freundliche Grüsse<br>Lea Brunner</p>"
            + "<hr><p><b>Von:</b> Samuel Reutimann &lt;samuel@webroids.com&gt;<br><b>Gesendet:</b> Montag, 1. Dezember 2026 07:10<br><b>An:</b> Lea Brunner<br><b>Betreff:</b> Re: Offerte Website-Relaunch</p>"
            + "<p>Hallo Frau Brunner</p><p>Hier die erste Version der Offerte.</p><p>Liebe Grüsse<br>Samuel</p></div>"
        func earlier(_ id: String, _ name: String, _ email: String, _ date: Date, _ body: String) -> GmailMessage {
            GmailMessage(id: id, senderName: name, senderEmail: email, recipient: "", cc: "", date: date,
                         snippet: body, body: body, labelIDs: ["INBOX"])
        }
        var lea = make("lea", w, "Lea Brunner", "lea.brunner@keller-metallbau.ch", "Offerte Website-Relaunch", "Könnten Sie uns die überarbeitete Offerte bis Freitag schicken?", at(0, 8, 12), "L_clients", unread: true, body: leaBody, attachment: "Offerte_Relaunch_v1.pdf")
        var latest = lea.conversation.messages[0]
        latest.htmlBody = leaHTML
        lea = Sample(account: w, conversation: GmailConversation(id: "lea", subject: lea.conversation.subject, messages: [
            earlier("lea-1", "Lea Brunner", "lea.brunner@keller-metallbau.ch", at(40, 17, 13), "Hallo Samuel\n\nWir möchten unsere Website neu machen. Hätten Sie Zeit für ein Gespräch?"),
            earlier("lea-2", "Samuel Reutimann", "samuel@webroids.com", at(36, 17, 11), "Hallo Frau Brunner\n\nSehr gerne. Passt Donnerstag um 10 Uhr?\n\nAm 22.10.2026 um 17:13 schrieb Lea Brunner <lea.brunner@keller-metallbau.ch>:\n> Wir möchten unsere Website neu machen."),
            earlier("lea-3", "Lea Brunner", "lea.brunner@keller-metallbau.ch", at(36, 17, 15), "Hi Samuel, Donnerstag passt bestens."),
            earlier("lea-4", "Samuel Reutimann", "samuel@webroids.com", at(1, 7, 10), "Hallo Frau Brunner\n\nHier die erste Version der Offerte.\n\nLiebe Grüsse\nSamuel"),
            latest,
        ]))
        // Outlook style: a Latin-1 charset tag and hard-coded black text, as real Outlook mail has.
        var david = make("david", w, "David Schmid", "d.schmid@schmid-ag.ch", "Re: Wartungsvertrag", "Unterschrieben zurück, siehe Anhang.", at(3, 10, 0), "L_clients")
        var davidMessage = david.conversation.messages[0]
        davidMessage.htmlBody = "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=iso-8859-1\"></head><body>"
            + "<div style=\"font-family: Aptos, Arial; font-size: 12pt; color: rgb(0, 0, 0);\">Könntest du mir nochmals einen Link senden?</div>"
            + "<div style=\"font-size: 12pt; color: rgb(0, 0, 0);\"><br>Grüsse<br>David</div>"
            + "<div class=\"MsoNormal\" style=\"font-size: 11pt; color: black;\"><b>Schmid AG</b><br>Bahnhofstrasse 9</div>"
            + "<table style=\"background-color: rgb(15, 15, 15); border-radius: 22px;\"><tr><td style=\"padding: 20px; color: rgb(240, 240, 240);\">Dunkle Signatur bleibt dunkel</td></tr></table>"
            + "</body></html>"
        david = Sample(account: w, conversation: GmailConversation(id: "david", subject: david.conversation.subject, messages: [davidMessage]))
        return [
            lea,
            david,
            make("thomas", w, "Thomas Gerber", "thomas@gerber-holzbau.ch", "Feedback zur Startseite", "Zwei kleine Punkte zum Hero-Bereich: das Bild etwas heller und der Button …", at(1, 16, 2), "L_clients", unread: true),
            make("claudia", w, "Claudia Kunz", "claudia@kunz-physio.ch", "Texte für Über uns", "Anbei die finalen Texte als Word.", at(4, 9, 30), "L_clients"),
            make("jonas1", w, "Jonas Frey", "jonas@frey-design.ch", "Re: Angebot Hosting", "Passt so, bitte aufschalten.", at(5, 14, 0), "L_clients"),
            make("marco", c, "Marco Steiner", "marco@steiner-events.ch", "Shooting am 9. Dezember", "Passt für uns. Wo können wir parkieren?", at(0, 7, 55), "L_projects", unread: true),
            make("nina", c, "Nina Baumann", "nina@baumann.ch", "Fotos vom Event", "Hier der Link zu allen 240 Bildern.", at(2, 18, 0), "L_projects", unread: true),
            make("jonas2", w, "Jonas Frey", "jonas@frey-design.ch", "Re: Logo Varianten", "Variante B gefällt uns am besten, danke!", at(1, 11, 22), "L_projects"),
            make("elena", c, "Elena Rossi", "elena@rossi.ch", "Anfrage Imagefilm", "Wir planen einen kurzen Film für die Website und …", at(3, 15, 0), "L_projects"),
            make("anna", w, "Anna Widmer", "anna.widmer@treuhand-widmer.ch", "Rechnung 2026-114", "Könnten Sie die Adresse anpassen?", at(0, 7, 31), "L_finance", unread: true),
            make("meta", w, "Meta for Business", "noreply@business.meta.com", "Receipt for your payment", "CHF 240.00 charged to Visa ••42", at(0, 13, 44), "L_finance"),
            make("apple", w, "Apple", "no_reply@email.apple.com", "Your invoice", "iCloud+ 2 TB · CHF 9.90", at(1, 9, 40), "L_finance"),
            make("swisscom", c, "Swisscom", "rechnung@swisscom.ch", "Rechnung November", "CHF 89.00, fällig am 15.12.", at(5, 8, 0), "L_finance"),
            make("sabrina", c, "Sabrina Huber", "sabrina@huber.ch", "Einladung: Kickoff Q1", "Mo 12. Jan · 09:00–10:30", at(1, 14, 48), "L_calendar", unread: true),
            make("reto", w, "Reto Ammann", "reto@ammann.ch", "Mittagessen nächste Woche?", "Dienstag oder Mittwoch?", at(4, 12, 0), "L_calendar", unread: true),
            make("lukas", w, "Lukas Meier", "lukas@meier.ch", "Call Domain Transfer", "Fr 5. Dez · 14:00", at(2, 10, 0), "L_calendar"),
            make("studio", c, "Studio", "calendar@studio.ch", "Moved: Team Weekly", "Neu am Donnerstag, 10:00", at(3, 9, 0), "L_calendar"),
            make("cloudflare", w, "Cloudflare", "noreply@notify.cloudflare.com", "Access login code", "Your Cloudflare Access code is 349981.", at(0, 11, 15), "L_tools", unread: true),
            make("github", w, "GitHub", "notifications@github.com", "3 new pull request reviews", "Webroids/Postie: review requested.", at(0, 10, 40), "L_tools", unread: true),
            make("uptime", w, "UptimeRobot", "alert@uptimerobot.com", "Monthly uptime report", "99.98% uptime across 14 monitors.", at(0, 3, 10), "L_tools"),
            make("figma", w, "Figma", "no-reply@figma.com", "Samuel shared a file", "Postie · Lanes × Tiles", at(2, 16, 0), "L_tools"),
            make("mum", c, "Mami", "mami@bluewin.ch", "Weihnachten", "Kommt ihr am 24. zu uns?", at(2, 19, 0), "L_personal"),
            make("galaxus", w, "Galaxus", "news@galaxus.ch", "Black Friday Deals", "Bis zu 50% auf …", at(0, 6, 0), "L_marketing", unread: true),
        ]
    }

    // MARK: Gmail

    @MainActor func currentHistoryID() async throws -> String { String(version) }

    @MainActor func history(startHistoryID: String, pageToken: String?) async throws -> GmailHistoryPage {
        let since = Int(startHistoryID) ?? 0
        return GmailHistoryPage(history: changes.filter { $0.version > since }.map {
            GmailHistoryPage.Record(id: String($0.version), messages: [.init(id: "m-" + $0.id, threadId: $0.id)],
                                    messagesAdded: nil, messagesDeleted: nil, labelsAdded: nil, labelsRemoved: nil)
        }, nextPageToken: nil, historyId: String(version))
    }

    @MainActor func metadata(id: String) async throws -> GmailConversation? { mail[id] }

    @MainActor func conversation(id: String) async throws -> GmailConversation {
        guard let conversation = mail[id] else { throw GmailError.http(404) }
        return conversation
    }

    @MainActor func mailbox(_ mailbox: Mailbox, pageToken: String?) async throws -> GmailPage {
        let conversations = mail.values.filter { conversation in
            let labels = conversation.labelIDs
            switch mailbox {
            case .inbox: return labels.contains("INBOX") && !labels.contains("TRASH")
            case .archive: return !labels.contains("INBOX") && !labels.contains("TRASH")
            case .trash: return labels.contains("TRASH")
            default: return false
            }
        }.sorted { $0.latestDate > $1.latestDate }
        return GmailPage(conversations: conversations, nextPageToken: nil)
    }

    @MainActor func search(_ query: String, in folder: Mailbox?, pageToken: String?) async throws -> GmailPage {
        let source = folder == nil ? Array(mail.values) : try await mailbox(folder!, pageToken: nil).conversations
        let term = query.replacingOccurrences(of: "in:inbox category:promotions", with: "")
        let conversations = term.isEmpty
            ? source.filter { $0.labelIDs.contains("L_marketing") }
            : source.filter { $0.matches(term) }
        return GmailPage(conversations: conversations.sorted { $0.latestDate > $1.latestDate }, nextPageToken: nil)
    }

    @MainActor func unreadInboxCount() async throws -> Int { mail.values.filter { $0.isUnread && $0.labelIDs.contains("INBOX") }.count }

    @MainActor func archive(threadID: String) async throws {
        mail[threadID] = mail[threadID]?.setting("INBOX", to: false)
        record(threadID)
    }

    @MainActor func trash(threadID: String) async throws {
        mail[threadID] = mail[threadID]?.setting("INBOX", to: false).setting("TRASH", to: true)
        record(threadID)
    }

    @MainActor func untrash(threadID: String) async throws { try await setLabel("TRASH", on: false, threadID: threadID) }

    @MainActor func setLabel(_ label: String, on: Bool, threadID: String) async throws {
        mail[threadID] = mail[threadID]?.setting(label, to: on)
        record(threadID)
    }

    private func record(_ id: String) {
        version += 1
        changes.append((version, id))
    }
}

/// Root view for -PostieDesignPreview.
struct DesignPreviewRootView: View {
    static var screen: String? {
        let args = ProcessInfo.processInfo.arguments
        return args.firstIndex(of: "-PostieDesignScreen").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    @State private var loaded: (MailHub, CategoryDirectory)?
    @State private var error: String?

    var body: some View {
        Group {
            if let loaded {
                LanesRootView(hub: loaded.0, categories: loaded.1, previewScreen: Self.screen)
            } else if let error {
                ContentUnavailableView("Could Not Open Preview Mail", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView("Opening preview mail…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            NSApp.appearance = NSAppearance(named: ProcessInfo.processInfo.arguments.contains("-PostieDark") ? .darkAqua : .aqua)
            guard loaded == nil else { return }
            do { loaded = try await DesignPreviewMail.makeHub() }
            catch { self.error = error.localizedDescription }
        }
    }
}
#endif
