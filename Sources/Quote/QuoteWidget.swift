// QuoteWidget — a minimal motivational-quote widget that lives on the macOS desktop.
// It sits on the desktop behind every window and types out a fresh quote whenever you
// come back to the desktop, wake, or unlock your Mac.

import AppKit
import AVFoundation
import Combine
import SwiftUI

// MARK: - Settings you may want to tweak

enum Config {
    // Desktop grid, like native widgets: one cell is a Small widget, with 16 pt gaps.
    static let gridCell: CGFloat = 164
    static let gridGap: CGFloat = 16
    static let gridMargin: CGFloat = 16
    static var gridPitch: CGFloat { gridCell + gridGap }

    static let cornerRadius: CGFloat = 22            // same radius at every size, like native widgets
    static let shadowPadding: CGFloat = 24           // room around the card for its shadow
    static let edgeMargin: CGFloat = 36              // distance from screen edges for corner positions
    static let minHiddenSecondsForNewQuote = 2.0     // desktop must be covered this long before a new quote
    static let autoRotateMinutes = 45.0              // "Each Time I Return" mode also rotates while visible
    static let backgroundFPS = 30.0                  // smooth but light on battery

    // Hover controls (fixed size so they stay easy to click at any widget size)
    static let controlSize: CGFloat = 26
    static let controlSpacing: CGFloat = 6
    static let controlInset: CGFloat = 12
    static let controlCount: CGFloat = 4
    static var controlsWidth: CGFloat { controlCount * controlSize + (controlCount - 1) * controlSpacing }
}

// MARK: - Preferences

/// Apple's desktop widget sizes, on the same grid (16 pt gaps): 1×1, 2×1, 2×2 and 4×2.
enum WidgetSize: String, CaseIterable {
    case small = "Small", medium = "Medium", large = "Large", extraLarge = "Extra Large"

    var card: CGSize {
        switch self {
        case .small:      return CGSize(width: 164, height: 164)
        case .medium:     return CGSize(width: 344, height: 164)
        case .large:      return CGSize(width: 344, height: 344)
        case .extraLarge: return CGSize(width: 704, height: 344)
        }
    }
    var grid: String {
        switch self { case .small: "1×1"; case .medium: "2×1"; case .large: "2×2"; case .extraLarge: "4×2" }
    }
    /// Type scale (1 = the original 30 pt quote design).
    var k: CGFloat {
        switch self { case .small: 0.52; case .medium: 0.64; case .large: 0.88; case .extraLarge: 1.05 }
    }
    var padding: CGFloat {
        switch self { case .small: 14; case .medium: 17; case .large: 22; case .extraLarge: 26 }
    }
    var showsDate: Bool { self != .small }

    /// Smallest and largest quote size; the actual size is whatever fills the space best.
    var quoteSizeRange: ClosedRange<CGFloat> {
        switch self {
        case .small:      return 12...22
        case .medium:     return 14...30
        case .large:      return 18...50
        case .extraLarge: return 20...58
        }
    }
    var hasRoomForMark: Bool { self == .extraLarge }      // only size where text leaves the right side empty

    /// The size whose shape is closest to a dragged-out rectangle.
    static func nearest(to s: CGSize) -> WidgetSize {
        allCases.min { a, b in
            func d(_ w: WidgetSize) -> CGFloat {
                abs(log(max(s.width, 40) / w.card.width)) + abs(log(max(s.height, 40) / w.card.height))
            }
            return d(a) < d(b)
        }!
    }
}

enum Theme: String, CaseIterable {
    case dusk = "Dusk", ocean = "Ocean", ember = "Ember", forest = "Forest", mono = "Mono", glass = "Liquid Glass", clearGlass = "Clear Glass"

    var isGlass: Bool { self == .glass || self == .clearGlass }

    var colors: [Color] {
        let hex: [UInt32]
        switch self {
        case .dusk:   hex = [0x0E1430, 0x262B66, 0x4A2F6E, 0x173F5C, 0x6A4C93, 0xC2677D, 0x10233F, 0x3D4E8C, 0xE6A07A]
        case .ocean:  hex = [0x061A2B, 0x0B3A5B, 0x0E5E7A, 0x0A2E4A, 0x1F7A8C, 0x3FB7B0, 0x05223A, 0x1C4E80, 0x7FD1C7]
        case .ember:  hex = [0x1A0B10, 0x4A1424, 0x7A2335, 0x2E0F1C, 0xA63A3A, 0xE0703F, 0x220C14, 0x6B2A3A, 0xF2B36B]
        case .forest: hex = [0x08160F, 0x123524, 0x1F4D35, 0x0D2A1E, 0x2E6B4A, 0x7FA86B, 0x0A1F17, 0x245B45, 0xC9C27A]
        case .mono:   hex = [0x0B0B0D, 0x1C1C20, 0x2A2A30, 0x161619, 0x3A3A42, 0x55555E, 0x101013, 0x26262C, 0x6A6A74]
        case .glass, .clearGlass: hex = []                   // native glass, no gradient
        }
        return hex.map(Color.init(hex:))
    }
}

/// All four are Apple's own system typefaces.
/// Text tones matched to macOS desktop widgets: never pure white.
enum Ink {
    /// A light, slightly cool grey: soft on the eyes but still clearly "white" on dark glass.
    static let tone = Color(red: 0.87, green: 0.87, blue: 0.89)
    static let primary = tone.opacity(0.84)                   // quote
    static let secondary = tone.opacity(0.5)                  // author, date
    static let tertiary = tone.opacity(0.3)                   // dash
}

enum QuoteFont: String, CaseIterable {
    case sfPro = "SF Pro", newYork = "New York", rounded = "SF Rounded", mono = "SF Mono"

    /// Size factor, weight and design shared by SwiftUI (drawing) and AppKit (measuring).
    var spec: (scale: CGFloat, weight: Font.Weight, design: Font.Design) {
        switch self {
        case .sfPro:   return (0.92, .medium, .default)     // the face Apple's own widgets use
        case .newYork: return (1.0, .regular, .serif)
        case .rounded: return (0.95, .medium, .rounded)
        case .mono:    return (0.82, .regular, .monospaced)
        }
    }

    func font(_ size: CGFloat) -> Font {
        .system(size: size * spec.scale, weight: spec.weight, design: spec.design)
    }

    /// SF Pro Display is set slightly tight at large sizes, as Apple does.
    func tracking(_ size: CGFloat) -> CGFloat {
        self == .sfPro ? -0.012 * size : 0
    }
}

enum Rotation: String, CaseIterable {
    case onReturn = "Each Time I Return", hourly = "Every Hour", daily = "Once a Day"
}

enum Pool: String, CaseIterable {
    case all = "All Quotes", favorites = "Favorites Only"
}

/// Tiny helper for enum settings stored in UserDefaults.
func loadPref<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
    T(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? fallback
}

// MARK: - Quotes

struct Quote: Equatable, Identifiable {
    let text: String
    let author: String?
    var id: String { text + "|" + (author ?? "") }
    var line: String { author.map { "\(text) — \($0)" } ?? text }

    static func parse(_ line: String) -> Quote? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "'", with: "\u{2019}")   // typographic apostrophes
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        for sep in [" — ", " – ", " -- ", " - "] {
            if let r = trimmed.range(of: sep, options: .backwards) {
                let text = trimmed[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let author = trimmed[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !text.isEmpty && !author.isEmpty { return Quote(text: text, author: author) }
            }
        }
        return Quote(text: trimmed, author: nil)
    }
}

final class QuoteStore: ObservableObject {
    @Published private(set) var current: Quote
    @Published private(set) var favorites: Set<String> = []
    private(set) var lastChange: Date
    private var bag: [Quote] = []
    private var history: [Quote] = []

    var pool: Pool = loadPref("pool", Pool.all) {
        didSet { UserDefaults.standard.set(pool.rawValue, forKey: "pool"); bag.removeAll() }
    }
    var canGoBack: Bool { !history.isEmpty }

    /// Quotes you chose "Don't Show Again" for (kept in quotes.txt, just skipped).
    @Published private(set) var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hidden") ?? [])
    private(set) var seenCount = UserDefaults.standard.integer(forKey: "seenCount")
    var totalCount: Int { loadAll().count }

