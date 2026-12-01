import Foundation
import Testing

struct UpdaterTests {
    // Webroids fork: Sparkle stays off until the fork publishes its own signed appcast.
    @Test("The built app does not check for updates on its own")
    func automaticChecksDefault() {
        // Check the packaged configuration Sparkle reads, not a test fixture or live user defaults.
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == false)
    }
}
