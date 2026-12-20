// The Widget Engine app: owns the menu bar icon for all the widgets, runs the Widget Pack, and
// takes commands from the Widget Hub. It never shows a normal window, so it never gets in the way
// of Stage Manager or Mission Control.

import AppKit
import SwiftUI

struct PackEntry {
    let id: String
    let name: String
    let symbol: String
    let make: @MainActor () -> PackWidget
}

/// The 5 standalone widgets (each its own app, switched with launchd).
struct Standalone {
    let id: String
    let name: String
    let symbol: String
}

@MainActor
enum Pack {
    static let all: [PackEntry] = [
        PackEntry(id: "focus", name: "Focus Timer", symbol: "timer") { FocusWidget() },
        PackEntry(id: "todos", name: "To-dos", symbol: "checklist") { TodosWidget() },
        PackEntry(id: "habits", name: "Habits", symbol: "circle.grid.3x3.fill") { HabitsWidget() },
        PackEntry(id: "countdown", name: "Countdown", symbol: "hourglass") { CountdownWidget() },
        PackEntry(id: "notes", name: "Quick Notes", symbol: "note.text") { NotesWidget() },
        PackEntry(id: "battery", name: "Battery & Devices", symbol: "battery.75percent") { BatteryWidget() },
        PackEntry(id: "clipboard", name: "Clipboard", symbol: "doc.on.clipboard") { ClipboardWidget() },
        PackEntry(id: "launcher", name: "Launcher", symbol: "square.grid.3x3.fill") { LauncherWidget() },
        PackEntry(id: "nowplaying", name: "Now Playing", symbol: "music.note") { NowPlayingWidget() },
        PackEntry(id: "worldclocks", name: "World Clocks", symbol: "globe") { WorldClocksWidget() },
        PackEntry(id: "photos", name: "Photo Frame", symbol: "photo.on.rectangle") { PhotoWidget() },
        PackEntry(id: "yearprogress", name: "Year Progress", symbol: "chart.bar.fill") { YearProgressWidget() },
        PackEntry(id: "breathing", name: "Breathing", symbol: "wind") { BreathingWidget() },
        PackEntry(id: "dev", name: "Developer", symbol: "chevron.left.forwardslash.chevron.right") { DevWidget() },
        PackEntry(id: "calendar", name: "Calendar", symbol: "calendar") { CalendarWidget() },
        PackEntry(id: "agenda", name: "Agenda", symbol: "list.bullet.below.rectangle") { AgendaWidget() },
        PackEntry(id: "tracker", name: "Time Tracker", symbol: "stopwatch") { TrackerWidget() },
        PackEntry(id: "stocks", name: "Stocks & Crypto", symbol: "chart.line.uptrend.xyaxis") { StocksWidget() },
        PackEntry(id: "news", name: "News", symbol: "newspaper") { NewsWidget() },
        PackEntry(id: "currency", name: "Currency", symbol: "dollarsign.arrow.circlepath") { CurrencyWidget() },
        PackEntry(id: "air", name: "Air Quality & UV", symbol: "aqi.medium") { AirWidget() },
        PackEntry(id: "activity", name: "Activity", symbol: "internaldrive") { ActivityWidget() },
        PackEntry(id: "wifi", name: "Wi-Fi", symbol: "wifi") { WiFiWidget() },
        PackEntry(id: "uptime", name: "Uptime & Screen Time", symbol: "hourglass") { UptimeWidget() },
        PackEntry(id: "toggles", name: "Quick Toggles", symbol: "switch.2") { TogglesWidget() },
        PackEntry(id: "watermood", name: "Water & Mood", symbol: "drop.fill") { WaterMoodWidget() },
        PackEntry(id: "daily", name: "Word & On This Day", symbol: "character.book.closed") { DailyWidget() },
        PackEntry(id: "sounds", name: "Ambient Sounds", symbol: "headphones") { SoundsWidget() },
        PackEntry(id: "scene", name: "Desk Scene", symbol: "mountain.2.fill") { SceneWidget() },
    ]

