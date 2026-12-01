import SwiftUI

/// The small white card with a coloured SF Symbol, used for categories everywhere.
struct IconCard: View {
    let symbol: String
    var color: Color = LaneTokens.primaryText
    var size: CGFloat = 28
    var faded = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        let tint = faded ? LaneTokens.tertiaryText : color
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background {
                // Light: white card with a hairline, as in the Figma file. Dark: a soft tint of the
                // category colour, because a bordered dark tile on a dark panel reads as noise.
                if colorScheme == .dark {
                    shape.fill(tint.opacity(faded ? 0.10 : 0.16))
                } else {
                    shape.fill(LaneTokens.panel)
                        .overlay(shape.strokeBorder(LaneTokens.border))
                        .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
                }
            }
            .accessibilityHidden(true)
    }
}

/// Icon card plus category name, as in list rows and the reader.
struct CategoryChip: View {
    let category: MailCategory
    var bordered = false

    var body: some View {
        HStack(spacing: 6) {
            IconCard(symbol: category.symbol, color: category.color, size: 18)
            Text(category.title)
                .font(.system(size: 12))
                .foregroundStyle(bordered ? LaneTokens.primaryText : LaneTokens.secondaryText)
        }
        .padding(.horizontal, bordered ? 6 : 0)
        .padding(.vertical, bordered ? 3 : 0)
        .overlay {
            if bordered { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LaneTokens.border) }
        }
    }
}

/// The round W / C account badge. The first account is black, others grey.
struct AccountBadge: View {
    let letter: String
    var primary = true
    var size: CGFloat = 20
    var ringed = false
    var faded = false

    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(primary ? LaneTokens.onInk : Color.white)
            .frame(width: size, height: size)
            .background(primary ? LaneTokens.ink : Color(hex: 0x8E8E93), in: Circle())
            .padding(ringed ? 3 : 0)
            .overlay { if ringed { Circle().strokeBorder(LaneTokens.ink, lineWidth: 2) } }
            .opacity(faded ? 0.45 : 1)
            .accessibilityHidden(true)
    }
}

/// Grey initials avatar for list rows and the reader.
struct InitialsAvatar: View {
    let name: String
    var size: CGFloat = 32
    var dark = false

    private var initials: String {
        let parts = name.split(whereSeparator: { $0 == " " || $0 == "." }).prefix(2)
        let letters = parts.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(dark ? LaneTokens.onInk : LaneTokens.secondaryText)
            .frame(width: size, height: size)
            .background(dark ? LaneTokens.ink : LaneTokens.track, in: Circle())
            .accessibilityHidden(true)
    }
}

/// "✦ Draft ready" as on cards and rows.
struct DraftReadyTag: View {
    var outlined = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
            Text("Draft ready").font(.system(size: 11, weight: outlined ? .medium : .regular))
        }
        .foregroundStyle(LaneTokens.primaryText)
        .padding(.horizontal, outlined ? 7 : 0)
        .padding(.vertical, outlined ? 3 : 0)
        .overlay { if outlined { Capsule().strokeBorder(LaneTokens.ink, lineWidth: 1) } }
        .accessibilityLabel("Claude draft ready")
    }
}

/// A 32 pt square bordered icon button (reader toolbar, composer header).
struct SquareIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var action: (() -> Void)?

    var body: some View {
        Button { action?() } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(LaneTokens.primaryText)
                .frame(width: 32, height: 32)
                .background(LaneTokens.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LaneTokens.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .opacity(action == nil ? 0.4 : 1)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

/// Black capsule-ish button ("New", "Send").
struct InkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(LaneTokens.onInk)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(LaneTokens.ink.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// White button with a light border ("Show all", "Show the 7", filter chips).
struct OutlineButtonStyle: ButtonStyle {
    var selected = false
    var height: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(selected ? LaneTokens.onInk : LaneTokens.primaryText)
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(selected ? LaneTokens.ink : LaneTokens.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? Color.clear : LaneTokens.cardBorder))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

/// The Lanes | List segmented control in the panel header.
struct LayoutSwitch: View {
    let showsLanes: Bool
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment("Lanes", symbol: "rectangle.split.3x1", selected: showsLanes) { choose(true) }
            segment("List", symbol: "list.bullet", selected: !showsLanes) { choose(false) }
        }
        .padding(3)
        .background(LaneTokens.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func segment(_ title: LocalizedStringKey, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? LaneTokens.primaryText : LaneTokens.secondaryText)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(LaneTokens.segment)
                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Short date like the design: 08:12 today, Mon this week, 12 Jan before.
enum LaneDate {
    static func short(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func time(_ date: Date) -> String { date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
}

extension MergedConversation {
    /// The newest message that is not a draft, else the newest one.
    var latest: GmailMessage? {
        conversation.messages.last { !$0.labelIDs.contains("DRAFT") } ?? conversation.messages.last
    }

    var previewText: String {
        (latest?.snippet ?? "").replacingOccurrences(of: "\n", with: " ")
    }
}
