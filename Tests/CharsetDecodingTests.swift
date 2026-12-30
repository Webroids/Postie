import Foundation
import Testing
@testable import Postie

@Suite("Charset decoding")
struct CharsetDecodingTests {
    private let text = "Könntest du mir nochmals einen Link senden? Grüsse"

    @Test func utf8BytesLabelledLatin1() {
        // Gmail serves Outlook's iso-8859-1 parts as UTF-8 while the header still says iso-8859-1.
        #expect(GmailText.decode(Data(text.utf8), charset: "iso-8859-1") == text)
        #expect(GmailText.decode(Data(text.utf8), charset: "windows-1252") == text)
    }

    @Test func genuineLatin1() {
        let data = text.data(using: .isoLatin1)!
        #expect(GmailText.decode(data, charset: "iso-8859-1") == text)
    }

    @Test func invalidUTF8FallsBackInsteadOfDisappearing() {
        let data = text.data(using: .windowsCP1252)!
        #expect(GmailText.decode(data, charset: "utf-8") == text)
    }

    @Test func otherIANACharsets() {
        let data = "Prix: 10 €".data(using: .isoLatin2) ?? Data()
        #expect(GmailText.decode("Grüsse".data(using: .isoLatin1)!, charset: "iso-8859-15") == "Grüsse")
        #expect(GmailText.decode(Data("plain".utf8), charset: "x-unknown-charset") == nil)
        _ = data
    }
}