    static let folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("QuoteWidget", isDirectory: true)
    static let fileURL = folder.appendingPathComponent("quotes.txt")
    static let favoritesURL = folder.appendingPathComponent("favorites.txt")

    init() {
        current = Quote(text: "Begin.", author: nil)
        lastChange = UserDefaults.standard.object(forKey: "lastChange") as? Date ?? .distantPast
        QuoteStore.seedFileIfNeeded()
        loadFavorites()
        // Pick up where we left off (needed for the hourly / daily modes).
        if let saved = UserDefaults.standard.string(forKey: "currentQuote").flatMap(Quote.parse),
           loadAll().contains(saved) {
            current = saved
        } else {
            next()
        }
    }

    static func seedFileIfNeeded() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: fileURL.path) else { return }
        if let bundled = Bundle.main.url(forResource: "quotes", withExtension: "txt") {
            try? fm.copyItem(at: bundled, to: fileURL)
        } else {
            try? "Do the thing. — You\n".write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    private func loadAll() -> [Quote] {
        guard let raw = try? String(contentsOf: QuoteStore.fileURL, encoding: .utf8) else { return [] }
        return raw.components(separatedBy: .newlines).compactMap(Quote.parse)
    }

    private func set(_ quote: Quote) {
        if quote != current {
            seenCount += 1
            UserDefaults.standard.set(seenCount, forKey: "seenCount")
        }
        current = quote
        lastChange = Date()
        UserDefaults.standard.set(quote.line, forKey: "currentQuote")
        UserDefaults.standard.set(lastChange, forKey: "lastChange")
    }

    /// Shuffle-bag: every quote is shown once before any repeats, and never the same one twice in a row.
    func next() {
        var candidates = loadAll()
        let visible = candidates.filter { !hidden.contains($0.id) }
        if !visible.isEmpty { candidates = visible }
        if pool == .favorites {
            let favs = candidates.filter { favorites.contains($0.id) }
            if !favs.isEmpty { candidates = favs }
        }
        guard !candidates.isEmpty else { return }
        bag.removeAll { !candidates.contains($0) }
        if bag.isEmpty {
            bag = candidates.shuffled()
            if bag.count > 1, bag.last == current { bag.swapAt(0, bag.count - 1) }
        }
        let quote = bag.removeLast()
        if quote != current {
            history.append(current)
            if history.count > 50 { history.removeFirst() }
        }
        set(quote)
    }

    /// Appends a quote to quotes.txt and shows it right away.
    func add(_ quote: Quote) {
        QuoteStore.seedFileIfNeeded()
        var raw = (try? String(contentsOf: QuoteStore.fileURL, encoding: .utf8)) ?? ""
        if !raw.isEmpty && !raw.hasSuffix("\n") { raw += "\n" }
        raw += quote.line + "\n"
        try? raw.write(to: QuoteStore.fileURL, atomically: true, encoding: .utf8)
        hidden.remove(quote.id)
        history.append(current)
        set(quote)
    }

    func hideCurrent() {
        hidden.insert(current.id)
        UserDefaults.standard.set(Array(hidden), forKey: "hidden")
        bag.removeAll { $0 == current }
        next()
    }

    func restoreHidden() {
        hidden.removeAll()
        UserDefaults.standard.removeObject(forKey: "hidden")
        bag.removeAll()
    }

    func previous() {
        guard let quote = history.popLast() else { return }
        bag.append(current)          // so it comes back around
        set(quote)
    }

    // Favorites live in a readable file that uses the same format as quotes.txt.
    private func loadFavorites() {
        let raw = (try? String(contentsOf: QuoteStore.favoritesURL, encoding: .utf8)) ?? ""
        favorites = Set(raw.components(separatedBy: .newlines).compactMap(Quote.parse).map(\.id))
    }

    var isFavorite: Bool { favorites.contains(current.id) }

    @discardableResult
    func toggleFavorite() -> Bool {
        if isFavorite { favorites.remove(current.id) } else { favorites.insert(current.id) }
        let all = loadAll()
        var lines = all.filter { favorites.contains($0.id) }.map(\.line)
        // Keep favorites even if they were removed from quotes.txt
        let known = Set(all.map(\.id))
        let raw = (try? String(contentsOf: QuoteStore.favoritesURL, encoding: .utf8)) ?? ""
        lines += raw.components(separatedBy: .newlines).compactMap(Quote.parse)
            .filter { favorites.contains($0.id) && !known.contains($0.id) }.map(\.line)
        try? (["# Your favorite quotes (♥ in the widget)"] + lines).joined(separator: "\n")
            .write(to: QuoteStore.favoritesURL, atomically: true, encoding: .utf8)
        return isFavorite
    }
}

/// Counts the days in a row you've visited the desktop and seen a quote.
enum Streak {
    static var days: Int { UserDefaults.standard.integer(forKey: "streakDays") }

    /// Records today's visit. Returns the streak if this is the first visit of a new day.
    @discardableResult
    static func recordVisit(_ now: Date = Date()) -> Int? {
        let d = UserDefaults.standard
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        if let last = d.object(forKey: "streakLastDay") as? Date {
            if cal.isDate(last, inSameDayAs: today) { return nil }
            let gap = cal.dateComponents([.day], from: cal.startOfDay(for: last), to: today).day ?? 99
            d.set(gap == 1 ? days + 1 : 1, forKey: "streakDays")
        } else {
            d.set(1, forKey: "streakDays")
        }
        d.set(today, forKey: "streakLastDay")
        return days
    }
}

/// Reads the quote aloud in the best English voice installed.
@MainActor final class Speaker {
    private let synth = AVSpeechSynthesizer()
    var isSpeaking: Bool { synth.isSpeaking }

    func toggle(_ q: Quote) {
        if synth.isSpeaking { synth.stopSpeaking(at: .word); return }
        let text = q.text + (q.author.map { ". \($0)." } ?? "")
        let u = AVSpeechUtterance(string: text)
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) || $0.language.hasPrefix("en") }
        u.voice = voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        u.pitchMultiplier = 0.98
        u.postUtteranceDelay = 0.1
        synth.speak(u)
    }
}

/// A square image of the current quote, for sharing (1080 × 1080).
struct ShareCard: View {
    let quote: Quote
    let theme: Theme
    let font: QuoteFont
    static let side: CGFloat = 1080

    var body: some View {
        let scale = ShareCard.side / WidgetSize.large.card.width
        let fit = QuoteFit.fit(quote.text, font: font, widget: .large)
        let size = fit.size * scale
        let colors = theme.isGlass ? Theme.dusk.colors : theme.colors
        ZStack(alignment: .bottomLeading) {
            MeshGradient(width: 3, height: 3,
                         points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.55, 0.5], [1, 0.55], [0, 1], [0.5, 1], [1, 1]],
                         colors: colors, smoothsColors: true)
            RadialGradient(colors: [.clear, .black.opacity(0.4)], center: .center,
                           startRadius: ShareCard.side * 0.2, endRadius: ShareCard.side * 0.9)
            VStack(alignment: .leading, spacing: 26 * scale / 3) {
                Text(quote.text)
                    .font(font.font(size))
                    .tracking(font.tracking(size))
                    .lineSpacing(QuoteFit.lineSpacing(size))
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let author = quote.author {
                    HStack(spacing: 12 * scale / 2) {
                        Capsule().fill(Ink.tertiary).frame(width: 26 * scale, height: 1.5 * scale)
                        Text(author.uppercased())
                            .font(.system(size: 11.5 * scale, weight: .medium))
                            .tracking(2.2 * scale)
                            .foregroundStyle(Ink.secondary)
                    }
                }
            }
            .padding(22 * scale)
        }
        .frame(width: ShareCard.side, height: ShareCard.side)
    }
}

final class PointerState: ObservableObject {
    @Published var position = CGPoint(x: 0.5, y: 0.5)   // pointer position on the card, 0…1
}

