import AppKit
import SwiftUI
import Testing
@testable import Postie

/// Renders views off-screen and attaches them to the test results, for checking layout without a visible screen.
/// Runs only when asked: `TEST_RUNNER_POSTIE_SNAPSHOTS=1 xcodebuild test -only-testing:PostieTests/DesignSnapshotTests`.
@Suite("Design snapshots", .enabled(if: ProcessInfo.processInfo.environment["POSTIE_SNAPSHOTS"] == "1"))
@MainActor
struct DesignSnapshotTests {
    func snapshot(_ view: some View, size: CGSize, named name: String, dark: Bool = false) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.3)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        Attachment.record(png, named: name + ".png")
    }

    func settings() -> ClaudeSettings {
        let settings = ClaudeSettings(defaults: UserDefaults(suiteName: "snap-\(UUID().uuidString)")!,
                                      keyStore: MemoryClaudeKeyStore(), checkHelper: { .installed })
        settings.isEnabled = true
        settings.connectEnabled = true
        settings.addExcludedLabel("Finance")
        return settings
    }

    @Test func claudeSettings() throws {
        let view = ClaudeSettingsView(accounts: AccountStore(vault: MemoryAccountVault()), settings: settings())
        try snapshot(view.padding(20), size: CGSize(width: 600, height: 1500), named: "claude-settings")
    }

    @Test func welcomeNote() throws {
        try snapshot(ClaudeWelcomeNote().padding(24), size: CGSize(width: 460, height: 140), named: "welcome-note")
    }

    @Test func chatBubbles() throws {
        let bubbles = VStack(spacing: 8) {
            ChatBubbleView(bubble: ChatBubble(id: "1", accountID: "a", threadID: "t", isMine: false,
                                              text: "Hast du am Donnerstag um 10 Zeit für einen Kaffee?", date: .now,
                                              subject: "Kaffee am Donnerstag?"))
            ChatBubbleView(bubble: ChatBubble(id: "2", accountID: "a", threadID: "t", isMine: true,
                                              text: "Ja, gerne! Bis Donnerstag.", date: .now))
            ChatBubbleView(bubble: ChatBubble(id: "3", accountID: "a", threadID: "t", isMine: false, text: "Calendar invitation",
                                              date: .now, subject: "Invitation: Architekten Meeting", isInvitation: true))
            HStack {
                Button("Bin dabei!") {}.buttonStyle(ChatChipStyle())
                Button("Lieber 11 Uhr?") {}.buttonStyle(ChatChipStyle())
            }
        }
        try snapshot(bubbles.padding(20), size: CGSize(width: 560, height: 330), named: "chat-light")
        try snapshot(bubbles.padding(20).background(Color(nsColor: .underPageBackgroundColor)),
                     size: CGSize(width: 560, height: 330), named: "chat-dark", dark: true)
    }
}
