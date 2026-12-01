import AppKit
import SwiftUI

/// Colours and sizes of the "Lanes × Tiles" design. Light values come from the Figma file;
/// dark values are derived so the same hierarchy (grey surface, lighter panels, crisp borders) holds.
enum LaneTokens {
    /// The window surface the top bar sits on.
    static let surface = Color(light: 0xF5F5F5, dark: 0x0F0F10)
    /// Panels: sidebar, main panel, reader.
    static let panel = Color(light: 0xFFFFFF, dark: 0x18181A)
    /// Mail cards and other raised tiles inside a panel. In dark mode a step lighter than the panel.
    static let card = Color(light: 0xFFFFFF, dark: 0x1F1F22)
    /// Hovered card.
    static let cardHover = Color(light: 0xFAFAFA, dark: 0x252528)
    static let border = Color(light: 0xE6E6E6, dark: 0x28282B)
    /// Card outlines: quieter than panel borders in dark mode, where the fill already lifts the card.
    static let cardBorder = Color(light: 0xE8E8E8, dark: 0x2A2A2D)
    /// Pill tab track and other quiet fills.
    static let track = Color(light: 0xEFEFEF, dark: 0x222225)
    /// The selected segment inside a track: white in light mode, a lifted grey in dark mode.
    static let segment = Color(light: 0xFFFFFF, dark: 0x38383C)
    /// Selected sidebar row.
    static let selectedRow = Color(light: 0xEDEDED, dark: 0x26262A)
    /// Selected card fill.
    static let selectedCard = Color(light: 0xF3F3F3, dark: 0x29292D)
    /// Grey boxes: Claude note, summary, sidebar footer card.
    static let note = Color(light: 0xF5F5F5, dark: 0x1F1F22)
    /// Black accents (New, Send, selected ring); white in dark mode.
    static let ink = Color(light: 0x111111, dark: 0xF2F2F2)
    /// Text on `ink`.
    static let onInk = Color(light: 0xFFFFFF, dark: 0x111111)
    static let primaryText = Color(light: 0x1A1A1A, dark: 0xECECEE)
    static let secondaryText = Color(light: 0x808080, dark: 0x9E9EA3)
    static let tertiaryText = Color(light: 0xA8A8A8, dark: 0x707075)

    static let panelRadius: CGFloat = 16
    static let cardRadius: CGFloat = 12
    static let gap: CGFloat = 16
    static let sidebarWidth: CGFloat = 232
    static let laneWidth: CGFloat = 262
    static let readerWidth: CGFloat = 580
}

nonisolated extension Color {
    /// A colour that follows the window's appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }

    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

nonisolated extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// A white rounded panel with the design's 1 pt border.
struct LanePanel: ViewModifier {
    var radius: CGFloat = LaneTokens.panelRadius

    func body(content: Content) -> some View {
        content
            .background(LaneTokens.panel, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(LaneTokens.border))
    }
}

extension View {
    func lanePanel(radius: CGFloat = LaneTokens.panelRadius) -> some View { modifier(LanePanel(radius: radius)) }
}
