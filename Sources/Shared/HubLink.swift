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
        TrashWatch.start()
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

// MARK: - Quit when the app is moved to the Trash

/// Every widget, the engine and the settings app watch the Glass Widgets app they live in. The
/// moment it's moved to the Trash or deleted, they all quit and their login items are removed, so
/// nothing is left running from an app that's gone. Moving the app anywhere else (say, from
/// Downloads to Applications) is fine and changes nothing.
@MainActor
enum TrashWatch {
    static let uninstalled = Notification.Name("local.widgethub.uninstalled")
    static let labels = ["local.widgetengine", "local.quotewidget", "local.netwidget",
                         "local.clockwidget", "local.skywidget", "local.syswidget"]

    private static var source: DispatchSourceFileSystemObject?
    private static var timer: Timer?
    private static var fd: Int32 = -1

    /// The outer Glass Widgets.app: a widget lives at <app>/Contents/Helpers/<widget>.app.
    private static var appURL: URL {
        let me = Bundle.main.bundleURL
        let parent = me.deletingLastPathComponent()
        return parent.lastPathComponent == "Helpers" ? parent.deletingLastPathComponent().deletingLastPathComponent() : me
    }

    /// Where the app was when this process started; agents pointing inside it belong to this copy.
    private static var originalPath = ""
    private static var inode: ino_t = 0
    private static var device: dev_t = 0

    static func start() {
        guard source == nil, timer == nil else { return }
        originalPath = appURL.path
        var st = stat()
        if stat(originalPath, &st) == 0 { inode = st.st_ino; device = st.st_dev }
        // Another part of the app noticed first: check our own copy too. Only quit if it's ours that
        // went; during an update the old copy is removed just as the new one starts, and the new one
        // must stay.
        DistributedNotificationCenter.default().addObserver(forName: uninstalled, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { check() }
        }
        // Moving the app to the Trash renames its folder: the file system tells us straight away.
        fd = open(appURL.path, O_EVTONLY)
        if fd >= 0 {
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.rename, .delete, .revoke], queue: .main)
            s.setEventHandler { MainActor.assumeIsolated { check() } }
            s.resume()
            source = s
        }
        // A slow check as well, in case an event is missed (or the app is deleted some other way).
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { check() } }
    }

    /// Our copy is still in place: the folder we started from is still at the path it's known by,
    /// and not in a Trash. Moved anywhere else (say, from Downloads to Applications) is fine. A
    /// deleted or replaced folder can still report its old path, so its identity is checked too.
    private static func intact() -> Bool {
        var path = originalPath
        if fd >= 0 {
            var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &buf) != -1 { path = String(cString: buf) }
        }
        if path.contains("/.Trash/") || path.contains("/.Trashes/") { return false }
        var st = stat()
        guard stat(path, &st) == 0 else { return false }                            // gone
        return st.st_ino == inode && st.st_dev == device                              // same folder
    }

    /// A new Glass Widgets is where ours was: this is an update, not an uninstall.
    private static func replaced() -> Bool {
        Bundle(path: originalPath)?.bundleIdentifier == "local.widgethub"
            && FileManager.default.fileExists(atPath: originalPath + "/Contents/Info.plist")
    }

    private static var pending = false


    private static func check() {
        guard !done, !pending, !intact() else { return }
        // Give an update a moment to put the new copy in place before deciding.
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                pending = false
                if intact() { return }
                if replaced() { relaunch() } else { uninstall() }
            }
        }
    }

    /// Updated: carry on from the new copy, keeping every login item and launch agent as it is.
    private static func relaunch() {
        done = true
        let me = Bundle.main.bundleURL
        let isHelper = me.deletingLastPathComponent().lastPathComponent == "Helpers"
        let newURL = isHelper
            ? URL(fileURLWithPath: originalPath).appendingPathComponent("Contents/Helpers/\(me.lastPathComponent)")
            : URL(fileURLWithPath: originalPath)
        // Started by launchd: an unsuccessful exit makes it start the job again, from the new copy.
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == Bundle.main.bundleIdentifier {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(75) }
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = !isHelper
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: newURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { exit(0) }
        }
    }

    private static var done = false

    private static func uninstall() {
        guard !done else { return }
        done = true
        // Tell everything else to quit, then stop launchd from starting any of it again.
        DistributedNotificationCenter.default().postNotificationName(uninstalled, object: nil, userInfo: nil, deliverImmediately: true)
        // The settings app's fallback launch agents for this copy go too.
        let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        for label in labels {
            let f = agents.appendingPathComponent("\(label).plist")
            if let args = NSDictionary(contentsOf: f)?["ProgramArguments"] as? [String],
               args.first?.hasPrefix(originalPath + "/") == true {
                try? FileManager.default.removeItem(at: f)
            }
        }
        let mine = Bundle.main.bundleIdentifier ?? ""
        for label in labels where label != mine {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["bootout", "gui/\(getuid())/\(label)"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        }
        quit()
    }

    private static func quit() {
        done = true
        // A normal exit: launchd's KeepAlive only restarts a widget that crashed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }
}

