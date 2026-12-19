// HubLink — how the Widget Hub and the widgets talk to each other, built into every widget and the Hub.
//
// The Hub sends a command (a setting's key and its new value, or an action) to one widget or to
// all of them; the widget applies it live and saves it as it would from its own menu. Whenever a
// widget's settings change, by any route, it tells the Hub, so the Hub's window always matches.
// Messages go through macOS's distributed notifications and never leave the Mac.

import AppKit

enum HubLink {
    static let command = Notification.Name("local.widgethub.command")     // Hub → widget(s)
    static let changed = Notification.Name("local.widgethub.changed")     // widget → Hub
    static let all = "all"

    /// In a widget: receive the commands meant for it, and report its settings changes to the Hub.
    @MainActor
    static func listen(_ handle: @escaping @MainActor (_ key: String, _ value: String) -> Void) {
        let me = Bundle.main.bundleIdentifier ?? ""
        DistributedNotificationCenter.default().addObserver(forName: command, object: nil, queue: .main) { n in
            guard let target = n.object as? String, target == me || target == all,
                  let key = n.userInfo?["key"] as? String else { return }
            let value = n.userInfo?["value"] as? String ?? ""
            MainActor.assumeIsolated { handle(key, value) }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { Announcer.shared.schedule(me) }
        }
        Announcer.shared.schedule(me)                  // "I'm running"
    }

    /// In the Hub: send a command to one widget (by bundle ID) or to all of them.
    static func send(_ key: String, _ value: String = "", to target: String) {
        // Delivered straight away, even to background apps (the widgets are never "active").
        DistributedNotificationCenter.default().postNotificationName(
            command, object: target, userInfo: ["key": key, "value": value], deliverImmediately: true)
    }

    /// Settings saves come in bursts (a drag saves the position many times): report once they settle.
    @MainActor
    private final class Announcer {
        static let shared = Announcer()
        private var work: DispatchWorkItem?

        func schedule(_ me: String) {
            work?.cancel()
            let w = DispatchWorkItem {
                DistributedNotificationCenter.default().postNotificationName(
                    HubLink.changed, object: me, userInfo: nil, deliverImmediately: true)
            }
            work = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
        }
    }
}
