#if DEBUG
import Darwin
import Foundation

/// Launch a debug build with -PostieBenchmark to time the real mailbox: how long until the lanes have mail,
/// and how long each of the first conversations takes to open. Prints "BENCH" lines; marks nothing as read.
@MainActor
enum LanesBenchmark {
    private static var lastLayout = ContinuousClock.now
    private static let observer: Void = {
        NotificationCenter.default.addObserver(forName: .postieEmailLaidOut, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { lastLayout = .now }
        }
    }()

    static let isOn = ProcessInfo.processInfo.arguments.contains("-PostieBenchmark")
    /// Debug runs that open real mail on their own must not mark it read.
    static let opensMailItself = isOn || ProcessInfo.processInfo.arguments.contains("-PostieOpenThread")

    /// Seconds since the process started.
    static func uptime() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return Date().timeIntervalSince1970 - started
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func log(_ text: String) {
        print("BENCH " + text)
        fflush(stdout)
    }

    /// -PostieOpenThread <Gmail thread ID>: opens that conversation once it is listed, to check how a real mail looks.
    static func openRequestedThread(_ state: LanesState) async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-PostieOpenThread"), arguments.indices.contains(index + 1) else { return }
        let id = arguments[index + 1]
        for _ in 0..<600 {
            if let item = state.hub.conversations.first(where: { $0.key.threadID == id }) {
                state.choose(.allInboxes)
                state.open(item.key)
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    static func run(_ state: LanesState) async {
        let hub = state.hub
        _ = observer
        while hub.conversations.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        log(String(format: "first-mail %.2fs (%d conversations)", uptime(), hub.conversations.count))
        while hub.isLoadingMailbox { try? await Task.sleep(for: .milliseconds(10)) }
        log(String(format: "mailbox-loaded %.2fs (%d conversations)", uptime(), hub.conversations.count))
        try? await Task.sleep(for: .seconds(3))

        let count = Int(ProcessInfo.processInfo.environment["POSTIE_BENCH_COUNT"] ?? "") ?? 12
        // Lane order: what someone sees first in the Overview.
        let items = MailCategory.allCases.flatMap { state.lane($0, in: state.visible).prefix(3) }.prefix(count)
        var times: [Double] = []
        var shown: [Double] = []
        for (index, item) in items.enumerated() {
            let start = ContinuousClock.now
            lastLayout = start
            state.open(item.key)
            var timedOut = false
            while hub.openConversation(for: item.key)?.messages.allSatisfy(\.bodyLoaded) != true {
                if ContinuousClock.now - start > .seconds(15) { timedOut = true; break }
                try? await Task.sleep(for: .milliseconds(5))
            }
            let seconds = Double((ContinuousClock.now - start).components.attoseconds) / 1e18
                + Double((ContinuousClock.now - start).components.seconds)
            times.append(seconds)
            // Then until the web view has laid the newest message out.
            while lastLayout <= start, ContinuousClock.now - start < .seconds(5) { try? await Task.sleep(for: .milliseconds(5)) }
            let visible = lastLayout > start ? Self.seconds(lastLayout - start) : -1
            shown.append(visible)
            log(String(format: "open #%02d data %4.0f ms, visible %4.0f ms %@ messages=%d", index + 1, seconds * 1000, visible * 1000,
                       timedOut ? "TIMEOUT" : "", item.conversation.messages.count))
            try? await Task.sleep(for: .milliseconds(600))
        }
        let sorted = times.sorted()
        if !sorted.isEmpty {
            log(String(format: "open median %.0f ms, max %.0f ms", sorted[sorted.count / 2] * 1000, sorted.last! * 1000))
            let visible = shown.filter { $0 >= 0 }.sorted()
            if !visible.isEmpty {
                log(String(format: "visible median %.0f ms, max %.0f ms", visible[visible.count / 2] * 1000, visible.last! * 1000))
            }
        }
        state.closeSlot()
        for tab in [LaneTab.allInboxes, .overview, .allInboxes, .overview] {
            let start = ContinuousClock.now
            state.choose(tab)
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(400))
            _ = start
        }
        log("done")
    }
}
extension Notification.Name {
    static let postieEmailLaidOut = Notification.Name("PostieEmailLaidOut")
}
#endif