/// Soft shine that follows the pointer; the only view that redraws as the mouse moves.
struct PointerSheen: View {
    @ObservedObject var pointer: PointerState
    let visible: Bool
    let radius: CGFloat

    var body: some View {
        RadialGradient(colors: [.white.opacity(0.05), .clear],
                       center: UnitPoint(x: pointer.position.x, y: pointer.position.y),
                       startRadius: 0, endRadius: radius)
            .blendMode(.plusLighter)
            .opacity(visible ? 1 : 0)
            .animation(.easeInOut(duration: 0.45), value: visible)
            .allowsHitTesting(false)
    }
}

final class WidgetState: ObservableObject {
    @Published var paused = false
    @Published var hovering = false
    let pointer = PointerState()                         // separate, so mouse moves don't redraw the widget
    @Published var toast: String?
    @Published var appeared = false
    @Published var glassTint: NSColor?

    @Published var size: WidgetSize = loadPref("widgetSize", WidgetSize.medium) {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: "widgetSize") }
    }
    @Published var theme: Theme = loadPref("theme", Theme.dusk) {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
    @Published var font: QuoteFont = loadPref("font", QuoteFont.sfPro) {
        didSet { UserDefaults.standard.set(font.rawValue, forKey: "font") }
    }
    @Published var typewriter: Bool = UserDefaults.standard.object(forKey: "typewriter") as? Bool ?? true {
        didSet { UserDefaults.standard.set(typewriter, forKey: "typewriter") }
    }
    @Published var showClock: Bool = UserDefaults.standard.bool(forKey: "showClock") {
        didSet { UserDefaults.standard.set(showClock, forKey: "showClock") }
    }

    var windowSize: CGSize {
        CGSize(width: size.card.width + Config.shadowPadding * 2,
               height: size.card.height + Config.shadowPadding * 2)
    }

    private var toastID = 0
    func flash(_ message: String) {
        toastID += 1
        let id = toastID
        withAnimation(.easeInOut(duration: 0.3)) { toast = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.toastID == id else { return }
            withAnimation(.easeInOut(duration: 0.4)) { self.toast = nil }
        }
    }
}

// MARK: - Backgrounds

struct FlowingBackground: View {
    let colors: [Color]
    let paused: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Config.backgroundFPS, paused: paused)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            MeshGradient(width: 3, height: 3, points: points(t), colors: colors, smoothsColors: true)
                .hueRotation(.degrees(sin(t / 37) * 14))
        }
    }

    private func points(_ t: Double) -> [SIMD2<Float>] {
        func w(_ speed: Double, _ phase: Double, _ amp: Double) -> Float { Float(sin(t * speed + phase) * amp) }
        return [
            [0, 0], [0.5 + w(0.21, 0.0, 0.22), 0], [1, 0],
            [0, 0.5 + w(0.17, 1.3, 0.22)],
            [0.5 + w(0.13, 2.1, 0.20), 0.5 + w(0.11, 0.7, 0.20)],
            [1, 0.5 + w(0.19, 2.8, 0.22)],
            [0, 1], [0.5 + w(0.15, 4.0, 0.22), 1], [1, 1],
        ]
    }
}

/// Apple's native Liquid Glass (the same material as the Dock and menus), refracting your wallpaper.
struct NativeGlass: NSViewRepresentable {
    var cornerRadius: CGFloat
    var clear: Bool
    var tint: NSColor?

    func makeNSView(context: Context) -> NSGlassEffectView {
        let v = NSGlassEffectView()
        configure(v)
        return v
    }

    func updateNSView(_ v: NSGlassEffectView, context: Context) { configure(v) }

    private func configure(_ v: NSGlassEffectView) {
        // Like macOS desktop widgets: clear glass tinted with a deep, saturated version of the
        // wallpaper's own colour. "Clear Glass" uses a lighter tint so more of the wallpaper shows.
        // Only touch properties that changed: re-setting them makes the glass re-render.
        if v.cornerRadius != cornerRadius { v.cornerRadius = cornerRadius }
        if v.style != .clear { v.style = .clear }
        let wanted = (tint ?? WallpaperTint.fallback).withAlphaComponent(clear ? 0.4 : 0.72)
        if v.tintColor != wanted { v.tintColor = wanted }
    }
}

/// Reads the colour of the wallpaper right behind the widget, so the glass can be tinted with it.
enum WallpaperTint {
    // Measured from a native macOS widget over the built-in wallpaper: a deep, fully saturated violet.
    static let fallback = NSColor(hue: 246.0 / 360, saturation: 0.95, brightness: 0.13, alpha: 1)
    private static var cache: (url: URL, image: CGImage)?

    static func color(behind frame: CGRect) -> NSColor? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen),
              // Apple's built-in wallpapers are rendered live, so their file doesn't show what's on screen.
              !url.path.hasPrefix("/System/Library/"),
              let cg = image(at: url) else { return nil }

        // Map the widget's screen rect onto the wallpaper, assuming "Fill Screen" scaling.
        let sw = screen.frame.width, sh = screen.frame.height
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        let scale = max(iw / sw, ih / sh)
        let ox = (iw - sw * scale) / 2, oy = (ih - sh * scale) / 2
        let local = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let r = CGRect(x: local.minX * scale + ox, y: (sh - local.maxY) * scale + oy,
                       width: local.width * scale, height: local.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
        guard !r.isEmpty, let crop = cg.cropping(to: r) else { return nil }

        // Average colour = the crop drawn into a single pixel.
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let avg = NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255,
                          blue: CGFloat(px[2]) / 255, alpha: 1)

        // Deep and rich, like the native widgets: keep the hue, boost saturation, drop brightness.
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        avg.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        if sat < 0.06 { return NSColor(white: 0.08, alpha: 1) }         // grey wallpaper → neutral glass
        return NSColor(hue: h, saturation: min(1, sat * 2 + 0.35), brightness: 0.13, alpha: 1)
    }

    private static func image(at url: URL) -> CGImage? {
        if let cache, cache.url == url { return cache.image }
        guard let img = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        cache = (url, img)
        return img
    }
}

/// Picks the largest quote size that still fits, so short quotes fill big widgets and long ones still fit small ones.
enum QuoteFit {
    struct Result: Equatable {
        let size: CGFloat        // nominal size passed to QuoteFont.font(_:)
        let fill: CGFloat        // how much of the available height the quote uses at that size (0…1)
    }

    private static var cache: [String: Result] = [:]

    static func lineSpacing(_ size: CGFloat) -> CGFloat { size * 0.17 }

    static func fit(_ text: String, font: QuoteFont, widget: WidgetSize) -> Result {
        let key = "\(widget.rawValue)|\(font.rawValue)|\(text)"
        if let hit = cache[key] { return hit }

        let k = widget.k
        let width = widget.card.width - widget.padding * 2
        let dateHeight: CGFloat = widget.showsDate ? max(9.5, 11 * k) * 1.3 : 0
        let authorHeight: CGFloat = max(9, 11.5 * k) * 1.3
        let available = widget.card.height - widget.padding * 2 - dateHeight - 10 * k - 18 * k - authorHeight
        let budget = available * 0.92

        var size = widget.quoteSizeRange.upperBound
        while size > widget.quoteSizeRange.lowerBound, height(text, font, size, width) > budget {
            size -= 1
        }
        let result = Result(size: size, fill: min(1, height(text, font, size, width) / available))
        if cache.count > 400 { cache.removeAll() }
        cache[key] = result
        return result
    }

    private static func height(_ text: String, _ font: QuoteFont, _ size: CGFloat, _ width: CGFloat) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing(size)
        let s = NSAttributedString(string: text,
                                   attributes: [.font: nsFont(font, size), .paragraphStyle: style])
        return s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
    }

    /// AppKit twin of QuoteFont.font(_:), for measuring.
    private static func nsFont(_ font: QuoteFont, _ size: CGFloat) -> NSFont {
        let (s, weight, design): (CGFloat, NSFont.Weight, NSFontDescriptor.SystemDesign) = {
            switch font {
            case .sfPro:   return (size * 0.92, .medium, .default)
            case .newYork: return (size, .regular, .serif)
            case .rounded: return (size * 0.95, .medium, .rounded)
            case .mono:    return (size * 0.82, .regular, .monospaced)
            }
        }()
        let base = NSFont.systemFont(ofSize: s, weight: weight)
        guard let d = base.fontDescriptor.withDesign(design) else { return base }
        return NSFont(descriptor: d, size: s) ?? base
    }
}

