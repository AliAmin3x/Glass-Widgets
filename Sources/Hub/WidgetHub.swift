// Widget Hub — one place for all the desktop widgets: turn each on or off, change every setting
// live, and set things for all of them at once. One menu bar icon can stand in for all of theirs.
//
// The Hub reads each widget's saved settings, and sends changes to the running widgets through
// HubLink (they apply them exactly as their own menus would). A widget that isn't running has the
// change saved, ready for when it starts.

import AppKit
import Combine
import ServiceManagement
import SwiftUI

// MARK: - What each widget offers

enum Control {
    case choice(key: String, title: String, options: [String], fallback: String)
    case toggle(key: String, title: String, fallback: Bool)
    case action(key: String, title: String, symbol: String)
}

struct WidgetInfo: Identifiable, Hashable {
    let id: String              // bundle ID, also its launch agent's label
    let name: String
    let app: String             // app bundle name in ~/Applications
    let symbol: String
    let tint: Color
    let summary: String
    let controls: [Control]
    var pack = false            // runs inside the Widget Engine rather than as its own app

    /// The process that hosts it, and the settings domain its values live in.
    var process: String { pack ? Catalog.engine : id }
    func key(_ k: String) -> String { pack ? "\(id).\(k)" : k }

    static func == (a: WidgetInfo, b: WidgetInfo) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Its login item: a launch agent inside this app (Contents/Library/LaunchAgents), managed by macOS.
    var service: SMAppService { SMAppService.agent(plistName: "\(process).plist") }
}

enum Catalog {
    static let engine = "local.widgetengine"
    static let themes = ["Liquid Glass", "Clear Glass", "Dusk", "Ocean", "Ember", "Forest", "Mono"]
    static let sizes = ["Small", "Medium", "Large", "Extra Large"]
    static let placements = ["Top Left", "Top Right", "Center", "Bottom Left", "Bottom Right"]

