// Startup — makes sure the widgets actually start, whatever state macOS left their login items in.
//
// macOS remembers which copy of the app registered each login item. If that copy was moved,
// deleted, or was a temporary "translocated" copy (an app opened straight from Downloads runs from
// a hidden random folder), the login item stays "enabled" but can never launch, and the widget sits
// at "Starting…" forever. Two things fix that:
//
//  • Relocator: opened from anywhere but Applications, the app offers to move itself there and
//    re-registers its login items from the new place.
//  • Watchdog: a few seconds after the app opens (or a widget is switched on), anything that should
//    be running but isn't, or is running from another copy of the app, is re-registered from this
//    copy; if it still hasn't started, it's launched directly.

import AppKit
import ServiceManagement

// MARK: - Which processes belong to which login item

struct Helper {
    let id: String          // bundle ID = launch agent label
    let exe: String         // Contents/Helpers/<exe>.app

    var service: SMAppService { SMAppService.agent(plistName: "\(id).plist") }
    var url: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(exe).app") }
    var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }

    static let engine = Helper(id: Catalog.engine, exe: "WidgetEngine")
    static var widgets: [Helper] { Catalog.widgets.map { Helper(id: $0.id, exe: $0.app) } }
    static var all: [Helper] { [engine] + widgets }

    /// Running, but from some other copy of the app (an old download, a build folder, the Trash).
    var runningElsewhere: Bool {
        let mine = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/"
        return running.contains { app in
            guard let u = app.bundleURL?.resolvingSymlinksInPath().path else { return false }
            return !u.hasPrefix(mine)
        }
    }
}

// MARK: - Watchdog

@MainActor
enum Watchdog {
    private static var pending: DispatchWorkItem?

    /// Checks again shortly; repeated calls within the wait collapse into one check.
    static func schedule(_ hub: Hub, after seconds: Double = 3) {
        pending?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { check(hub) } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// What should be running: the engine whenever any Widget Pack widget is on, and each
    /// standalone widget whose login item is on, or that is running from another copy of the app
    /// (its login item then belongs to that copy, so this one doesn't see it as on).
    private static func wanted(_ hub: Hub) -> [Helper] {
        var list: [Helper] = []
        let packOn = Catalog.pack.contains { hub.enabled.contains($0.id) }
        if packOn || Login.isOn(Catalog.engine) || Helper.engine.runningElsewhere { list.append(.engine) }
        for h in Helper.widgets where Login.isOn(h.id) || Login.wanted(h.id) || h.runningElsewhere { list.append(h) }
        return list
    }

    /// First pass: re-register what's missing, or running from another copy of the app, so its
    /// login item points here. Second pass (`retry`): launch directly whatever still isn't running.
    private static func check(_ hub: Hub, retry: [Helper]? = nil) {
        hub.refreshStatus()
        if let retry {
            // Still not up: start it directly. It runs now; the login item can catch up later.
            for h in retry where h.running.isEmpty {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                cfg.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: h.url, configuration: cfg) { _, error in
                    if let error { NSLog("Launching %@ failed: %@", h.id, "\(error)") }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { hub.refreshStatus() } }
            return
        }

        let broken = wanted(hub).filter { $0.running.isEmpty || $0.runningElsewhere }
        guard !broken.isEmpty else { return }
        for h in broken {
            if !Login.isOn(h.id), h.running.isEmpty {
                // Switched on, but its launch job is gone (the app was updated or put back from
                // the Trash): set it up again from this copy, by whichever route macOS allows.
                Login.set(h.id, true)
                continue
            }
            if Login.Fallback.installed(h.id) {
                // Started by our own launch agent: just make launchd start it again.
                if h.running.isEmpty { Login.Fallback.install(h.id) }
                continue
            }
            try? h.service.unregister()
            do {
                try h.service.register()
                // This copy owns it now; the one from elsewhere makes way and launchd starts ours.
                h.running.forEach { $0.terminate() }
            } catch {
                NSLog("Re-registering %@ failed: %@", h.id, "\(error)")
                if h.running.isEmpty {
                    Login.Fallback.install(h.id)          // not running at all: use our own launch agent
                }
                // Running from another copy: that copy still works, so it's left running.
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { check(hub, retry: broken) } }
    }
}

// MARK: - Relocator

@MainActor
enum Relocator {
    static let destination = URL(fileURLWithPath: "/Applications/Glass Widgets.app")
    static let reregisterFlag = "--reregister"

    /// Opened from anywhere but an Applications folder: offer to move there. Returns true when the
    /// app is about to relaunch from its new place (the caller should stop setting up).
    static func offerMoveIfNeeded() -> Bool {
        let here = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        guard !here.path.hasPrefix("/Applications/"), !here.path.hasPrefix(home + "/"),
              !UserDefaults.standard.bool(forKey: "dontOfferMove") else { return false }

        let alert = NSAlert()
        alert.messageText = "Move Glass Widgets to Applications?"
        alert.informativeText = "Your widgets start at login from wherever this app is. Opened from "
            + "\(isTranslocated(here) ? "Downloads" : "this folder"), they can get stuck at “Starting…” "
            + "after you move or delete it. Moving it to Applications keeps them working."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again"
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: "dontOfferMove") }
        guard answer == .alertFirstButtonReturn else { return false }
        return move(from: originalURL(here) ?? here)
    }