// MARK: - Widget

struct WidgetView: View {
    @ObservedObject var store: QuoteStore
    @ObservedObject var state: WidgetState
    @ObservedObject var typer: TypewriterModel

    var body: some View {
        let k = state.size.k
        let shape = RoundedRectangle(cornerRadius: Config.cornerRadius, style: .continuous)

        ZStack {
            if state.theme.isGlass {
                NativeGlass(cornerRadius: Config.cornerRadius, clear: state.theme == .clearGlass,
                            tint: state.glassTint)
                if state.theme == .clearGlass {
                    // Lighter tint needs a little help behind the text on bright wallpapers.
                    LinearGradient(colors: [.clear, .black.opacity(0.2)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            } else {
                FlowingBackground(colors: state.theme.colors, paused: state.paused)
                RadialGradient(colors: [.clear, .black.opacity(0.35)],
                               center: .center, startRadius: 60 * k, endRadius: 420 * k)
            }

            // Glass sheen that follows your pointer
            PointerSheen(pointer: state.pointer, visible: state.hovering, radius: 240 * k)

            // A big, faint quotation mark when a short quote leaves real room (Large / Extra Large only).
            if state.size.hasRoomForMark && fit.fill < 0.7 {
                // As an overlay on an empty view, so the huge glyph can never affect the layout.
                Color.clear.overlay(alignment: .topTrailing) {
                    Text("\u{201C}")
                        .font(.system(size: state.size.card.height * 1.15, weight: .regular, design: .serif))
                        .foregroundStyle(.white.opacity(0.06))
                        .fixedSize()
                        .padding(.trailing, state.size.padding * 1.4)
                        .offset(y: -state.size.card.height * 0.07)
                }
                    .opacity(typer.textOpacity)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            content(k)
                .padding(state.size.padding)
                .id(state.size)                       // new size → the text crossfades in at its new size
                .transition(.opacity)
        }
        .frame(width: state.size.card.width, height: state.size.card.height)
        .clipShape(shape)
        .overlay(NativeEdge(radius: Config.cornerRadius, bright: state.hovering))
        .overlay(alignment: .topTrailing) { controls }
        .overlay(alignment: .bottomTrailing) {
            ResizeGrip()
                .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 12, height: 12)
                .padding(9)
                .opacity(state.hovering ? 1 : 0)
                .animation(.easeInOut(duration: 0.25), value: state.hovering)
        }
        // Native widgets sit almost flat on the desktop: just a tight contact shadow.
        .shadow(color: .black.opacity(state.hovering ? 0.3 : 0.2), radius: state.hovering ? 6 : 3,
                y: state.hovering ? 2 : 1)
        .animation(.easeInOut(duration: 0.45), value: state.hovering)
        .opacity(state.appeared ? 1 : 0)
        .padding(Config.shadowPadding)
    }

    /// Size locked in for the quote on screen.
    private var fit: QuoteFit.Result { typer.fit }

    private func content(_ k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.size.showsDate {
                header(k)
            }
            Spacer(minLength: 10 * k)
            TypewriterQuote(model: typer, isFavorite: store.isFavorite, k: k, font: state.font,
                            quoteSize: fit.size, paused: state.paused)
                .shadow(color: .black.opacity(0.12), radius: 8 * k, y: 1 * k)   // barely-there, like native widgets
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func header(_ k: CGFloat) -> some View {
        TimelineView(.everyMinute) { ctx in
            let date = state.showClock
                ? ctx.date.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
                : ctx.date.formatted(.dateTime.weekday(.wide).month(.wide).day())
            let label = (state.toast ?? date).uppercased()
            Text(label)
                .font(.system(size: max(9.5, 11 * k), weight: .semibold))
                .tracking(max(1.6, 2.6 * k))
                .foregroundStyle(state.toast == nil ? Ink.secondary : Ink.tone.opacity(0.78))
                .lineLimit(1)
                .id(label)
                .transition(.opacity.combined(with: .offset(y: 3 * k)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, state.hovering ? Config.controlsWidth + Config.controlInset : 0)
        }
    }

    /// Liquid Glass buttons that float in when you hover. They are only in the view while hovering,
    /// so the glass circles and their icons always appear, move and disappear together.
    private var controls: some View {
        GlassEffectContainer(spacing: Config.controlSpacing) {
            HStack(spacing: Config.controlSpacing) {
                if state.hovering {
                    control("chevron.left", index: 0, dimmed: !store.canGoBack) { store.previous() }
                    control(store.isFavorite ? "heart.fill" : "heart", index: 1) {
                        let on = store.toggleFavorite()
                        state.flash(on ? "Added to favorites" : "Removed from favorites")
                    }
                    control("doc.on.doc", index: 2) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(store.current.line, forType: .string)
                        state.flash("Copied to clipboard")
                    }
                    control("chevron.right", index: 3) { store.next() }
                }
            }
        }
        .frame(width: Config.controlsWidth, height: Config.controlSize, alignment: .trailing)
        .padding(Config.controlInset)
        .animation(.spring(duration: 0.45, bounce: 0.25), value: state.hovering)
    }

    private func control(_ symbol: String, index: Int, dimmed: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.tone.opacity(dimmed ? 0.35 : 0.85))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Config.controlSize, height: Config.controlSize, alignment: .center)
                .contentShape(Circle())
                .glassEffect(.regular.tint(.white.opacity(0.06)).interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .frame(width: Config.controlSize, height: Config.controlSize)
        .transition(.opacity.combined(with: .scale(scale: 0.6))
            .animation(.spring(duration: 0.45, bounce: 0.3).delay(Double(index) * 0.04)))
    }
}

/// The crisp edge of a native macOS widget: a dark hairline outline, a 1 pt specular line that is
/// brightest along the top and bottom, and a soft inner glow a few points deep from those edges.
struct NativeEdge: View {
    let radius: CGFloat
    let bright: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.white.opacity(0.035), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .white.opacity(0.025)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
            }
            .clipShape(shape)
            .blendMode(.plusLighter)

            shape.inset(by: 0.5).stroke(
                LinearGradient(stops: [
                    .init(color: .white.opacity(bright ? 0.32 : 0.24), location: 0),
                    .init(color: .white.opacity(0.06), location: 0.12),
                    .init(color: .white.opacity(0.03), location: 0.5),
                    .init(color: .white.opacity(0.06), location: 0.88),
                    .init(color: .white.opacity(bright ? 0.28 : 0.2), location: 1),
                ], startPoint: .top, endPoint: .bottom),
                lineWidth: 1)

            shape.inset(by: -0.5).stroke(.black.opacity(0.5), lineWidth: 1)
        }
        .animation(.easeInOut(duration: 0.45), value: bright)
        .allowsHitTesting(false)
    }
}

/// The bright, uneven edge that makes the card read as a pane of glass.
struct GlassRim: View {
    let shape: RoundedRectangle
    let bright: Bool
    var subtle = false          // the fine hairline edge of native widgets