    static let standalone: [Standalone] = [
        Standalone(id: "local.quotewidget", name: "Quote", symbol: "quote.opening"),
        Standalone(id: "local.netwidget", name: "Network", symbol: "wave.3.right"),
        Standalone(id: "local.clockwidget", name: "Clock", symbol: "calendar.badge.clock"),
        Standalone(id: "local.skywidget", name: "Sky", symbol: "cloud.sun"),
        Standalone(id: "local.syswidget", name: "System", symbol: "gauge.with.dots.needle.33percent"),
    ]
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var hosts: [String: WidgetHost] = [:]

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Widgets")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        for e in Pack.all where UserDefaults.standard.bool(forKey: "\(e.id).enabled") { setEnabled(e.id, true) }

        HubLink.listen { [weak self] key, value in self?.hub(key, value) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hosts.values.forEach { $0.position() } }
        }
    }

    // MARK: Widgets on / off

    func setEnabled(_ id: String, _ on: Bool) {
        guard let entry = Pack.all.first(where: { $0.id == id }) else { return }
        UserDefaults.standard.set(on, forKey: "\(id).enabled")
        if on, hosts[id] == nil {
            hosts[id] = WidgetHost(widget: entry.make())
        } else if !on, let h = hosts.removeValue(forKey: id) {
            h.close()                     // its window, timers and observers all go: an off widget costs nothing
        }
    }

    /// Commands from the Hub: "<widget>.<key>" for a Pack widget, or an engine-wide key.
    func hub(_ key: String, _ value: String) {
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2, Pack.all.contains(where: { $0.id == parts[0] }) {
            let (id, k) = (parts[0], parts[1])
            if k == "enabled" { setEnabled(id, value == "1"); return }
            if let h = hosts[id] {
                h.command(k, value)
            } else if ["theme", "widgetSize", "widgetHidden"].contains(k) {
                UserDefaults.standard.set(k == "widgetHidden" ? (value == "1") as Any : value, forKey: key)
            }
            return
        }
        switch key {
        case "widgetHidden":            // "Show Widgets on Desktop" from the Hub, for every Pack widget
            for e in Pack.all {
                if let h = hosts[e.id] { h.command("widgetHidden", value) }
                else { UserDefaults.standard.set(value == "1", forKey: "\(e.id).widgetHidden") }
            }
        case "theme":
            for e in Pack.all {
                if let h = hosts[e.id] { h.command("theme", value) }
                else { UserDefaults.standard.set(value, forKey: "\(e.id).theme") }
            }
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }

    // MARK: Menu bar

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        header("Widgets", menu)
        for s in Pack.standalone {
            // Shown for a glance; turning these on or off happens in the app (their login items).
            let i = item(s.name, #selector(openHub), s.symbol, s.id)
            i.state = NSRunningApplication.runningApplications(withBundleIdentifier: s.id).isEmpty ? .off : .on
            menu.addItem(i)
        }
        menu.addItem(.separator())
        header("Widget Pack", menu)
        for e in Pack.all {
            let i = item(e.name, #selector(togglePack(_:)), e.symbol, e.id)
            i.state = hosts[e.id] != nil ? .on : .off
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let anyHidden = hosts.keys.contains { UserDefaults.standard.bool(forKey: "\($0).widgetHidden") }
        let show = item("Show Widget Pack on Desktop", #selector(toggleShown), nil, nil)
        show.state = anyHidden ? .off : .on
        menu.addItem(show)
        let open = item("Glass Widgets Settings…", #selector(openHub), nil, nil)
        open.keyEquivalent = ","
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Widget Pack Until Next Login", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func header(_ t: String, _ menu: NSMenu) {
        let h = NSMenuItem(title: t, action: nil, keyEquivalent: "")
        h.isEnabled = false
        menu.addItem(h)
    }

    private func item(_ title: String, _ action: Selector, _ symbol: String?, _ rep: String?) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        i.representedObject = rep
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return i
    }

    @objc func togglePack(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setEnabled(id, hosts[id] == nil)
    }


    @objc func toggleShown() {
        let anyHidden = hosts.keys.contains { UserDefaults.standard.bool(forKey: "\($0).widgetHidden") }
        hub("widgetHidden", anyHidden ? "0" : "1")
    }

    /// Opens the app this engine ships inside (…/Glass Widgets.app/Contents/Helpers/WidgetEngine.app).
    @objc func openHub() {
        var url = Bundle.main.bundleURL
        for _ in 0..<3 { url.deleteLastPathComponent() }
        if url.pathExtension != "app" {
            guard let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "local.widgethub") else { return }
            url = found
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

}

@main
@MainActor
enum Main {
    static let delegate = AppDelegate()
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}