    private static func move(from source: URL) -> Bool {
        let fm = FileManager.default
        // Stop this copy's widgets and note which were on, so the new copy turns the same ones on.
        let on = Helper.all.filter { $0.service.status == .enabled || !$0.running.isEmpty }.map(\.id)
        for h in Helper.all {
            h.running.forEach { $0.terminate() }
            try? h.service.unregister()
        }
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.trashItem(at: destination, resultingItemURL: nil)
            }
            try fm.moveItem(at: source, to: destination)
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn’t move Glass Widgets"
            a.informativeText = "\(error.localizedDescription)\n\nDrag it into Applications in Finder, then open it from there."
            a.runModal()
            NSWorkspace.shared.activateFileViewerSelecting([source])
            for id in on { try? SMAppService.agent(plistName: "\(id).plist").register() }
            return false
        }
        // Downloaded copies are marked as quarantined; once moved, it's the one you approved.
        _ = Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", destination.path])

        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        cfg.arguments = [reregisterFlag, on.joined(separator: ",")]
        NSWorkspace.shared.openApplication(at: destination, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        return true
    }

    /// In the moved copy: turn back on the login items that were on before the move.
    static func reregisterFromArguments() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: reregisterFlag), args.count > i + 1 else { return }
        for id in args[i + 1].split(separator: ",").map(String.init) where !id.isEmpty {
            let s = SMAppService.agent(plistName: "\(id).plist")
            try? s.unregister()
            do { try s.register() } catch { NSLog("Registering %@ after move failed: %@", id, "\(error)") }
        }
    }

    // App Translocation: Security.framework reports the hidden copy and the original's path.
    private typealias IsTranslocated = @convention(c) (CFURL, UnsafeMutablePointer<Bool>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool
    private typealias OriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
    private static let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY)

    static func isTranslocated(_ url: URL) -> Bool {
        guard let sym = dlsym(security, "SecTranslocateIsTranslocatedURL") else { return url.path.contains("/AppTranslocation/") }
        var result = false
        _ = unsafeBitCast(sym, to: IsTranslocated.self)(url as CFURL, &result, nil)
        return result
    }

    static func originalURL(_ url: URL) -> URL? {
        guard isTranslocated(url), let sym = dlsym(security, "SecTranslocateCreateOriginalPathForURL"),
              let u = unsafeBitCast(sym, to: OriginalPath.self)(url as CFURL, nil) else { return nil }
        return u.takeRetainedValue() as URL
    }
}

// MARK: - Shell

enum Shell {
    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