    var body: some View {
        let m: Double = subtle ? 0.5 : 1
        shape.strokeBorder(
            LinearGradient(stops: [
                .init(color: .white.opacity((bright ? 0.55 : 0.38) * m), location: 0),
                .init(color: .white.opacity(subtle ? 0.1 : 0.06), location: 0.45),
                .init(color: .white.opacity(subtle ? 0.08 : 0.04), location: 0.6),
                .init(color: .white.opacity((bright ? 0.32 : 0.2) * m), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: subtle ? 1 : 1.2)
        .animation(.easeInOut(duration: 0.45), value: bright)
        .allowsHitTesting(false)
    }
}

/// The timing of one typewriter run, worked out once per quote: when each letter appears.
struct TypingRun: Equatable {
    static let perChar = 0.034          // steady rhythm, no random jitter
    static let letterFade = 0.10        // each letter fades in rather than popping
    static let blinkTime = 2.4          // caret blinks this long after typing…
    static let caretFade = 0.5          // …then fades away

    let start: Date
    let reveal: [Double]                // seconds after `start` when each letter begins to appear

    init(text: String, start: Date) {
        self.start = start
        var t = 0.0
        reveal = text.map { c in
            defer { t += TypingRun.perChar + (".!?".contains(c) ? 0.22 : ",;:—–".contains(c) ? 0.1 : 0) }
            return t
        }
    }

    var typedEnd: Double { (reveal.last ?? 0) + TypingRun.letterFade }
    var end: Double { typedEnd + TypingRun.blinkTime + TypingRun.caretFade }
}

/// Drives the typewriter. It only publishes a handful of times per quote (start, author, done);
/// the per-frame letter animation happens inside the quote text's own TimelineView.
@MainActor
final class TypewriterModel: ObservableObject {
    @Published private(set) var shown: Quote?
    @Published private(set) var textOpacity = 1.0
    @Published private(set) var authorVisible = false
    @Published private(set) var run: TypingRun?          // nil = quote shown in full, nothing animating
    /// Text size for the quote on screen, decided once from its full length before typing starts.
    @Published private(set) var fit = QuoteFit.Result(size: 20, fill: 1)
    /// Measures a quote for the current widget size and font (set by the app delegate).
    var measure: ((String) -> QuoteFit.Result)?
    private var task: Task<Void, Never>?

    /// Re-measure the current quote (after a widget size or font change).
    func refit() {
        guard let q = shown, let measure else { return }
        let f = measure(q.text)
        if f != fit { fit = f }
    }

    func show(_ q: Quote, typewriter: Bool) {
        guard q != shown || task == nil else { return }
        task?.cancel()
        task = Task { [weak self] in await self?.play(q, typewriter: typewriter) }
    }

    private func pause(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(for: .seconds(seconds)); return true } catch { return false }
    }

    private func play(_ q: Quote, typewriter: Bool) async {
        if shown != nil, shown != q {
            withAnimation(.easeIn(duration: 0.28)) { textOpacity = 0; authorVisible = false }
            guard await pause(0.3) else { return }
        }

        // Read the whole quote first and settle its size; it never changes while typing.
        let locked = measure?(q.text) ?? fit

        if !typewriter || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            run = nil
            fit = locked
            shown = q
            textOpacity = 0
            withAnimation(.easeOut(duration: 0.8)) { textOpacity = 1 }
            withAnimation(.easeOut(duration: 0.8).delay(0.3)) { authorVisible = true }
            return
        }

        let r = TypingRun(text: q.text, start: Date().addingTimeInterval(0.15))
        fit = locked
        run = r
        shown = q
        textOpacity = 1
        guard await pause(0.15 + r.typedEnd) else { return }
        withAnimation(.easeOut(duration: 0.6)) { authorVisible = true }
        guard await pause(r.end - r.typedEnd) else { return }
        run = nil                                         // static from here on: no more frames
    }
}

struct TypewriterQuote: View {
    @ObservedObject var model: TypewriterModel
    let isFavorite: Bool
    let k: CGFloat
    let font: QuoteFont
    let quoteSize: CGFloat
    let paused: Bool

    var body: some View {
        if let q = model.shown {
            VStack(alignment: .leading, spacing: 18 * k) {
                Group {
                    if let run = model.run {
                        TimelineView(.animation(minimumInterval: 1 / 60, paused: paused)) { ctx in
                            quoteText(q, run: run, t: ctx.date.timeIntervalSince(run.start))
                        }
                    } else {
                        quoteText(q, run: nil, t: 0)
                    }
                }
                .opacity(model.textOpacity)

                if q.author != nil || isFavorite {
                    HStack(spacing: k < 0.6 ? 7 : 12 * k) {
                        Capsule().fill(Ink.tertiary)
                            .frame(width: model.authorVisible ? (k < 0.6 ? 12 : 26 * k) : 0, height: max(1, 1.5 * k))
                        if let author = q.author {
                            Text(author.uppercased())
                                .font(.system(size: max(9, 11.5 * k), weight: .medium))
                                .tracking(max(1.4, 2.2 * k))
                                .foregroundStyle(Ink.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        Image(systemName: "heart.fill")
                            .font(.system(size: max(8, 9 * k)))
                            .foregroundStyle(Ink.tone.opacity(0.6))
                            .scaleEffect(isFavorite ? 1 : 0.2)
                            .opacity(isFavorite ? 1 : 0)
                            .animation(.spring(duration: 0.4, bounce: 0.55), value: isFavorite)
                    }
                    .opacity(model.authorVisible ? 1 : 0)
                    .offset(y: model.authorVisible ? 0 : 6 * k)
                }
            }
        }
    }

    private func quoteText(_ q: Quote, run: TypingRun?, t: Double) -> some View {
        Text(q.text)
            .foregroundStyle(Ink.primary)
            .font(font.font(quoteSize))
            .tracking(font.tracking(quoteSize))
            .lineSpacing(QuoteFit.lineSpacing(quoteSize))
            .fixedSize(horizontal: false, vertical: true)   // always its full, final height
            .textRenderer(TypingRenderer(run: run, t: t, caretWidth: max(1.5, quoteSize * 0.055)))
    }
}

/// Draws the quote for the typewriter. The text is always laid out in full (so line breaks and
/// size can never change mid-typing); this only decides how visible each letter is, and paints
/// the caret just after the newest letter. The caret is not a character, so it can't split words.
struct TypingRenderer: TextRenderer {
    let run: TypingRun?
    let t: Double
    let caretWidth: CGFloat

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        guard let run else {
            for line in layout { ctx.draw(line) }
            return
        }

        var index = 0
        var caretAnchor: (x: CGFloat, line: Text.Layout.Line)?
        var firstAnchor: (x: CGFloat, line: Text.Layout.Line)?

        for line in layout {
            for glyphRun in line {
                for slice in glyphRun {
                    let rect = slice.typographicBounds.rect
                    if firstAnchor == nil { firstAnchor = (rect.minX, line) }
                    let start = index < run.reveal.count ? run.reveal[index] : (run.reveal.last ?? 0)
                    let alpha = min(1, max(0, (t - start) / TypingRun.letterFade))
                    if alpha > 0 {
                        var c = ctx
                        c.opacity = alpha
                        c.draw(slice)
                    }
                    if alpha >= 0.35 { caretAnchor = (rect.maxX, line) }   // caret follows the letter you can see
                    index += 1
                }
            }
        }

        // Caret: steady while typing, then a soft blink, then it fades out.
        let after = t - run.typedEnd
        let caretAlpha: Double
        if after < 0 { caretAlpha = 0.85 }
        else if after < TypingRun.blinkTime { caretAlpha = 0.85 * (0.5 + 0.5 * cos(after * .pi / 0.45)) }
        else { caretAlpha = 0.85 * max(0, 1 - (after - TypingRun.blinkTime) / TypingRun.caretFade) * 0.5 }

        guard caretAlpha > 0.01, let anchor = caretAnchor ?? firstAnchor else { return }
        let bounds = anchor.line.typographicBounds
        let top = bounds.rect.minY + bounds.ascent * 0.08
        let height = bounds.ascent * 0.95 + bounds.descent * 0.55
        let x = anchor.x + (caretAnchor == nil ? 0 : caretWidth * 0.8)
        let caret = CGRect(x: x, y: top, width: caretWidth, height: height)
        ctx.fill(Path(roundedRect: caret, cornerRadius: caretWidth / 2), with: .color(Ink.tone.opacity(caretAlpha * 0.8)))
    }
}

/// Two short diagonal strokes in the corner, shown on hover, hinting "drag here to resize".
struct ResizeGrip: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.move(to: CGPoint(x: r.maxX, y: r.midY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        return p
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Placement

enum Placement: String, CaseIterable {
    case center = "Center", topLeft = "Top Left", topRight = "Top Right",
         bottomLeft = "Bottom Left", bottomRight = "Bottom Right"

    func origin(for size: CGSize, in f: CGRect) -> CGPoint {
        let m = Config.edgeMargin - Config.shadowPadding
        switch self {
        case .center:      return CGPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2 + f.height * 0.08)
        case .topLeft:     return CGPoint(x: f.minX + m, y: f.maxY - size.height - m)
        case .topRight:    return CGPoint(x: f.maxX - size.width - m, y: f.maxY - size.height - m)
        case .bottomLeft:  return CGPoint(x: f.minX + m, y: f.minY + m)
        case .bottomRight: return CGPoint(x: f.maxX - size.width - m, y: f.minY + m)
        }
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = QuoteStore()
    let state = WidgetState()
    let typer = TypewriterModel()
    var subscriptions = Set<AnyCancellable>()
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var hiddenSince: Date?
    var tickTimer: Timer?
    var resizeStartCard = CGSize.zero
    var dragTarget: CGPoint?
    var others: [CGRect]?                         // other widgets' cards, cached during a drag
    var rotation: Rotation = loadPref("rotation", Rotation.onReturn) {
        didSet { UserDefaults.standard.set(rotation.rawValue, forKey: "rotation") }
    }


    let speaker = Speaker()

    func applicationDidFinishLaunching(_ note: Notification) {
        Streak.recordVisit()
        if rotation == .onReturn { store.next() } else { rotateIfDue() }
        makeWindow()
        makeMenuBarItem()
        observeSystem()
        connectHub()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, !self.state.paused else { return }
            self.rotateIfDue()
        }
    }

    // MARK: Window

    private func makeWindow() {
        window = SnapWindow(contentRect: CGRect(origin: .zero, size: state.windowSize),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = false
        // On the desktop, above the icon layer (so it can be dragged) but below every normal window.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        // On every desktop, but hidden by Mission Control (like native widgets) instead of
        // staying frozen on screen, which is what .stationary did.
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]

        let host = DragHostingView(rootView: WidgetView(store: store, state: state, typer: typer))
        host.onDoubleClick = { [weak self] in self?.store.next() }
        host.onHover = { [weak self] inside in self?.state.hovering = inside }
        host.onMouseMove = { [weak self] p in self?.trackPointer(p) }
        host.isResizeZone = { [weak self] p in self?.isInResizeCorner(p) ?? false }
        host.isControlZone = { [weak self] p in self?.isInControls(p) ?? false }
        // While dragging, the widget hops between grid slots (like native widgets), never in-between.
        host.onDrag = { [weak self] freeOrigin in
            guard let self else { return }
            let target = self.snapped(freeOrigin)
            if target != self.dragTarget {
                self.dragTarget = target
                // Synchronous animated hop (see SnapWindow), which works inside the drag loop.
                self.window.setFrame(CGRect(origin: target, size: self.window.frame.size), display: true, animate: true)
            }
        }
        host.onDragBegin = { [weak self] in
            self?.dragTarget = nil
            self?.others = self?.otherWidgetCards()
        }
        host.onResizeEnd = { [weak self] in
            guard let self else { return }
            self.glide(to: self.snapped(self.window.frame.origin))
            self.others = nil
        }
        host.onResizeBegin = { [weak self] in
            guard let self else { return }
            self.resizeStartCard = self.state.size.card
            self.others = self.otherWidgetCards()
        }
        host.onResize = { [weak self] dx, dy in
            // Snap to whichever widget size is closest to the rectangle being dragged out.
            guard let self else { return }
            let wanted = CGSize(width: self.resizeStartCard.width + dx, height: self.resizeStartCard.height + dy)
            self.setSize(WidgetSize.nearest(to: wanted))
        }
        window.contentView = host
        position()
        window.orderFrontRegardless()

        // Entrance: fade the card in, then type the first quote; type every new quote after that.
        withAnimation(.easeOut(duration: 0.9)) { state.appeared = true }
        typer.measure = { [weak self] text in
            guard let self else { return QuoteFit.Result(size: 20, fill: 1) }
            return QuoteFit.fit(text, font: self.state.font, widget: self.state.size)
        }
        // A new widget size or font re-measures the quote (after the new value is stored).
        Publishers.Merge(state.$size.map { _ in () }, state.$font.map { _ in () })
            .dropFirst(2)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.typer.refit() } }
            .store(in: &subscriptions)
        typer.show(store.current, typewriter: state.typewriter)
        store.$current.dropFirst().removeDuplicates()
            .sink { [weak self] q in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.typer.show(q, typewriter: self.state.typewriter)
                }
            }
            .store(in: &subscriptions)