    static let widgets: [WidgetInfo] = [
        WidgetInfo(id: "local.quotewidget", name: "Quote", app: "QuoteWidget", symbol: "quote.opening",
                   tint: .orange, summary: "A motivational quote, typed out when you come back.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Dusk"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Medium"),
                    .choice(key: "font", title: "Font", options: ["SF Pro", "New York", "SF Rounded", "SF Mono"],
                            fallback: "SF Pro"),
                    .choice(key: "rotation", title: "New Quote",
                            options: ["Each Time I Return", "Every Hour", "Once a Day"], fallback: "Each Time I Return"),
                    .choice(key: "pool", title: "Quotes From", options: ["All Quotes", "Favorites Only"],
                            fallback: "All Quotes"),
                    .toggle(key: "typewriter", title: "Typewriter Effect", fallback: true),
                    .toggle(key: "showClock", title: "Show Clock", fallback: false),
                    .action(key: "previous", title: "Previous", symbol: "backward"),
                    .action(key: "next", title: "Next Quote", symbol: "forward"),
                    .action(key: "readAloud", title: "Read Aloud", symbol: "speaker.wave.2"),
                    .action(key: "share", title: "Share as Image", symbol: "square.and.arrow.up"),
                    .action(key: "addQuote", title: "Add Quote…", symbol: "plus"),
                    .action(key: "editQuotes", title: "Edit Quotes", symbol: "doc.text"),
                    .action(key: "restoreHidden", title: "Restore Hidden", symbol: "eye"),
                   ]),
        WidgetInfo(id: "local.netwidget", name: "Network", app: "NetWidget", symbol: "wave.3.right",
                   tint: .green, summary: "Live download and upload speed with a scrolling wave.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Large"),
                    .choice(key: "units", title: "Units", options: ["Bits (Mbps)", "Bytes (MB/s)"], fallback: "Bits (Mbps)"),
                    .choice(key: "span", title: "Graph Shows", options: ["30 Seconds", "1 Minute", "2 Minutes"],
                            fallback: "1 Minute"),
                    .toggle(key: "menuBarSpeed", title: "Speed in Menu Bar", fallback: false),
                    .action(key: "resetPeaks", title: "Reset Peaks", symbol: "arrow.counterclockwise"),
                    .action(key: "openNetworkSettings", title: "Network Settings", symbol: "network"),
                   ]),
        WidgetInfo(id: "local.clockwidget", name: "Clock", app: "ClockWidget", symbol: "calendar.badge.clock",
                   tint: .purple, summary: "A hand-lettered clock, date and your next events.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Extra Large"),
                    .choice(key: "lettering", title: "Lettering", options: ["Hand-Lettered", "Chalk", "Clean"],
                            fallback: "Hand-Lettered"),
                    .toggle(key: "use24Hour", title: "24-Hour Clock", fallback: false),
                    .toggle(key: "showEvents", title: "Calendar Events", fallback: true),
                    .action(key: "openCalendar", title: "Open Calendar", symbol: "calendar"),
                   ]),
        WidgetInfo(id: "local.skywidget", name: "Sky", app: "SkyWidget", symbol: "cloud.sun",
                   tint: .cyan, summary: "Weather with a living sky, the sun's path and the moon.",
                   controls: [
                    .choice(key: "backdrop", title: "Background",
                            options: ["Live Sky", "Liquid Glass", "Clear Glass", "Dusk", "Ocean", "Mono"],
                            fallback: "Live Sky"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Large"),
                    .choice(key: "tempUnit", title: "Units", options: ["Celsius (°C)", "Fahrenheit (°F)"],
                            fallback: "Celsius (°C)"),
                    .action(key: "chooseCity", title: "Choose City…", symbol: "magnifyingglass"),
                    .action(key: "useMyLocation", title: "Use My Location", symbol: "location"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                    .action(key: "openWeather", title: "Open Weather", symbol: "cloud.sun"),
                   ]),
        WidgetInfo(id: "local.syswidget", name: "System", app: "SysWidget", symbol: "gauge.with.dots.needle.33percent",
                   tint: .blue, summary: "CPU, GPU, RAM and storage rings, history and top apps.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Large"),
                    .choice(key: "topBy", title: "Top Apps By", options: ["CPU", "Memory"], fallback: "CPU"),
                    .toggle(key: "menuBarCPU", title: "CPU in Menu Bar", fallback: false),
                    .action(key: "openActivityMonitor", title: "Activity Monitor", symbol: "gauge.with.dots.needle.67percent"),
                    .action(key: "openStorage", title: "Storage Settings", symbol: "internaldrive"),
                   ]),
    ]

    static let packSizes3 = ["Small", "Medium", "Large"]

    static let pack: [WidgetInfo] = [
        WidgetInfo(id: "focus", name: "Focus Timer", app: "", symbol: "timer", tint: .red,
                   summary: "A Pomodoro ring with breaks, sessions today and a chime.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .choice(key: "minutes", title: "Focus Length", options: ["15 min", "20 min", "25 min", "30 min", "45 min", "50 min", "60 min"], fallback: "25 min"),
                    .choice(key: "breakMinutes", title: "Short Break", options: ["3 min", "5 min", "10 min"], fallback: "5 min"),
                    .choice(key: "longMinutes", title: "Long Break", options: ["10 min", "15 min", "20 min", "30 min"], fallback: "15 min"),
                    .toggle(key: "chime", title: "Chime When Done", fallback: true),
                    .toggle(key: "autoStart", title: "Start Next Phase Automatically", fallback: false),
                    .action(key: "start", title: "Start / Pause", symbol: "playpause"),
                    .action(key: "skip", title: "Skip", symbol: "forward.end"),
                    .action(key: "reset", title: "Reset", symbol: "arrow.counterclockwise"),
                    .action(key: "setShortcuts", title: "Do Not Disturb Shortcuts…", symbol: "moon"),
                   ], pack: true),
        WidgetInfo(id: "todos", name: "To-dos", app: "", symbol: "checklist", tint: .orange,
                   summary: "Your Reminders: tick them off right on the desktop.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .action(key: "chooseList", title: "Choose List…", symbol: "list.bullet"),
                    .action(key: "add", title: "New Reminder…", symbol: "plus"),
                    .action(key: "open", title: "Open Reminders", symbol: "checklist"),
                   ], pack: true),
        WidgetInfo(id: "habits", name: "Habits", app: "", symbol: "circle.grid.3x3.fill", tint: .green,
                   summary: "A grid of days per habit: one click fills a dot, streaks count up.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .action(key: "editHabits", title: "Edit Habits…", symbol: "square.and.pencil"),
                   ], pack: true),
        WidgetInfo(id: "countdown", name: "Countdown", app: "", symbol: "hourglass", tint: .purple,
                   summary: "Days left to what you're waiting for, hand-lettered with a progress ring.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .action(key: "add", title: "New Countdown…", symbol: "plus"),
                    .action(key: "next", title: "Show Next", symbol: "chevron.right"),
                    .action(key: "removeCurrent", title: "Remove Shown", symbol: "trash"),
                   ], pack: true),
        WidgetInfo(id: "notes", name: "Quick Notes", app: "", symbol: "note.text", tint: .yellow,
                   summary: "A sticky note you type into right on the desktop.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Medium"),
                    .choice(key: "paper", title: "Paper", options: ["Glass", "Yellow", "Pink", "Blue", "Green"], fallback: "Glass"),
                    .toggle(key: "hand", title: "Handwriting", fallback: true),
                    .action(key: "clear", title: "Clear Note", symbol: "trash"),
                   ], pack: true),
        WidgetInfo(id: "battery", name: "Battery & Devices", app: "", symbol: "battery.75percent", tint: .green,
                   summary: "Your Mac's charge as liquid, its health and cycles, plus AirPods and mice.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                    .action(key: "openBattery", title: "Battery Settings", symbol: "battery.100percent"),
                   ], pack: true),
        WidgetInfo(id: "clipboard", name: "Clipboard", app: "", symbol: "doc.on.clipboard", tint: .blue,
                   summary: "What you copied recently: click to copy again. Never saved, passwords skipped.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: ["Medium", "Large"], fallback: "Medium"),
                    .choice(key: "keep", title: "Remember", options: ["5", "10", "15"], fallback: "10"),
                    .action(key: "clear", title: "Clear History", symbol: "trash"),
                   ], pack: true),
        WidgetInfo(id: "launcher", name: "Launcher", app: "", symbol: "square.grid.3x3.fill", tint: .indigo,
                   summary: "Your favourite apps, folders and Shortcuts, one click away.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .action(key: "add", title: "Add Apps or Folders…", symbol: "plus"),
                    .action(key: "addShortcut", title: "Add a Shortcut…", symbol: "square.2.layers.3d"),
                    .action(key: "removeItem", title: "Remove…", symbol: "minus"),
                    .action(key: "reset", title: "Reset to Defaults", symbol: "arrow.counterclockwise"),
                   ], pack: true),
        WidgetInfo(id: "nowplaying", name: "Now Playing", app: "", symbol: "music.note", tint: .pink,
                   summary: "Music or Spotify, with the album art blurred into the glass.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .action(key: "previous", title: "Previous", symbol: "backward"),
                    .action(key: "playPause", title: "Play / Pause", symbol: "playpause"),
                    .action(key: "next", title: "Next", symbol: "forward"),
                    .action(key: "openPlayer", title: "Open Player", symbol: "music.note"),
                   ], pack: true),
        WidgetInfo(id: "worldclocks", name: "World Clocks", app: "", symbol: "globe", tint: .teal,
                   summary: "Up to four cities, hand-lettered, shaded for day and night.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .toggle(key: "use24", title: "24-Hour Clock", fallback: false),
                    .action(key: "editCities", title: "Choose Cities…", symbol: "mappin.and.ellipse"),
                   ], pack: true),
        WidgetInfo(id: "photos", name: "Photo Frame", app: "", symbol: "photo.on.rectangle", tint: .mint,
                   summary: "A slow crossfading slideshow from a folder or your Photos library.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Large"),
                    .choice(key: "source", title: "Photos From", options: ["Folder", "Photos Library"], fallback: "Folder"),
                    .choice(key: "minutes", title: "Change Every", options: ["1 min", "5 min", "15 min", "60 min"], fallback: "5 min"),
                    .toggle(key: "onThisDay", title: "“On This Day” First", fallback: true),
                    .toggle(key: "showCaption", title: "Show Date", fallback: true),
                    .action(key: "chooseFolder", title: "Choose Folder…", symbol: "folder"),
                    .action(key: "next", title: "Next Photo", symbol: "forward"),
                   ], pack: true),
        WidgetInfo(id: "yearprogress", name: "Year Progress", app: "", symbol: "chart.bar.fill", tint: .cyan,
                   summary: "How far through the day, week, month and year you are.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .choice(key: "style", title: "Style", options: ["Bars", "Rings"], fallback: "Bars"),
                   ], pack: true),
        WidgetInfo(id: "breathing", name: "Breathing", app: "", symbol: "wind", tint: .teal,
                   summary: "A calm guided circle, with an optional hourly reminder.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .choice(key: "pattern", title: "Pattern", options: ["Calm 4-6", "Box 4-4-4-4", "Relax 4-7-8"], fallback: "Calm 4-6"),
                    .choice(key: "minutes", title: "Session", options: ["1 min", "2 min", "3 min", "5 min"], fallback: "1 min"),
                    .toggle(key: "hourly", title: "Hourly Reminder", fallback: false),
                    .action(key: "start", title: "Start / Stop", symbol: "playpause"),
                   ], pack: true),
        WidgetInfo(id: "dev", name: "Developer", app: "", symbol: "chevron.left.forwardslash.chevron.right", tint: .gray,
                   summary: "Git status of your projects, plus GitHub pull requests and contributions.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: ["Medium", "Large", "Extra Large"], fallback: "Large"),
                    .action(key: "addRepo", title: "Add Projects…", symbol: "folder.badge.plus"),
                    .action(key: "removeRepo", title: "Remove Project…", symbol: "minus"),
                    .action(key: "connectGitHub", title: "Connect GitHub…", symbol: "person.badge.key"),
                    .action(key: "disconnectGitHub", title: "Disconnect GitHub", symbol: "person.badge.minus"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                   ], pack: true),
        WidgetInfo(id: "calendar", name: "Calendar", app: "", symbol: "calendar", tint: .red,
                   summary: "A month at a glance, with coloured dots on days that have events.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Large"),
                    .toggle(key: "monday", title: "Week Starts on Monday", fallback: false),
                    .action(key: "today", title: "Back to Today", symbol: "smallcircle.filled.circle"),
                    .action(key: "open", title: "Open Calendar", symbol: "calendar"),
                   ], pack: true),
        WidgetInfo(id: "agenda", name: "Agenda", app: "", symbol: "list.bullet.below.rectangle", tint: .red,
                   summary: "What's left today and what's on tomorrow, with a countdown to the next event.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: ["Medium", "Large"], fallback: "Large"),
                    .toggle(key: "allDay", title: "Show All-Day Events", fallback: true),
                    .action(key: "open", title: "Open Calendar", symbol: "calendar"),
                   ], pack: true),
        WidgetInfo(id: "tracker", name: "Time Tracker", app: "", symbol: "stopwatch", tint: .teal,
                   summary: "Click a project to start or stop its timer; see today's total for each.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .action(key: "add", title: "New Project…", symbol: "plus"),
                    .action(key: "remove", title: "Remove Project…", symbol: "minus"),
                    .action(key: "stop", title: "Stop Timer", symbol: "stop"),
                    .action(key: "resetToday", title: "Reset Today", symbol: "arrow.counterclockwise"),
                   ], pack: true),
        WidgetInfo(id: "stocks", name: "Stocks & Crypto", app: "", symbol: "chart.line.uptrend.xyaxis", tint: .green,
                   summary: "A watchlist of stocks and coins with live prices and sparklines.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .choice(key: "range", title: "Chart Shows", options: ["1 Day", "5 Days", "1 Month"], fallback: "1 Day"),
                    .action(key: "editSymbols", title: "Edit Watchlist…", symbol: "list.bullet"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                   ], pack: true),
        WidgetInfo(id: "news", name: "News", app: "", symbol: "newspaper", tint: .orange,
                   summary: "Headlines from the RSS feeds you choose. Click one to read it.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: ["Medium", "Large", "Extra Large"], fallback: "Large"),
                    .action(key: "editFeeds", title: "Edit Feeds…", symbol: "dot.radiowaves.up.forward"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                    .action(key: "reset", title: "Default Feeds", symbol: "arrow.counterclockwise"),
                   ], pack: true),
        WidgetInfo(id: "currency", name: "Currency", app: "", symbol: "dollarsign.arrow.circlepath", tint: .green,
                   summary: "Live exchange rates from one currency into the ones you care about.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .choice(key: "base", title: "Convert From", options: ["USD", "EUR", "GBP", "PKR", "INR", "AED", "SAR", "JPY", "CNY", "CAD", "AUD", "CHF", "TRY", "SGD"], fallback: "USD"),
                    .action(key: "editTargets", title: "Convert To…", symbol: "list.bullet"),
                    .action(key: "amount", title: "Amount…", symbol: "number"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                   ], pack: true),
        WidgetInfo(id: "air", name: "Air Quality & UV", app: "", symbol: "aqi.medium", tint: .mint,
                   summary: "The air quality index, particles and today's UV for your city.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .action(key: "chooseCity", title: "Choose City…", symbol: "magnifyingglass"),
                    .action(key: "refresh", title: "Refresh", symbol: "arrow.clockwise"),
                   ], pack: true),
        WidgetInfo(id: "activity", name: "Activity", app: "", symbol: "internaldrive", tint: .purple,
                   summary: "Disk reads and writes, and the apps using the most CPU, memory or disk.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .choice(key: "rank", title: "Top Apps By", options: ["CPU", "Memory", "Disk"], fallback: "CPU"),
                    .action(key: "openActivityMonitor", title: "Activity Monitor", symbol: "gauge.with.dots.needle.67percent"),
                   ], pack: true),
        WidgetInfo(id: "wifi", name: "Wi-Fi", app: "", symbol: "wifi", tint: .blue,
                   summary: "Signal strength, speed and ping. Never reads your IP address.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .choice(key: "target", title: "Ping", options: ["1.1.1.1", "8.8.8.8", "apple.com"], fallback: "1.1.1.1"),
                    .action(key: "openSettings", title: "Wi-Fi Settings", symbol: "wifi"),
                   ], pack: true),
        WidgetInfo(id: "uptime", name: "Uptime & Screen Time", app: "", symbol: "hourglass", tint: .cyan,
                   summary: "How long your Mac has been on, and how long you've used it today, hour by hour.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .action(key: "resetToday", title: "Reset Today", symbol: "arrow.counterclockwise"),
                   ], pack: true),
        WidgetInfo(id: "toggles", name: "Quick Toggles", app: "", symbol: "switch.2", tint: .indigo,
                   summary: "Dark Mode, Keep Awake, Do Not Disturb, Mute, desktop icons and Screen Off.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .action(key: "setShortcuts", title: "Do Not Disturb Shortcuts…", symbol: "moon"),
                   ], pack: true),
        WidgetInfo(id: "watermood", name: "Water & Mood", app: "", symbol: "drop.fill", tint: .cyan,
                   summary: "Count glasses of water, note your mood, and see your week.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .choice(key: "goal", title: "Daily Goal", options: ["4 glasses", "6 glasses", "8 glasses", "10 glasses", "12 glasses"], fallback: "8 glasses"),
                    .action(key: "add", title: "Add a Glass", symbol: "plus"),
                    .action(key: "undo", title: "Remove a Glass", symbol: "minus"),
                    .action(key: "resetToday", title: "Reset Today", symbol: "arrow.counterclockwise"),
                   ], pack: true),
        WidgetInfo(id: "daily", name: "Word & On This Day", app: "", symbol: "character.book.closed", tint: .purple,
                   summary: "A new word every day, or what happened on this date in history.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Medium"),
                    .choice(key: "mode", title: "Show", options: ["Word of the Day", "On This Day"], fallback: "Word of the Day"),
                    .action(key: "another", title: "Show Another", symbol: "shuffle"),
                    .action(key: "open", title: "Look It Up", symbol: "book"),
                   ], pack: true),
        WidgetInfo(id: "sounds", name: "Ambient Sounds", app: "", symbol: "headphones", tint: .blue,
                   summary: "Rain, ocean, fire and soft noise, made on your Mac with no files or streaming.",
                   controls: [
                    .choice(key: "theme", title: "Theme", options: themes, fallback: "Liquid Glass"),
                    .choice(key: "widgetSize", title: "Size", options: packSizes3, fallback: "Small"),
                    .choice(key: "kind", title: "Sound", options: ["Rain", "Ocean", "Fire", "Brown Noise", "Pink Noise", "White Noise"], fallback: "Rain"),
                    .choice(key: "volume", title: "Volume", options: ["10%", "25%", "50%", "75%", "100%"], fallback: "50%"),
                    .choice(key: "sleep", title: "Sleep Timer", options: ["Off", "15 min", "30 min", "60 min", "90 min"], fallback: "Off"),
                    .action(key: "playPause", title: "Play / Pause", symbol: "playpause"),
                   ], pack: true),
        WidgetInfo(id: "scene", name: "Desk Scene", app: "", symbol: "mountain.2.fill", tint: .green,
                   summary: "A little landscape that follows the time and your weather, with a cat.",
                   controls: [
                    .choice(key: "widgetSize", title: "Size", options: sizes, fallback: "Medium"),
                    .toggle(key: "cat", title: "Show the Cat", fallback: true),
                    .action(key: "chooseCity", title: "Choose City…", symbol: "magnifyingglass"),
                    .action(key: "refresh", title: "Refresh Weather", symbol: "arrow.clockwise"),
                   ], pack: true),
    ]

    static var all: [WidgetInfo] { widgets + pack }
}

