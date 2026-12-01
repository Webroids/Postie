import Foundation

/// Turns an email's plain text into what a chat bubble shows: only what the sender wrote in this message,
/// without the quoted history below it or the signature.
nonisolated enum QuoteStripper {
    static func strip(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var kept: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if startsQuotedHistory(trimmed, next: Array(lines[(index + 1)...].prefix(4))) || isSignatureStart(line) { break }
            if !trimmed.hasPrefix(">") { kept.append(line) }
            index += 1
        }
        while let last = kept.last, isClosingNoise(last) { kept.removeLast() }
        return dropSignatureBlocks(collapseBlankLines(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Most signatures have no "-- " line. They are the last paragraphs, full of phone numbers, addresses and links;
    /// those go, as long as something else is left.
    static func dropSignatureBlocks(_ text: String) -> String {
        var paragraphs = text.components(separatedBy: "\n\n")
        while paragraphs.count > 1, let last = paragraphs.last, looksLikeContactBlock(last) {
            paragraphs.removeLast()
        }
        return paragraphs.joined(separator: "\n\n")
    }

    private static let contactPatterns = [
        #"\+?\d[\d\s()/.-]{6,}\d"#,           // phone
        #"[\w.+-]+@[\w-]+\.[\w.]+"#,             // email
        #"(https?://|www\.)\S+"#,                  // link
        #"(?i)(strasse|straße|str\.|street|road|weg|gasse|platz)\s*\d"#,  // street
        #"^\s*(CH-|D-|A-)?\d{4,5}\s+\p{L}"#        // postcode and town
    ]

    static func looksLikeContactBlock(_ paragraph: String) -> Bool {
        let lines = paragraph.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return false }
        let contactLines = lines.filter { line in
            contactPatterns.contains { line.range(of: $0, options: .regularExpression) != nil }
        }
        // Mostly short lines, and at least two that are contact details.
        let shortLines = lines.filter { $0.count <= 60 }.count
        return contactLines.count >= 2 && shortLines * 4 >= lines.count * 3
    }

    /// The header that introduces a reply's quoted original, in the forms Gmail, Apple Mail and Outlook write.
    static func startsQuotedHistory(_ line: String, next: [String]) -> Bool {
        let lower = line.lowercased()
        // "On Mon, 1 Dec 2026 at 10:00, Sam <sam@example.com> wrote:" — Gmail sometimes wraps it over two lines.
        if lower.hasPrefix("on ") {
            if lower.hasSuffix("wrote:") { return true }
            if let following = next.first?.trimmingCharacters(in: .whitespaces).lowercased(), following.hasSuffix("wrote:"), !line.isEmpty { return true }
        }
        // "Am 01.12.2026 um 10:00 schrieb Sam <sam@example.com>:"
        if lower.hasPrefix("am "), lower.contains("schrieb"), lower.hasSuffix(":") { return true }
        // "Le 1 déc. 2026 à 10:00, Sam a écrit :" / "Il giorno … ha scritto:"
        if lower.hasSuffix("a écrit :") || lower.hasSuffix("a écrit:") || lower.hasSuffix("ha scritto:") { return true }
        if lower.hasPrefix("-----original message-----") || lower.hasPrefix("-----ursprüngliche nachricht-----") { return true }
        if line.hasPrefix("________________________________") { return true }
        // Outlook's header block: "From: …" with "Sent:"/"Date:" right below it.
        if lower.hasPrefix("from:") || lower.hasPrefix("von:") {
            let headers = next.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            return headers.contains { $0.hasPrefix("sent:") || $0.hasPrefix("date:") || $0.hasPrefix("gesendet:") || $0.hasPrefix("datum:") }
        }
        return false
    }

    /// "-- " on its own line is the standard signature delimiter.
    static func isSignatureStart(_ line: String) -> Bool {
        line == "-- " || line == "--"
    }

    /// Lines mail apps add at the end of a message.
    private static let closingNoise = [
        "sent from my iphone", "sent from my ipad", "sent from my mac", "von meinem iphone gesendet", "von meinem ipad gesendet",
        "gesendet von meinem iphone", "get outlook for ios", "get outlook for android", "sent from outlook", "sent from mail for windows"
    ]

    private static func isClosingNoise(_ line: String) -> Bool {
        let lower = line.trimmingCharacters(in: .whitespaces).lowercased()
        return lower.isEmpty || closingNoise.contains { lower.hasPrefix($0) }
    }

    private static func collapseBlankLines(_ lines: [String]) -> String {
        var result: [String] = []
        for line in lines {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { continue }
            result.append(blank ? "" : line.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
        }
        return result.joined(separator: "\n")
    }
}