        // Remember wherever the widget ends up (dragged, resized or picked from the menu).
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification,
                                               object: window, queue: .main) { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromPoint(self.window.frame.origin), forKey: "origin")
            self.scheduleTintRefresh()
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                                               object: window, queue: .main) { [weak self] _ in
            self?.scheduleTintRefresh()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.scheduleTintRefresh()
        }
        refreshTint()
    }

    private var tintWork: DispatchWorkItem?

    private func scheduleTintRefresh() {
        tintWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshTint() }
        tintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func refreshTint() {
        let pad = Config.shadowPadding
        let card = window.frame.insetBy(dx: pad, dy: pad)
        let tint = WallpaperTint.color(behind: card)
        if tint != state.glassTint { state.glassTint = tint }
    }

    private func position() {
        if let raw = UserDefaults.standard.string(forKey: "origin") {
            let origin = NSPointFromString(raw)
            let frame = CGRect(origin: origin, size: window.frame.size)
            if NSScreen.screens.contains(where: {
                let i = $0.visibleFrame.intersection(frame)
                return i.width > 120 && i.height > 120
            }) {
                window.setFrameOrigin(snapped(origin))
                return
            }
        }
        guard let screen = NSScreen.screens.first else { return }
        window.setFrameOrigin(snapped(Placement.center.origin(for: window.frame.size, in: screen.visibleFrame)))
    }

    /// Cards of the other desktop widgets (QuoteWidget, another NetWidget), so this one never lands on them.
    func otherWidgetCards() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
              let mainHeight = NSScreen.screens.first?.frame.height else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let layer = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        let pad = Config.shadowPadding
        return list.compactMap { w in
            // Matched by bundle ID: window owner names are the apps' display names, which can change.
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  ["local.quotewidget", "local.netwidget", "local.clockwidget", "local.skywidget", "local.syswidget", "local.widgetengine"].contains(id),
                  (w[kCGWindowLayer as String] as? Int) == layer,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 150, r.height > 150 else { return nil }
            return CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
                .insetBy(dx: pad, dy: pad)
        }
    }

    /// Nearest free grid slot: on the desktop grid, fully on screen, and not on top of another widget.
    func snapped(_ windowOrigin: CGPoint) -> CGPoint {
        let pad = Config.shadowPadding
        let card = CGRect(origin: CGPoint(x: windowOrigin.x + pad, y: windowOrigin.y + pad), size: state.size.card)
        let center = CGPoint(x: card.midX, y: card.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                ?? NSScreen.screens.min(by: { a, b in
                    hypot(a.frame.midX - center.x, a.frame.midY - center.y)
                        < hypot(b.frame.midX - center.x, b.frame.midY - center.y) })
        else { return windowOrigin }
        let f = screen.visibleFrame, m = Config.gridMargin, pitch = Config.gridPitch

        let maxCol = Int(max(0, floor((f.width - 2 * m - card.width) / pitch)))
        let maxRow = Int(max(0, floor((f.height - 2 * m - card.height) / pitch)))
        let wantCol = min(max(0, Int(((card.minX - f.minX - m) / pitch).rounded())), maxCol)
        let wantRow = min(max(0, Int(((f.maxY - m - card.maxY) / pitch).rounded())), maxRow)

        func slot(_ c: Int, _ r: Int) -> CGRect {
            CGRect(x: f.minX + m + CGFloat(c) * pitch,
                   y: f.maxY - m - CGFloat(r) * pitch - card.height, width: card.width, height: card.height)
        }
        let blockers = (others ?? otherWidgetCards()).map { $0.insetBy(dx: 2, dy: 2) }
        func free(_ c: Int, _ r: Int) -> Bool { !blockers.contains { $0.intersects(slot(c, r)) } }

        var best = (wantCol, wantRow)
        if !free(wantCol, wantRow) {
            var bestDist = Int.max
            for c in 0...maxCol { for r in 0...maxRow where free(c, r) {
                let d = (c - wantCol) * (c - wantCol) + (r - wantRow) * (r - wantRow)
                if d < bestDist { bestDist = d; best = (c, r) }
            } }
        }
        let s = slot(best.0, best.1)
        return CGPoint(x: s.minX - pad, y: s.minY - pad)
    }

    /// Glide the window to a grid slot.
    func glide(to origin: CGPoint, duration: Double = 0.22) {
        guard origin != window.frame.origin else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrameOrigin(origin)
        }
    }

    /// Card rectangle in window coordinates (origin bottom-left).
    private var cardRect: CGRect {
        let pad = Config.shadowPadding
        return window.contentView?.bounds.insetBy(dx: pad, dy: pad) ?? .zero
    }

    func isInResizeCorner(_ p: NSPoint) -> Bool {
        let c = cardRect, zone: CGFloat = 26
        return p.x > c.maxX - zone && p.x < c.maxX + 6 && p.y > c.minY - 6 && p.y < c.minY + zone
    }

    func isInControls(_ p: NSPoint) -> Bool {
        guard state.hovering else { return false }
        let c = cardRect
        let r = CGRect(x: c.maxX - Config.controlInset - Config.controlsWidth,
                       y: c.maxY - Config.controlInset - Config.controlSize,
                       width: Config.controlsWidth, height: Config.controlSize).insetBy(dx: -4, dy: -4)
        return r.contains(p)
    }

    private func trackPointer(_ p: NSPoint) {
        let c = cardRect
        guard c.width > 0 else { return }
        state.pointer.position = CGPoint(x: (p.x - c.minX) / c.width, y: 1 - (p.y - c.minY) / c.height)
    }

    /// Switch to one of the fixed widget sizes, keeping the top-left corner where it is.
    func setSize(_ newSize: WidgetSize) {
        guard newSize != state.size || window.frame.size != state.windowSize else { return }
        let topLeft = CGPoint(x: window.frame.minX, y: window.frame.maxY)
        withAnimation(.easeInOut(duration: 0.25)) { state.size = newSize }
        let size = state.windowSize
        window.setFrame(CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height),
                        display: true)
    }

    // MARK: When to show a new quote

    private func observeSystem() {
        // "Coming back to the desktop": the widget goes from covered to uncovered.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                               object: window, queue: .main) { [weak self] _ in
            self?.occlusionChanged()
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.returned() }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"),
                                                            object: nil, queue: .main) { [weak self] _ in
            self?.returned()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.position()
        }
    }

    private func occlusionChanged() {
        let visible = window.occlusionState.contains(.visible)
        state.paused = !visible                       // no animation work while nobody can see it
        if visible {
            if let since = hiddenSince, Date().timeIntervalSince(since) >= Config.minHiddenSecondsForNewQuote {
                returned()
            }
            hiddenSince = nil
        } else if hiddenSince == nil {
            hiddenSince = Date()
            state.hovering = false
        }
    }

    private func returned() {
        if rotation == .onReturn { store.next() } else { rotateIfDue() }
        if let days = Streak.recordVisit(), days > 1 {
            // First visit of a new day: a small nod once the quote has typed in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                self?.state.flash("Day \(days) in a row")
            }
        }
    }

    private func rotateIfDue() {
        let now = Date()
        switch rotation {
        case .onReturn:
            if now.timeIntervalSince(store.lastChange) >= Config.autoRotateMinutes * 60 { store.next() }
        case .hourly:
            if now.timeIntervalSince(store.lastChange) >= 3600 { store.next() }
        case .daily:
            if !Calendar.current.isDate(store.lastChange, inSameDayAs: now) { store.next() }
        }
    }

    // MARK: Widget Hub

    /// Commands from the Widget Hub run through the same code as this widget's own menu.
    private func connectHub() {
        HubLink.listen { [weak self] key, value in self?.hub(key, value) }
        statusItem.isVisible = UserDefaults.standard.object(forKey: "menuBarIcon") as? Bool ?? true
        if UserDefaults.standard.bool(forKey: "widgetHidden") { window.orderOut(nil) }
    }

    private func hubItem(_ value: String) -> NSMenuItem {
        let i = NSMenuItem()
        i.representedObject = value
        return i
    }

    func hub(_ key: String, _ value: String) {
        let on = value == "1"
        switch key {
        case "menuBarIcon":
            UserDefaults.standard.set(on, forKey: key)
            statusItem.isVisible = on
        case "widgetHidden":
            UserDefaults.standard.set(on, forKey: key)
            if on { window.orderOut(nil) } else { window.orderFrontRegardless() }
        case "widgetSize": setSizePreset(hubItem(value))
        case "placement": setPlacement(hubItem(value))
        case "quit": NSApp.terminate(nil)
        case "theme": setTheme(hubItem(value))
        case "font": setFont(hubItem(value))
        case "rotation": setRotation(hubItem(value))
        case "pool": setPool(hubItem(value))
        case "typewriter": state.typewriter = on
        case "showClock": withAnimation { state.showClock = on }
        case "next": nextQuote()
        case "previous": previousQuote()
        case "readAloud": readAloud()
        case "addQuote": addQuote()
        case "editQuotes": editQuotes()
        case "share": shareImage()
        case "restoreHidden": restoreHidden()
        default: break
        }
    }

    // MARK: Menu bar

    private func makeMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "quote.opening", accessibilityDescription: "Quote Widget")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector?, key: String = "", value: Any? = nil,
                      on: Bool = false, enabled: Bool = true) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        i.representedObject = value
        i.state = on ? .on : .off
        i.isEnabled = enabled
        return i
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu()
        m.autoenablesItems = false
        items.forEach(m.addItem)
        i.submenu = m
        return i
    }

    /// Rebuilt every time it opens, so ticks and labels are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        let stats = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let streak = Streak.days
        stats.attributedTitle = NSAttributedString(
            string: "\(streak) day\(streak == 1 ? "" : "s") in a row  ·  \(store.seenCount) seen  ·  \(store.favorites.count) ♥",
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor])
        stats.isEnabled = false
        menu.addItem(stats)
        menu.addItem(.separator())

        menu.addItem(item("Next Quote", #selector(nextQuote), key: "n"))
        menu.addItem(item("Previous Quote", #selector(previousQuote), key: "p", enabled: store.canGoBack))
        menu.addItem(item("Copy Quote", #selector(copyQuote), key: "c"))
        menu.addItem(item(store.isFavorite ? "Remove from Favorites" : "Add to Favorites", #selector(toggleFavorite), key: "f"))
        menu.addItem(item(speaker.isSpeaking ? "Stop Reading" : "Read Aloud", #selector(readAloud), key: "r"))
        menu.addItem(item("Share as Image", #selector(shareImage), key: "s"))
        menu.addItem(item("Don\u{2019}t Show This Quote Again", #selector(hideQuote)))
        menu.addItem(.separator())

        menu.addItem(item("Add Quote\u{2026}", #selector(addQuote), key: "a"))
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        menu.addItem(item("Add Quote from Clipboard", #selector(addFromClipboard),
                          enabled: !clip.isEmpty && clip.count < 400))
        menu.addItem(.separator())

        menu.addItem(submenu("Theme", Theme.allCases.map {
            item($0.rawValue, #selector(setTheme(_:)), value: $0.rawValue, on: state.theme == $0)
        }))
        menu.addItem(submenu("Font", QuoteFont.allCases.map {
            item($0.rawValue, #selector(setFont(_:)), value: $0.rawValue, on: state.font == $0)
        }))
        menu.addItem(submenu("Size", WidgetSize.allCases.map {
            item("\($0.rawValue)  (\($0.grid))", #selector(setSizePreset(_:)), value: $0.rawValue, on: state.size == $0)
        }))
        let screenFrame = NSScreen.screens.first?.visibleFrame ?? .zero
        menu.addItem(submenu("Position", Placement.allCases.map { p in
            let o = snapped(p.origin(for: window.frame.size, in: screenFrame))
            let here = window.frame.origin
            return item(p.rawValue, #selector(setPlacement(_:)), value: p.rawValue,
                        on: abs(o.x - here.x) < 2 && abs(o.y - here.y) < 2)
        }))
        menu.addItem(.separator())

        menu.addItem(submenu("New Quote", Rotation.allCases.map {
            item($0.rawValue, #selector(setRotation(_:)), value: $0.rawValue, on: rotation == $0)
        }))
        menu.addItem(submenu("Show", Pool.allCases.map {
            item($0.rawValue, #selector(setPool(_:)), value: $0.rawValue, on: store.pool == $0,
                 enabled: $0 == .all || !store.favorites.isEmpty)
        }))
        menu.addItem(item("Typewriter Effect", #selector(toggleTypewriter), on: state.typewriter))
        menu.addItem(item("Show Clock", #selector(toggleClock), on: state.showClock))
        menu.addItem(.separator())

        menu.addItem(item("Edit Quotes…", #selector(editQuotes), key: "e"))
        menu.addItem(item("Open Favorites…", #selector(openFavorites), enabled: !store.favorites.isEmpty))
        if !store.hidden.isEmpty {
            menu.addItem(item("Restore Hidden Quotes (\(store.hidden.count))", #selector(restoreHidden)))
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Quote Widget", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc func nextQuote() { store.next() }
    @objc func previousQuote() { store.previous() }

    @objc func copyQuote() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.current.line, forType: .string)
        state.flash("Copied to clipboard")
    }

    @objc func toggleFavorite() {
        state.flash(store.toggleFavorite() ? "Added to favorites" : "Removed from favorites")
    }

    @objc func setTheme(_ sender: NSMenuItem) {
        guard let t = (sender.representedObject as? String).flatMap(Theme.init) else { return }
        state.theme = t
    }

    @objc func setFont(_ sender: NSMenuItem) {
        guard let f = (sender.representedObject as? String).flatMap(QuoteFont.init) else { return }
        state.font = f
    }

    @objc func setSizePreset(_ sender: NSMenuItem) {
        guard let size = (sender.representedObject as? String).flatMap(WidgetSize.init) else { return }
        others = otherWidgetCards()
        setSize(size)
        glide(to: snapped(window.frame.origin))
        others = nil
    }

    @objc func setPlacement(_ sender: NSMenuItem) {
        guard let p = (sender.representedObject as? String).flatMap(Placement.init),
              let screen = NSScreen.screens.first else { return }
        glide(to: snapped(p.origin(for: window.frame.size, in: screen.visibleFrame)), duration: 0.35)
    }

    @objc func setRotation(_ sender: NSMenuItem) {
        guard let r = (sender.representedObject as? String).flatMap(Rotation.init) else { return }
        rotation = r
    }

    @objc func setPool(_ sender: NSMenuItem) {
        guard let p = (sender.representedObject as? String).flatMap(Pool.init) else { return }
        store.pool = p
        store.next()
    }

    @objc func toggleTypewriter() { state.typewriter.toggle() }
    @objc func toggleClock() { withAnimation { state.showClock.toggle() } }

    @objc func editQuotes() {
        QuoteStore.seedFileIfNeeded()
        NSWorkspace.shared.open(QuoteStore.fileURL)
    }

    @objc func openFavorites() { NSWorkspace.shared.open(QuoteStore.favoritesURL) }

    @objc func readAloud() { speaker.toggle(store.current) }

    @objc func hideQuote() {
        store.hideCurrent()
        state.flash("Won\u{2019}t show that one again")
    }

    @objc func restoreHidden() {
        store.restoreHidden()
        state.flash("Hidden quotes restored")
    }

    @objc func addFromClipboard() {
        let raw = NSPasteboard.general.string(forType: .string) ?? ""
        let cleaned = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D} "))
        guard let q = Quote.parse(cleaned) else { return }
        store.add(q)
        state.flash("Quote added")
    }

    @objc func addQuote() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Add a Quote"
        alert.informativeText = "It\u{2019}s saved to your quotes list and shown right away."
        alert.icon = NSImage(systemSymbolName: "quote.opening", accessibilityDescription: nil)
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")

        let text = NSTextField(wrappingLabelWithString: "")
        text.isEditable = true; text.isSelectable = true; text.isBordered = true; text.isBezeled = true
        text.bezelStyle = .roundedBezel; text.drawsBackground = true
        text.placeholderString = "The quote"
        text.maximumNumberOfLines = 4
        text.frame = NSRect(x: 0, y: 0, width: 300, height: 64)
        let author = NSTextField(string: "")
        author.placeholderString = "Author (optional)"
        author.bezelStyle = .roundedBezel
        let stack = NSStackView(views: [text, author])
        stack.orientation = .vertical; stack.spacing = 8; stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
        text.widthAnchor.constraint(equalToConstant: 300).isActive = true
        text.heightAnchor.constraint(equalToConstant: 64).isActive = true
        author.widthAnchor.constraint(equalToConstant: 300).isActive = true
        alert.accessoryView = stack
        alert.window.initialFirstResponder = text

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let body = text.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "'", with: "\u{2019}")
        guard !body.isEmpty else { return }
        let who = author.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        store.add(Quote(text: body, author: who.isEmpty ? nil : who))
        state.flash("Quote added")
    }

    @objc func shareImage() {
        let renderer = ImageRenderer(content: ShareCard(quote: store.current, theme: state.theme, font: state.font))
        renderer.scale = 1
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Quote \(f.string(from: Date())).png")
        try? png.write(to: url)
        state.flash("Image copied & saved to Desktop")
    }
}

/// Borderless window whose animated moves are quick, so grid hops feel snappy while dragging.
final class SnapWindow: NSWindow {
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.12 }
}

/// Hosting view that handles dragging, corner-resizing, hover and the pointer sheen.
/// Clicks on the hover buttons are passed through to SwiftUI.
final class DragHostingView<Content: View>: NSHostingView<Content> {
    var onDoubleClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onMouseMove: ((NSPoint) -> Void)?
    var isResizeZone: ((NSPoint) -> Bool)?
    var isControlZone: ((NSPoint) -> Bool)?
    var onResizeBegin: (() -> Void)?
    var onResizeEnd: (() -> Void)?
    var onDragBegin: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?             // where the window would be if it followed the pointer freely
    var onResize: ((CGFloat, CGFloat) -> Void)?   // how far the corner has moved (right, down) since the drag began
    private var trackingArea: NSTrackingArea?

    private let resizeCursor = NSCursor.frameResize(position: .bottomRight, directions: .all)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true); pointerMoved(event) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(event) }
    override func mouseExited(with event: NSEvent) { onHover?(false); NSCursor.arrow.set() }

    private func pointerMoved(_ event: NSEvent) {
        let p = event.locationInWindow
        onMouseMove?(p)
        if isResizeZone?(p) == true { resizeCursor.set() }
        else if isControlZone?(p) == true { NSCursor.pointingHand.set() }
        else { NSCursor.openHand.set() }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let p = event.locationInWindow
        if isControlZone?(p) == true {
            super.mouseDown(with: event)          // let the SwiftUI buttons handle it
            return
        }
        if isResizeZone?(p) == true {
            let start = NSEvent.mouseLocation
            onResizeBegin?()
            while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), e.type != .leftMouseUp {
                let m = NSEvent.mouseLocation
                onResize?(m.x - start.x, start.y - m.y)
                resizeCursor.set()
            }
            onResizeEnd?()
            return
        }
        if event.clickCount == 2 { onDoubleClick?(); return }
        NSCursor.closedHand.set()
        let start = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        onDragBegin?()
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), e.type != .leftMouseUp {
            let m = NSEvent.mouseLocation
            onDrag?(CGPoint(x: startOrigin.x + m.x - start.x, y: startOrigin.y + m.y - start.y))
            NSCursor.closedHand.set()
        }
        NSCursor.openHand.set()
    }
}

@main
@MainActor
enum Main {
    static let delegate = AppDelegate()
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)   // no Dock icon, just the menu bar item
        app.delegate = delegate
        app.run()
    }
}
