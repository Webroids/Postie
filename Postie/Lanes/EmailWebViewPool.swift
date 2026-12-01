import WebKit

/// Keeps one email web view ready: configured, privacy rules installed and its WebKit process already
/// running, so opening a message does not wait for WebKit to start. Every message still gets its own
/// view and its own private data store; a view is never reused for a second email.
@MainActor
final class EmailWebViewPool {
    static let shared = EmailWebViewPool()

    private var spare: EmailWebView?
    private var isPreparing = false

    /// A ready view if there is one, else a new one. Another is prepared in the background.
    func take() -> EmailWebView {
        let view = spare ?? Self.makeView()
        spare = nil
        refill(after: .milliseconds(400))
        return view
    }

    /// A view that paints no background of its own, so the message sits on the reader's colour.
    private static func makeView() -> EmailWebView {
        let view = EmailWebView(frame: .zero, configuration: EmailHTMLPolicy.configuration())
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        return view
    }

    /// Starts WebKit early, for example when the window opens.
    func warmUp() { refill(after: .zero) }

    private func refill(after delay: Duration) {
        guard spare == nil, !isPreparing else { return }
        isPreparing = true
        Task { @MainActor in
            defer { isPreparing = false }
            // Let the message that is opening now render first.
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard spare == nil, let rules = try? await EmailHTMLPolicy.rules() else { return }
            let view = Self.makeView()
            view.configuration.userContentController.add(rules)
            // An empty document starts the web content process; the real email replaces it.
            view.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: nil)
            spare = view
        }
    }
}