// MARK: - Model

@MainActor
final class Hub: ObservableObject {
    @Published private(set) var running: Set<String> = []
    @Published private(set) var enabled: Set<String> = []
    @Published private(set) var revision = 0
    @Published private(set) var needsApproval = false     // switched off in System Settings › Login Items           // bumps when any widget's settings change
    @Published var selection: String? = "general"

    private let uid = getuid()

    init() {
        refreshStatus()
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshStatus() }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: HubLink.changed, object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    var engineRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Catalog.engine).isEmpty
    }

    func refreshStatus() {
        running = Set(Catalog.widgets.map(\.id).filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        })
        enabled = Set(Catalog.widgets.filter { Login.isOn($0.process) }.map(\.id))
        needsApproval = Catalog.widgets.contains { $0.service.status == .requiresApproval }
            || Login.engine.status == .requiresApproval
        CFPreferencesAppSynchronize(Catalog.engine as CFString)
        let packOn = Catalog.pack.filter {
            (CFPreferencesCopyAppValue("\($0.id).enabled" as CFString, Catalog.engine as CFString) as? Bool) ?? false
        }.map(\.id)
        enabled.formUnion(packOn)
        if engineRunning { running.formUnion(packOn) }
    }

    func info(_ id: String) -> WidgetInfo? { Catalog.all.first { $0.id == id } }

    // MARK: Settings

    func value(_ key: String, of id: String) -> Any? {
        _ = revision
        let w = info(id)
        let domain = (w?.process ?? id) as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue((w?.key(key) ?? key) as CFString, domain)
    }

    func string(_ key: String, of id: String, _ fallback: String) -> String {
        (value(key, of: id) as? String) ?? fallback
    }

    func bool(_ key: String, of id: String, _ fallback: Bool) -> Bool {
        (value(key, of: id) as? Bool) ?? fallback
    }

    /// Live when the widget is running (it saves the change itself); otherwise saved for its next start.
    func set(_ key: String, _ value: String, for id: String, saveAs stored: Any? = nil) {
        let w = info(id)
        let process = w?.process ?? id, k = w?.key(key) ?? key
        if running.contains(id) {
            HubLink.send(k, value, to: process)
        } else if let stored {
            // Numbers chosen as "25 min" are stored as numbers, as the widgets save them.
            var v: Any = stored
            if w?.pack == true, let s = stored as? String, let n = Int(s.split(separator: " ").first ?? ""),
               s.hasSuffix(" min") || Int(s) != nil { v = n }
            CFPreferencesSetAppValue(k as CFString, v as CFPropertyList, process as CFString)
            CFPreferencesAppSynchronize(process as CFString)
        }
        objectWillChange.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.revision += 1 }
    }

    func action(_ key: String, for id: String) {
        guard running.contains(id), let w = info(id) else { return }
        HubLink.send(w.key(key), to: w.process)
    }

    // MARK: Everything at once

    func setForAll(_ key: String, _ value: String, stored: Any, includePack: Bool = true) {
        for w in (includePack ? Catalog.all : Catalog.widgets) { set(key, value, for: w.id, saveAs: stored) }
    }

    var allThemes: String? {
        let t = Set(Catalog.all.filter { $0.id != "local.skywidget" }.map {
            string("theme", of: $0.id, "Liquid Glass")
        })
        return t.count == 1 ? t.first : nil
    }

    func setThemeForAll(_ theme: String) {
        for w in Catalog.all {
            if w.id == "local.skywidget" {
                // The Sky keeps its live sky unless the theme is one of its backgrounds.
                if ["Liquid Glass", "Clear Glass", "Dusk", "Ocean", "Mono"].contains(theme) {
                    set("backdrop", theme, for: w.id, saveAs: theme)
                }
            } else {
                set("theme", theme, for: w.id, saveAs: theme)
            }
        }
    }

    var widgetsShown: Bool { !Catalog.all.filter { enabled.contains($0.id) }.contains { bool("widgetHidden", of: $0.id, false) } }
    var widgetIcons: Bool { Catalog.widgets.contains { bool("menuBarIcon", of: $0.id, true) } }

    // MARK: On / off

    func setEnabled(_ on: Bool, _ w: WidgetInfo) {
        if w.pack {
            if engineRunning {
                HubLink.send(w.key("enabled"), on ? "1" : "0", to: Catalog.engine)
            } else {
                CFPreferencesSetAppValue(w.key("enabled") as CFString, on as CFPropertyList, Catalog.engine as CFString)
                CFPreferencesAppSynchronize(Catalog.engine as CFString)
                Login.set(Catalog.engine, true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refreshStatus() }
            if on { Watchdog.schedule(self) }
            return
        }
        Login.set(w.process, on)
        if !on { HubLink.send("quit", to: w.id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.refreshStatus() }
        if on { Watchdog.schedule(self) }
    }

    func restart(_ w: WidgetInfo) {
        if w.pack {
            HubLink.send(w.key("enabled"), "0", to: Catalog.engine)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { HubLink.send(w.key("enabled"), "1", to: Catalog.engine) }
            return
        }
        launchctl(["kickstart", "-k", "gui/\(uid)/\(w.id)"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshStatus() }
    }

    func restartAll() { for w in Catalog.all where enabled.contains(w.id) { restart(w) } }

    @discardableResult
    private func launchctl(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

}

// MARK: - Login items

/// Every widget runs from inside this app as a login item that macOS manages (and lists in
/// System Settings › General › Login Items). Turning a widget on registers it, which also starts it.
@MainActor
enum Login {
    static let engine = SMAppService.agent(plistName: "\(Catalog.engine).plist")
    static var lastError: String?

    static func service(_ id: String) -> SMAppService { SMAppService.agent(plistName: "\(id).plist") }

    /// Which widgets the user switched on, kept by the settings app itself. The launch jobs are
    /// removed whenever the app is trashed or replaced (an update), so this is what brings the
    /// same widgets back afterwards.
    static func wanted(_ id: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: "widgetsOn") ?? []).contains(id)
    }

    /// First run of a version that keeps the list: start it from what's on or running now.
    static func seedWanted() {
        guard UserDefaults.standard.object(forKey: "widgetsOn") == nil else { return }
        let on = Catalog.widgets.map(\.id).filter {
            isOn($0) || !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
        UserDefaults.standard.set(on, forKey: "widgetsOn")
    }

    private static func remember(_ id: String, _ on: Bool) {
        var list = Set(UserDefaults.standard.stringArray(forKey: "widgetsOn") ?? [])
        if on { list.insert(id) } else { list.remove(id) }
        UserDefaults.standard.set(list.sorted(), forKey: "widgetsOn")
    }

    static func set(_ id: String, _ on: Bool) {
        remember(id, on)
        let s = service(id)
        do {
            if on { if s.status != .enabled { try s.register() } }
            else if s.status != .notRegistered { try s.unregister() }
            if on, s.status == .enabled { Fallback.remove(id) }        // the login item works: no need for both
        } catch {
            NSLog("Login item change failed: %@", "\(error)")
            lastError = "\(error)"
            // macOS refused (common for apps without an Apple Developer ID, or after an older copy
            // registered first): start it with a plain per-user launch agent instead.
            if on { Fallback.install(id) }
        }
        if !on { Fallback.remove(id) }
        if s.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    /// On, by either route: a login item macOS accepted, or the fallback launch agent.
    static func isOn(_ id: String) -> Bool {
        service(id).status == .enabled || Fallback.installed(id)
    }

    /// A launch agent in ~/Library/LaunchAgents that starts a widget from this copy of the app at
    /// login and keeps it running. Used only when macOS won't register the login item.
    @MainActor
    enum Fallback {
        static var folder: URL {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        }
        static func file(_ id: String) -> URL { folder.appendingPathComponent("\(id).plist") }

        static func program(_ id: String) -> String? {
            let exe = id == Catalog.engine ? "WidgetEngine" : Catalog.widgets.first { $0.id == id }?.app
            return exe.map { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\($0).app/Contents/MacOS/\($0)").path }
        }

        /// Installed and pointing at this copy of the app.
        static func installed(_ id: String) -> Bool {
            guard let d = NSDictionary(contentsOf: file(id)), let args = d["ProgramArguments"] as? [String] else { return false }
            return args.first == program(id)
        }

        static func install(_ id: String) {
            guard let exe = program(id) else { return }
            let plist: [String: Any] = [
                "Label": id,
                "ProgramArguments": [exe],
                "AssociatedBundleIdentifiers": ["local.widgethub"],
                "RunAtLoad": true,
                "KeepAlive": ["SuccessfulExit": false],
                "ProcessType": "Interactive",
            ]
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            run(["bootout", "gui/\(getuid())/\(id)"])              // whatever was loaded under this label
            guard (plist as NSDictionary).write(to: file(id), atomically: true) else { return }
            run(["enable", "gui/\(getuid())/\(id)"])
            run(["bootstrap", "gui/\(getuid())", file(id).path])   // starts it now (RunAtLoad)
        }

        static func remove(_ id: String) {
            guard FileManager.default.fileExists(atPath: file(id).path) else { return }
            run(["bootout", "gui/\(getuid())/\(id)"])
            try? FileManager.default.removeItem(at: file(id))
        }
    }

    /// First launch: the Widget Engine always runs (it owns the menu bar icon), and the Quote,
    /// Clock and Sky widgets start so there's something on the desktop. Earlier installs that put
    /// launch agents in ~/Library/LaunchAgents are moved over, keeping which widgets were on.
    static func setUp() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "loginItemsSetUp") else { return }
        let uid = getuid()
        let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let disabled = launchctlDisabled()
        var migrated = false
        var wantOn: [String: Bool] = [:]
        for id in Catalog.widgets.map(\.id) + [Catalog.engine] {
            let old = agents.appendingPathComponent("\(id).plist")
            guard FileManager.default.fileExists(atPath: old.path), !Fallback.installed(id) else { continue }
            migrated = true
            wantOn[id] = !disabled.contains(id)
            run(["bootout", "gui/\(uid)/\(id)"])
            run(["enable", "gui/\(uid)/\(id)"])           // clear any old "disabled" mark on the label
            try? FileManager.default.removeItem(at: old)
        }
        if !migrated { for id in ["local.quotewidget", "local.clockwidget", "local.skywidget"] { wantOn[id] = true } }
        wantOn[Catalog.engine] = true
        for (id, on) in wantOn where on { set(id, true) }
        d.set(true, forKey: "loginItemsSetUp")
    }

    @discardableResult
    static func run(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    static func launchctlDisabled() -> Set<String> {
        var out = Set<String>()
        for line in run(["print-disabled", "gui/\(getuid())"]).split(separator: "\n")
        where line.contains("=> disabled") || line.contains("=> true") {
            if let q = line.split(separator: "\"").dropFirst().first { out.insert(String(q)) }
        }
        return out
    }
}

// MARK: - Settings window

struct HubView: View {
    @ObservedObject var hub: Hub

    var body: some View {
        NavigationSplitView {
            List(selection: $hub.selection) {
                Label("All Widgets", systemImage: "square.grid.2x2").tag("general")
                Section("Widgets") { ForEach(Catalog.widgets) { row($0) } }
                Section("Widget Pack") { ForEach(Catalog.pack) { row($0) } }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
        } detail: {
            if let w = Catalog.all.first(where: { $0.id == hub.selection }) {
                WidgetPage(hub: hub, w: w)
            } else {
                GeneralPage(hub: hub)
            }
        }
        .frame(minWidth: 720, minHeight: 520)
    }

    private func row(_ w: WidgetInfo) -> some View {
        HStack {
            Label(w.name, systemImage: w.symbol)
            Spacer()
            Circle()
                .fill(hub.running.contains(w.id) ? Color.green : Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)
        }
        .tag(w.id)
    }
}

struct Badge: View {
    let w: WidgetInfo
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: w.symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(LinearGradient(colors: [w.tint.opacity(0.95), w.tint.opacity(0.65)],
                                     startPoint: .top, endPoint: .bottom)))
    }
}

struct GeneralPage: View {
    @ObservedObject var hub: Hub

    var body: some View {
        Form {
            if hub.needsApproval {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Glass Widgets is switched off in Login Items, so widgets can’t start.")
                        Spacer()
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            }
            Section {
                ForEach(Catalog.widgets) { w in widgetRow(w) }
            } header: {
                Text("Widgets")
            } footer: {
                Text("A widget that’s off stops now and won’t start at login.")
            }

            Section {
                ForEach(Catalog.pack) { w in widgetRow(w) }
            } header: {
                Text("Widget Pack")
            } footer: {
                Text("These run together in one light background app, the Widget Engine. A widget that’s off uses no CPU or memory at all. Try them on and keep what you like.")
            }

            Section("Appearance") {
                Picker("Theme for All Widgets", selection: Binding(
                    get: { hub.allThemes ?? "Mixed" },
                    set: { if $0 != "Mixed" { hub.setThemeForAll($0) } })) {
                    if hub.allThemes == nil { Text("Mixed").tag("Mixed") }
                    ForEach(Catalog.themes, id: \.self) { Text($0).tag($0) }
                }
                Text("The Sky widget keeps its live sky unless you pick a theme it offers as a background.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Desktop") {
                Toggle("Show Widgets on Desktop", isOn: Binding(
                    get: { hub.widgetsShown },
                    set: { on in hub.setForAll("widgetHidden", on ? "0" : "1", stored: !on) }))
                Toggle("Each Widget’s Own Menu Bar Icon", isOn: Binding(
                    get: { hub.widgetIcons },
                    set: { on in hub.setForAll("menuBarIcon", on ? "1" : "0", stored: on, includePack: false) }))
                Text("Turn this off to keep just the grid icon in the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Restart All Widgets") { hub.restartAll() }
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("All Widgets")
    }

    private func widgetRow(_ w: WidgetInfo) -> some View {
                    HStack(spacing: 12) {
                        Badge(w: w)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(w.name).font(.body.weight(.medium))
                            Text(status(w)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Settings") { hub.selection = w.id }
                            .buttonStyle(.borderless)
                        Toggle("", isOn: Binding(get: { hub.enabled.contains(w.id) },
                                                 set: { hub.setEnabled($0, w) }))
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
    }

    private func status(_ w: WidgetInfo) -> String {
        if hub.running.contains(w.id) {
            return hub.bool("widgetHidden", of: w.id, false) ? "Running · hidden" : "Running"
        }
        return hub.enabled.contains(w.id) ? "Starting…" : "Off"
    }
}

struct WidgetPage: View {
    @ObservedObject var hub: Hub
    let w: WidgetInfo

    var body: some View {
        let live = hub.running.contains(w.id)
        Form {
            Section {
                HStack(spacing: 14) {
                    Badge(w: w, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(w.name + " Widget").font(.title3.weight(.semibold))
                        Text(w.summary).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { hub.enabled.contains(w.id) }, set: { hub.setEnabled($0, w) }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .padding(.vertical, 4)
            }

            Section("Settings") {
                ForEach(Array(w.controls.enumerated()), id: \.offset) { _, c in
                    switch c {
                    case let .choice(key, title, options, fallback):
                        Picker(title, selection: Binding(
                            get: { hub.string(key, of: w.id, fallback) },
                            set: { hub.set(key, $0, for: w.id, saveAs: $0) })) {
                            ForEach(options, id: \.self) { Text($0).tag($0) }
                        }
                    case let .toggle(key, title, fallback):
                        Toggle(title, isOn: Binding(
                            get: { hub.bool(key, of: w.id, fallback) },
                            set: { hub.set(key, $0 ? "1" : "0", for: w.id, saveAs: $0) }))
                    case .action: EmptyView()
                    }
                }
                Toggle("Show on Desktop", isOn: Binding(
                    get: { !hub.bool("widgetHidden", of: w.id, false) },
                    set: { hub.set("widgetHidden", $0 ? "0" : "1", for: w.id, saveAs: !$0) }))
                if !w.pack {
                    Toggle("Menu Bar Icon", isOn: Binding(
                        get: { hub.bool("menuBarIcon", of: w.id, true) },
                        set: { hub.set("menuBarIcon", $0 ? "1" : "0", for: w.id, saveAs: $0) }))
                }
            }

            Section("Position") {
                HStack(spacing: 8) {
                    ForEach(Catalog.placements, id: \.self) { p in
                        Button(p) { hub.set("placement", p, for: w.id) }
                            .disabled(!live)
                    }
                }
                .controlSize(.small)
            }

            Section {
                let actions = w.controls.compactMap { c -> (String, String, String)? in
                    if case let .action(key, title, symbol) = c { return (key, title, symbol) }
                    return nil
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(actions, id: \.0) { a in
                        Button { hub.action(a.0, for: w.id) } label: {
                            Label(a.1, systemImage: a.2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(!live)
                    }
                    Button { hub.restart(w) } label: {
                        Label("Restart Widget", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(!hub.enabled.contains(w.id))
                }
            } header: {
                Text("Actions")
            } footer: {
                if !live { Text("Turn the widget on to use these.") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(w.name)
    }
}

// MARK: - App
//
// The Hub is an ordinary app: open it, change things, close it and it quits. (It used to live in the
// menu bar and switch itself between a background app and a Dock app, which left Stage Manager
// unable to hide the desktop. The grid icon in the menu bar now belongs to the Widget Engine.)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let hub = Hub()
    var window: NSWindow!

    func applicationDidFinishLaunching(_ note: Notification) {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Glass Widgets"
        w.contentView = NSHostingView(rootView: HubView(hub: hub))
        w.setFrameAutosaveName("WidgetHubWindow")
        if w.frame.origin == .zero { w.center() }
        window = w
        if Relocator.offerMoveIfNeeded() { return }       // relaunching from Applications
        Relocator.reregisterFromArguments()
        Login.seedWanted()
        Login.setUp()
        if !Login.isOn(Catalog.engine), Login.engine.status != .requiresApproval { Login.set(Catalog.engine, true) }
        hub.refreshStatus()
        Watchdog.schedule(hub)
        TrashWatch.start()
        buildMenu()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) { hub.refreshStatus() }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Hide Glass Widgets", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Glass Widgets", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        winMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        winItem.submenu = winMenu
        main.addItem(winItem)
        NSApp.mainMenu = main
    }
}

@main
@MainActor
enum Main {
    static let delegate = AppDelegate()
    static func main() {
        // `GlassWidgets --login-items` prints each widget's login item status (for troubleshooting).
        if CommandLine.arguments.contains("--login-items") {
            for id in [Catalog.engine] + Catalog.widgets.map(\.id) {
                let s = SMAppService.agent(plistName: "\(id).plist")
                let fallback = MainActor.assumeIsolated { Login.Fallback.installed(id) }
                print(id, ["not registered", "enabled", "requires approval", "not found"][min(3, s.status.rawValue)],
                      fallback ? "(launch agent)" : "")
            }
            exit(0)
        }
        // `GlassWidgets --login-item local.syswidget off` turns one widget's login item on or off.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--login-item"), args.count > i + 2 {
            let id = args[i + 1], on = args[i + 2] == "on"
            let result: String = MainActor.assumeIsolated {
                Login.lastError = nil
                Login.set(id, on)
                if !on { HubLink.send("quit", to: id) }
                return Login.isOn(id) == on ? "ok" : "failed: \(Login.lastError ?? "unknown")"
            }
            print(result)
            exit(0)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }
}
