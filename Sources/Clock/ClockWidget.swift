// ClockWidget — a playful, hand-lettered clock and calendar for the macOS desktop.
// Same look and behaviour as the other widgets: native Liquid Glass, Apple's fixed widget
// sizes, grid snapping without overlapping, hidden in Mission Control.

import AppKit
import Combine
import EventKit
import SwiftUI

// MARK: - Settings

enum Config {
    static let gridCell: CGFloat = 164
    static let gridGap: CGFloat = 16
    static let gridMargin: CGFloat = 16
    static var gridPitch: CGFloat { gridCell + gridGap }

    static let cornerRadius: CGFloat = 22
    static let shadowPadding: CGFloat = 24
    static let edgeMargin: CGFloat = 36
    static let backgroundFPS = 30.0

    static let controlSize: CGFloat = 26
    static let controlSpacing: CGFloat = 6
    static let controlInset: CGFloat = 12
    static let controlCount: CGFloat = 2
    static var controlsWidth: CGFloat { controlCount * controlSize + (controlCount - 1) * controlSpacing }
}

/// Apple's desktop widget sizes: 1×1, 2×1, 2×2 and 4×2.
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
    var k: CGFloat {
        switch self { case .small: 0.6; case .medium: 0.72; case .large: 0.9; case .extraLarge: 1.0 }
    }
    var padding: CGFloat {
        switch self { case .small: 14; case .medium: 16; case .large: 20; case .extraLarge: 24 }
    }

    static func nearest(to s: CGSize) -> WidgetSize {
        allCases.min { a, b in
            func d(_ w: WidgetSize) -> CGFloat {
                abs(log(max(s.width, 40) / w.card.width)) + abs(log(max(s.height, 40) / w.card.height))
            }
            return d(a) < d(b)
        }!
    }
}

/// The lettering: all built into macOS.
enum Lettering: String, CaseIterable {
    case hand = "Hand-Lettered", chalk = "Chalk", clean = "Clean"

    /// The big clock digits.
    func digits(_ s: CGFloat) -> Font {
        switch self {
        case .hand:  return .custom("Noteworthy-Bold", size: s)
        case .chalk: return .custom("Chalkduster", size: s * 0.78)
        case .clean: return .system(size: s * 0.82, weight: .heavy, design: .rounded)
        }
    }
    /// Chunky capitals: SEPTEMBER, TODAY IS, the greeting.
    func caps(_ s: CGFloat) -> Font {
        switch self {
        case .hand:  return .custom("MarkerFelt-Wide", size: s)
        case .chalk: return .custom("Chalkduster", size: s * 0.82)
        case .clean: return .system(size: s * 0.9, weight: .black, design: .rounded)
        }
    }
    /// Event titles and other small text.
    func body(_ s: CGFloat) -> Font {
        switch self {
        case .hand:  return .custom("Noteworthy-Bold", size: s)
        case .chalk: return .custom("Chalkduster", size: s * 0.85)
        case .clean: return .system(size: s * 0.92, weight: .semibold, design: .rounded)
        }
    }
}

// MARK: - Calendar

struct AgendaItem: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: Color
}

/// Your next events from the macOS Calendar (every account you've added there).
@MainActor
final class Agenda: ObservableObject {
    enum Access { case unknown, granted, denied }
    @Published private(set) var items: [AgendaItem] = []
    @Published private(set) var access: Access = .unknown
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?

    func start() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: access = .granted; reload()
        case .notDetermined:
            Task { @MainActor in
                let ok = (try? await store.requestFullAccessToEvents()) ?? false
                access = ok ? .granted : .denied
                reload()
            }
        default: access = .denied
        }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Events that haven't finished yet, today and tomorrow.
    func reload() {
        guard access == .granted else { items = []; return }
        let now = Date()
        let cal = Calendar.current
        let end = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(172_800)
        let events = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
        let next = events
            .filter { $0.endDate > now && $0.status != .canceled }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .prefix(6)
            .map { e in
                AgendaItem(id: (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)",
                           title: e.title?.isEmpty == false ? e.title! : "Untitled",
                           start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                           color: Color(nsColor: e.calendar.color ?? .systemTeal))
            }
        let fresh = Array(next)
        if fresh != items { items = fresh }
    }
}

// MARK: - State

final class WidgetState: ObservableObject {
    @Published var paused = false
    @Published var hovering = false
    let pointer = PointerState()
    @Published var toast: String?
    @Published var appeared = false
    @Published var glassTint: NSColor?

    @Published var size: WidgetSize = loadPref("widgetSize", WidgetSize.extraLarge) {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: "widgetSize") }
    }
    @Published var theme: Theme = loadPref("theme", Theme.glass) {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
    @Published var lettering: Lettering = loadPref("lettering", Lettering.hand) {
        didSet { UserDefaults.standard.set(lettering.rawValue, forKey: "lettering") }
    }
    /// nil = follow the Mac's setting.
    @Published var use24Hour: Bool = UserDefaults.standard.object(forKey: "use24Hour") as? Bool
        ?? !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a") {
        didSet { UserDefaults.standard.set(use24Hour, forKey: "use24Hour") }
    }
    @Published var showEvents: Bool = UserDefaults.standard.object(forKey: "showEvents") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showEvents, forKey: "showEvents") }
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

// MARK: - Doodles

/// A hand-drawn circle: slightly wobbly, and its ends overlap a little like a pen stroke.
struct SketchCircle: Shape {
    var wobble: CGFloat = 0.035
    var seed: Double = 1.3

    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        let steps = 64
        let start = -100.0, sweep = 372.0
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let a = (start + sweep * u) * .pi / 180
            let k = 1 + wobble * CGFloat(sin(a * 3 + seed) * 0.6 + sin(a * 5 + seed * 2) * 0.4) - CGFloat(u) * 0.03
            let pt = CGPoint(x: c.x + cos(a) * r.width / 2 * k, y: c.y + sin(a) * r.height / 2 * k)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

/// A hand-drawn pill around the weekday.
struct SketchPill: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: r.height / 2, style: .continuous)
        // A second, slightly offset pass where the pen started: the "overlap" of a hand-drawn loop.
        let rad = r.height / 2
        p.move(to: CGPoint(x: r.minX + rad * 0.9, y: r.minY - 0.8))
        p.addQuadCurve(to: CGPoint(x: r.minX + rad * 2.2, y: r.minY + 0.6),
                       control: CGPoint(x: r.minX + rad * 1.6, y: r.minY - 1.6))
        return p
    }
}

/// Two little motion strokes, like the ones beside the date circle in the sample.
struct Flicks: Shape {
    var flipped = false
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0..<2 {
            let x = r.minX + r.width * (0.25 + 0.45 * CGFloat(i))
            let h = r.height * (i == 0 ? 0.55 : 0.85)
            p.move(to: CGPoint(x: x, y: r.midY - h / 2))
            p.addQuadCurve(to: CGPoint(x: x, y: r.midY + h / 2),
                           control: CGPoint(x: x + (flipped ? -1 : 1) * r.width * 0.35, y: r.midY))
        }
        return p
    }
}

/// A little smiley whose face changes through the day; it winks when the minute changes.
struct Smiley: View {
    let hour: Int
    let wink: Bool
    var body: some View {
        Canvas { gc, size in
            let s = min(size.width, size.height)
            let r = CGRect(x: (size.width - s) / 2 + 1.5, y: (size.height - s) / 2 + 1.5, width: s - 3, height: s - 3)
            let lw = max(1.6, s * 0.075)
            gc.stroke(SketchCircle(wobble: 0.05, seed: 2.1).path(in: r), with: .color(Ink.tone.opacity(0.88)),
                      style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
            let night = hour >= 22 || hour < 6
            let ey = r.minY + r.height * 0.4, ex1 = r.minX + r.width * 0.35, ex2 = r.minX + r.width * 0.65
            let er = s * 0.055
            for (i, ex) in [ex1, ex2].enumerated() {
                if night || (wink && i == 1) {
                    var e = Path()
                    e.move(to: CGPoint(x: ex - er * 1.4, y: ey))
                    e.addQuadCurve(to: CGPoint(x: ex + er * 1.4, y: ey), control: CGPoint(x: ex, y: ey + er * 1.6))
                    gc.stroke(e, with: .color(Ink.tone.opacity(0.88)), style: StrokeStyle(lineWidth: lw * 0.8, lineCap: .round))
                } else {
                    gc.fill(Path(ellipseIn: CGRect(x: ex - er, y: ey - er * 1.3, width: er * 2, height: er * 2.6)),
                            with: .color(Ink.tone.opacity(0.88)))
                }
            }
            var m = Path()
            let my = r.minY + r.height * 0.62, mw = r.width * (night ? 0.16 : 0.24)
            m.move(to: CGPoint(x: r.midX - mw, y: my))
            m.addQuadCurve(to: CGPoint(x: r.midX + mw, y: my),
                           control: CGPoint(x: r.midX, y: my + r.height * (night ? 0.06 : 0.2)))
            gc.stroke(m, with: .color(Ink.tone.opacity(0.88)), style: StrokeStyle(lineWidth: lw * 0.9, lineCap: .round))
        }
    }
}

/// A loose, hand-drawn underline swoosh.
struct Swoosh: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY + r.height * 0.15))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.midY - r.height * 0.1),
                   control1: CGPoint(x: r.minX + r.width * 0.35, y: r.minY),
                   control2: CGPoint(x: r.minX + r.width * 0.65, y: r.maxY))
        return p
    }
}

/// A four-point twinkle, drawn like a doodle.
struct Sparkle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), w = r.width / 2, h = r.height / 2, k: CGFloat = 0.18
        p.move(to: CGPoint(x: c.x, y: c.y - h))
        p.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y), control: CGPoint(x: c.x + w * k, y: c.y - h * k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + h), control: CGPoint(x: c.x + w * k, y: c.y + h * k))
        p.addQuadCurve(to: CGPoint(x: c.x - w, y: c.y), control: CGPoint(x: c.x - w * k, y: c.y + h * k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - h), control: CGPoint(x: c.x - w * k, y: c.y - h * k))
        return p
    }
}

/// The doodles that keep the time company.
enum DoodleKind {
    case sun, cloud, moon, star
    /// Height as a share of the digits' size, and width per height.
    var scale: CGFloat { switch self { case .sun: 0.26; case .cloud: 0.2; case .moon: 0.24; case .star: 0.18 } }
    var aspect: CGFloat { self == .cloud ? 1.5 : 1 }
}

/// A doodle animated by Core Animation, so it moves on the GPU and costs almost no CPU:
/// stars twinkle, the sun's rays turn and pulse, clouds drift, the moon rocks.
struct Doodle: NSViewRepresentable {
    let kind: DoodleKind
    let color: NSColor
    let phase: Double                  // 0…1, so two doodles don't move in step
    var paused = false

    func makeNSView(context: Context) -> DoodleView { DoodleView() }
    func updateNSView(_ v: DoodleView, context: Context) { v.configure(kind, color, phase, paused) }
}

final class DoodleView: NSView {
    private let body = CAShapeLayer()       // the sun's disc, the cloud, the moon, the star
    private let rays = CAShapeLayer()       // the sun's rays
    private var kind: DoodleKind?
    private var rgba: [CGFloat] = []
    private var phase = 0.0
    private var color: NSColor = .white
    private var builtSize: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for l in [rays, body] { layer?.addSublayer(l) }
        rays.lineCap = .round
        rays.fillColor = nil
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ k: DoodleKind, _ c: NSColor, _ ph: Double, _ paused: Bool) {
        // Compare the colour by value: SwiftUI hands over a new NSColor object on every update.
        let comps: [CGFloat] = {
            guard let rgb = c.usingColorSpace(.sRGB) else { return [] }
            return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { ($0 * 100).rounded() }
        }()
        let changed = k != kind || comps != rgba || ph != phase
        kind = k; rgba = comps; color = c; phase = ph
        if changed { rebuild() }
        let speed: Float = paused ? 0 : 1
        if layer?.speed != speed { layer?.speed = speed }
    }

    override func layout() {
        super.layout()
        if bounds.size != builtSize { rebuild() }   // layout runs often; restarting would freeze the motion
    }

    private func rebuild() {
        guard let kind, bounds.width > 0 else { return }
        let b = bounds
        builtSize = b.size
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Bounds and position (not frame), so the layers turn and scale about their middle.
        for l in [body, rays] {
            l.bounds = CGRect(origin: .zero, size: b.size)
            l.position = CGPoint(x: b.midX, y: b.midY)
            l.removeAllAnimations()
            l.mask = nil
        }
        body.fillColor = color.cgColor
        rays.strokeColor = color.cgColor
        rays.path = nil
        let r = CGRect(origin: .zero, size: b.size)
        switch kind {
        case .star:
            body.path = Sparkle().path(in: r).cgPath
            animate(body, "opacity", from: 1, to: 0.2, duration: 1.3)
            animate(body, "transform.scale", from: 1, to: 0.55, duration: 1.3)
            animate(body, "transform.rotation.z", from: -0.15, to: 0.15, duration: 2.6)
        case .sun:
            let c = CGPoint(x: r.midX, y: r.midY), w = r.width
            body.path = CGPath(ellipseIn: r.insetBy(dx: w * 0.27, dy: w * 0.27), transform: nil)
            let p = CGMutablePath()
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                p.move(to: CGPoint(x: c.x + cos(a) * w * 0.36, y: c.y + sin(a) * w * 0.36))
                p.addLine(to: CGPoint(x: c.x + cos(a) * w * 0.48, y: c.y + sin(a) * w * 0.48))
            }
            rays.path = p
            rays.lineWidth = max(1.2, w * 0.07)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0; spin.toValue = Double.pi * 2
            spin.duration = 18; spin.repeatCount = .infinity
            rays.add(spin, forKey: "spin")
            animate(rays, "transform.scale", from: 0.88, to: 1.08, duration: 1.6)
            animate(body, "transform.scale", from: 0.94, to: 1.04, duration: 1.6)
        case .cloud:
            let w = r.width, h = r.height, p = CGMutablePath()
            p.addEllipse(in: CGRect(x: 0, y: h * 0.42, width: w * 0.42, height: h * 0.5))
            p.addEllipse(in: CGRect(x: w * 0.2, y: h * 0.08, width: w * 0.46, height: h * 0.78))
            p.addEllipse(in: CGRect(x: w * 0.5, y: h * 0.3, width: w * 0.42, height: h * 0.62))
            p.addRoundedRect(in: CGRect(x: w * 0.1, y: h * 0.55, width: w * 0.8, height: h * 0.37),
                             cornerWidth: h * 0.18, cornerHeight: h * 0.18)
            body.path = p
            body.fillRule = .nonZero
            animate(body, "transform.translation.x", from: -w * 0.08, to: w * 0.08, duration: 3.4)
            animate(body, "opacity", from: 0.95, to: 0.7, duration: 3.4)
        case .moon:
            let w = r.width
            body.path = CGPath(ellipseIn: r.insetBy(dx: w * 0.1, dy: w * 0.1), transform: nil)
            // A crescent: the disc with a shifted disc cut out of it.
            let mask = CAShapeLayer()
            mask.frame = r
            let mp = CGMutablePath()
            mp.addRect(r.insetBy(dx: -w, dy: -w))
            mp.addEllipse(in: r.insetBy(dx: w * 0.1, dy: w * 0.1).offsetBy(dx: w * 0.3, dy: -w * 0.16))
            mask.path = mp
            mask.fillRule = .evenOdd
            body.mask = mask
            animate(body, "transform.rotation.z", from: -0.22, to: 0.12, duration: 2.8)
            animate(body, "opacity", from: 1, to: 0.8, duration: 2.8)
        }
        CATransaction.commit()
    }

    /// A gentle back-and-forth that repeats forever, started part-way through by `phase`.
    private func animate(_ l: CALayer, _ key: String, from: Double, to: Double, duration: Double) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to
        a.duration = duration
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.timeOffset = phase * duration * 2
        l.add(a, forKey: key)
    }
}

/// A fat highlighter swipe, slightly uneven, to sit behind the minutes.
struct MarkerSwipe: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.02, y: r.midY + r.height * 0.2))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.midY - r.height * 0.15),
                   control1: CGPoint(x: r.minX + r.width * 0.35, y: r.minY),
                   control2: CGPoint(x: r.minX + r.width * 0.7, y: r.maxY))
        return p
    }
}

// MARK: - Clock pieces

/// Everything the lettering needs for one moment.
struct Moment {
    let date: Date
    let use24: Bool

    var hour: Int { Calendar.current.component(.hour, from: date) }
    var minute: Int { Calendar.current.component(.minute, from: date) }
    var hh: String {
        let h = use24 ? hour : (hour % 12 == 0 ? 12 : hour % 12)
        return String(format: "%02d", h)
    }
    var mm: String { String(format: "%02d", minute) }
    var ampm: String? { use24 ? nil : (hour < 12 ? "AM" : "PM") }
    var weekday: String { date.formatted(.dateTime.weekday(.wide)).uppercased() }
    var shortWeekday: String { date.formatted(.dateTime.weekday(.abbreviated)).uppercased() }
    var month: String { date.formatted(.dateTime.month(.wide)).uppercased() }
    var shortMonth: String { date.formatted(.dateTime.month(.abbreviated)).uppercased() }
    var day: String { date.formatted(.dateTime.day()) }
    /// A colour for the time of day: sunrise orange, lemony afternoon, pink evening, lavender night.
    var accent: Color {
        switch hour {
        case 5..<12: return Color(red: 1.0, green: 0.72, blue: 0.45)
        case 12..<17: return Color(red: 0.98, green: 0.88, blue: 0.45)
        case 17..<22: return Color(red: 1.0, green: 0.56, blue: 0.70)
        default: return Color(red: 0.70, green: 0.66, blue: 1.0)
        }
    }
    /// The little animated doodles beside the time: a big one and a small one.
    var doodles: (big: DoodleKind, small: DoodleKind) {
        switch hour {
        case 5..<12: return (.sun, .cloud)       // morning: the sun's rays turn, a cloud drifts by
        case 12..<17: return (.cloud, .sun)      // afternoon: a cloud drifts, the sun peeks and glows
        case 17..<22: return (.moon, .star)      // evening: the moon rocks, a first star twinkles
        default: return (.star, .star)           // night: stars twinkle
        }
    }
    var greeting: String {
        switch hour {
        case 5..<12: return "MORNING"
        case 12..<17: return "HEY"
        case 17..<22: return "EVENING"
        default: return "NIGHT"
        }
    }
}

let inkStrong = Ink.tone.opacity(0.9)
let inkSoft = Ink.tone.opacity(0.62)

/// The big time: hours high, minutes dropped and tilted, every digit at its own jaunty angle,
/// with a marker swipe and two animated doodles (sun, cloud, moon or stars) for the time of day.
/// All of it sits inside the view's own bounds, so the card's fitting sees its real size.
struct BigTime: View {
    let m: Moment
    let style: Lettering
    let size: CGFloat
    var sparkles = true
    var paused = false

    private static let tilts: [Double] = [-6, 4, -3, 7]
    private static let lifts: [CGFloat] = [0, -0.04, 0.02, -0.03]

    var body: some View {
        HStack(alignment: .top, spacing: size * 0.03) {
            digits(m.hh, from: 0, color: inkStrong)
            VStack(spacing: size * 0.12) {
                Circle().frame(width: size * 0.075, height: size * 0.075)
                Circle().frame(width: size * 0.075, height: size * 0.075)
            }
            .foregroundStyle(m.accent.opacity(0.95))
            .padding(.top, size * 0.34)
            HStack(alignment: .firstTextBaseline, spacing: size * 0.04) {
                digits(m.mm, from: 2, color: Color.white.opacity(0.94))
                    .background(alignment: .bottom) {
                        MarkerSwipe()
                            .stroke(m.accent.opacity(0.62), style: StrokeStyle(lineWidth: size * 0.16, lineCap: .round))
                            .blendMode(.plusLighter)
                            .frame(height: size * 0.16)
                            .padding(.horizontal, -size * 0.04)
                            .offset(y: -size * 0.16)
                    }
                if let ap = m.ampm {
                    Text(ap).font(style.caps(size * 0.17)).foregroundStyle(m.accent)
                        .rotationEffect(.degrees(8)).fixedSize()
                }
            }
            .rotationEffect(.degrees(-4))
            .padding(.top, size * 0.2)              // the drop, counted in the layout (an offset isn't)
        }
        .overlay(alignment: .topTrailing) {
            if sparkles {
                let k = m.doodles.big
                Doodle(kind: k, color: NSColor(m.accent), phase: 0, paused: paused)
                    .frame(width: size * k.scale * k.aspect, height: size * k.scale)
                    .offset(x: size * 0.04, y: -size * 0.02)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if sparkles {
                let k = m.doodles.small
                Doodle(kind: k, color: NSColor(m.accent).withAlphaComponent(0.9), phase: 0.55, paused: paused)
                    .frame(width: size * k.scale * k.aspect * 0.72, height: size * k.scale * 0.72)
                    .offset(x: size * 0.06, y: -size * 0.01)
            }
        }
    }

    private func digits(_ s: String, from: Int, color: Color) -> some View {
        HStack(spacing: -size * 0.02) {
            ForEach(Array(s.enumerated()), id: \.offset) { i, ch in
                Text(String(ch))
                    .font(style.digits(size))
                    .foregroundStyle(color)
                    .rotationEffect(.degrees(BigTime.tilts[(from + i) % 4]))
                    .offset(y: size * BigTime.lifts[(from + i) % 4])
                    .contentTransition(.numericText())
                    .animation(.spring(duration: 0.6, bounce: 0.45), value: ch)
                    .fixedSize()
            }
        }
    }
}

/// "HEY ☺ / TODAY IS / (SATURDAY)"
struct DayBlock: View {
    let m: Moment
    let style: Lettering
    let s: CGFloat                     // scale
    var showsGreeting = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            if showsGreeting {
                HStack(alignment: .center, spacing: 6 * s) {
                    Text(m.greeting).font(style.caps(22 * s)).foregroundStyle(inkStrong)
                    Smiley(hour: m.hour, wink: m.minute % 2 == 0)
                        .frame(width: 26 * s, height: 26 * s)
                        .background(Circle().fill(m.accent.opacity(0.42)).padding(2 * s))
                        .rotationEffect(.degrees(m.minute % 2 == 0 ? 8 : -6))
                        .animation(.spring(duration: 0.7, bounce: 0.5), value: m.minute)
                }
                Swoosh().stroke(m.accent.opacity(0.8), style: StrokeStyle(lineWidth: 2.4 * s, lineCap: .round))
                    .frame(width: 46 * s, height: 8 * s)
            }
            Text("TODAY IS").font(style.caps(15 * s)).foregroundStyle(inkSoft)
            HStack(spacing: 2 * s) {
                Text(m.weekday)
                    .font(style.caps(19 * s))
                    .foregroundStyle(inkStrong)
                    .fixedSize()
                    .padding(.horizontal, 12 * s)
                    .padding(.vertical, 5 * s)
                    .background(Capsule().fill(m.accent.opacity(0.42)).offset(x: 2.5 * s, y: 2.5 * s))
                    .overlay(SketchPill().stroke(inkStrong, style: StrokeStyle(lineWidth: 2.2 * s, lineCap: .round)))
                    .rotationEffect(.degrees(-3))
                Flicks().stroke(inkSoft, style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round))
                    .frame(width: 12 * s, height: 22 * s)
            }
        }
        .fixedSize()
    }
}

/// "SEPTEMBER / (20)"
struct DateBlock: View {
    let m: Moment
    let style: Lettering
    let s: CGFloat

    var body: some View {
        VStack(alignment: .trailing, spacing: 6 * s) {
            Text(m.month).font(style.caps(24 * s)).foregroundStyle(inkStrong).fixedSize()
            HStack(spacing: 3 * s) {
                Flicks(flipped: true).stroke(inkSoft, style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round))
                    .frame(width: 12 * s, height: 24 * s)
                Text(m.day)
                    .font(style.caps(22 * s))
                    .foregroundStyle(inkStrong)
                    .frame(width: 44 * s, height: 44 * s)
                    .background(Circle().fill(m.accent.opacity(0.34)).padding(4 * s))
                    .overlay(SketchCircle().stroke(m.accent, style: StrokeStyle(lineWidth: 2.4 * s, lineCap: .round)))
                    .rotationEffect(.degrees(6))
            }
        }
        .fixedSize()
    }
}

/// System Settings › Privacy & Security › Calendars, where Glass Widgets' calendar access is switched on.
enum CalendarSettings {
    static func open() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars") { NSWorkspace.shared.open(u) }
    }
}

/// Upcoming events, hand-lettered.
struct EventsList: View {
    @ObservedObject var agenda: Agenda
    let style: Lettering
    let s: CGFloat
    let limit: Int
    let use24: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            switch agenda.access {
            case .denied:
                note("Calendar access is off", detail: "Click to turn it on for Glass Widgets in Privacy & Security › Calendars")
                    .contentShape(Rectangle())
                    .onTapGesture { CalendarSettings.open() }
            case .unknown:
                note("Loading your day…", detail: nil)
            case .granted:
                if agenda.items.isEmpty {
                    note("Nothing else today", detail: "enjoy the free time ✌︎")
                } else {
                    ForEach(agenda.items.prefix(limit)) { e in row(e) }
                }
            }
        }
    }

    private func row(_ e: AgendaItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8 * s) {
            Circle().fill(e.color.opacity(0.85)).frame(width: 7 * s, height: 7 * s)
                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 * s }
            VStack(alignment: .leading, spacing: 2 * s) {
                Text(e.title)
                    .font(style.body(15 * s))
                    .foregroundStyle(inkStrong)
                    .lineLimit(1)
                Text(when(e))
                    .font(style.caps(11.5 * s))
                    .foregroundStyle(inkSoft)
                    .lineLimit(1)
            }
        }
    }

    private func note(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            Text(title).font(style.body(15 * s)).foregroundStyle(inkStrong).lineLimit(1).minimumScaleFactor(0.8)
            if let detail {
                Text(detail).font(style.body(11.5 * s)).foregroundStyle(inkSoft)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func when(_ e: AgendaItem) -> String {
        let cal = Calendar.current
        let tomorrow = !cal.isDateInToday(e.start) && e.start > Date()
        let prefix = tomorrow ? "TOMORROW · " : ""
        if e.allDay { return prefix + "ALL DAY" }
        if e.start <= Date() { return "NOW · UNTIL " + time(e.end) }
        return prefix + time(e.start)
    }

    private func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = use24 ? "HH:mm" : "h:mm a"
        return f.string(from: d).uppercased()
    }
}

// MARK: - Fitting

/// Shows the first child that fits inside the card both ways, measured at its real size (fixed-size
/// lettering included), and gives it the whole card so its spacers spread it out. The others are
/// parked outside the card, where the card's clip hides them.
struct FitFirst: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let probe = ProposedViewSize(width: bounds.width, height: nil)
        let pick = subviews.firstIndex {
            let s = $0.sizeThatFits(probe)
            return s.width <= bounds.width + 0.5 && s.height <= bounds.height + 0.5
        } ?? subviews.count - 1
        for (i, v) in subviews.enumerated() {
            if i == pick {
                v.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
            } else {
                v.place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.minY), proposal: probe)
            }
        }
    }
}

// MARK: - Widget

struct ClockWidgetView: View {
    @ObservedObject var state: WidgetState
    let agenda: Agenda

    var body: some View {
        let k = state.size.k
        let shape = RoundedRectangle(cornerRadius: Config.cornerRadius, style: .continuous)

        ZStack {
            if state.theme.isGlass {
                NativeGlass(cornerRadius: Config.cornerRadius, clear: state.theme == .clearGlass,
                            tint: state.glassTint)
                if state.theme == .clearGlass {
                    LinearGradient(colors: [.clear, .black.opacity(0.2)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            } else {
                FlowingBackground(colors: state.theme.colors, paused: state.paused)
                RadialGradient(colors: [.clear, .black.opacity(0.35)],
                               center: .center, startRadius: 60 * k, endRadius: 420 * k)
            }

            PointerSheen(pointer: state.pointer, visible: state.hovering, radius: 240 * k)

            TimelineView(.everyMinute) { ctx in
                content(Moment(date: ctx.date, use24: state.use24Hour))
                    .padding(state.size.padding)
            }
            // On hover the face slides down at full size, clearing the buttons at the top (the
            // calendar line cancels this out and stays put). Done as an offset, not by changing the
            // layout: a layout change made FitFirst jump to another scale mid-animation, which
            // blanked the card and slid the face sideways.
            .offset(y: state.hovering ? hoverShift : 0)
            .id(state.size)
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
        .overlay(alignment: .top) {
            if let t = state.toast {
                Text(t)
                    .font(state.lettering.caps(12))
                    .foregroundStyle(inkStrong)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(.black.opacity(0.25)))
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(.easeInOut(duration: 0.45), value: state.hovering)
        .opacity(state.appeared ? 1 : 0)
        .padding(Config.shadowPadding)
    }

    /// How far the face slides down on hover so its top clears the buttons. Only the large card
    /// has content up in the buttons' corner.
    private var hoverShift: CGFloat {
        guard state.size == .large else { return 0 }
        return max(0, Config.controlInset + Config.controlSize + 4 - state.size.padding)
    }

    /// Each layout is tried at a few scales; the largest one that fits is used, so long months
    /// ("SEPTEMBER") and wide times ("08:48") always fit, and short ones are drawn big.
    private static let scales: [CGFloat] = [1, 0.94, 0.88, 0.82, 0.76, 0.7, 0.64, 0.58, 0.52]

    @ViewBuilder private func content(_ m: Moment) -> some View {
        FitFirst {
            ForEach(ClockWidgetView.scales, id: \.self) { f in layout(m, f) }
        }
    }

    @ViewBuilder private func layout(_ m: Moment, _ f: CGFloat) -> some View {
        let style = state.lettering
        switch state.size {
        case .small:
            VStack(spacing: 0) {
                HStack {
                    Text(m.shortWeekday)
                        .font(style.caps(13)).foregroundStyle(inkStrong).fixedSize()
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .overlay(SketchPill().stroke(inkStrong, style: StrokeStyle(lineWidth: 1.8, lineCap: .round)))
                    Spacer(minLength: 4)
                    Text(m.day)
                        .font(style.caps(13)).foregroundStyle(inkStrong)
                        .frame(width: 28, height: 28)
                        .overlay(SketchCircle().stroke(m.accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round)))
                }
                Spacer(minLength: 0)
                BigTime(m: m, style: style, size: 56 * f, sparkles: false)
                Spacer(minLength: 0)
                Text(m.month).font(style.caps(12)).foregroundStyle(m.accent.opacity(0.85)).fixedSize()
            }
        case .medium:
            HStack(alignment: .center, spacing: 8 * f) {
                DayBlock(m: m, style: style, s: 0.62 * f)
                Spacer(minLength: 0)
                BigTime(m: m, style: style, size: 84 * f, paused: state.paused)
                Spacer(minLength: 0)
                DateBlock(m: m, style: style, s: 0.62 * f)
            }
        case .large:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    DayBlock(m: m, style: style, s: 0.74 * f)
                    Spacer(minLength: 0)
                    DateBlock(m: m, style: style, s: 0.74 * f)
                }
                Spacer(minLength: 2)
                HStack { Spacer(minLength: 0); BigTime(m: m, style: style, size: 104 * f, paused: state.paused); Spacer(minLength: 0) }
                Spacer(minLength: 4)
                if state.showEvents {
                    VStack(alignment: .leading, spacing: 0) {
                        Swoosh().stroke(m.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .frame(width: 70, height: 8).padding(.bottom, 6)
                        EventsList(agenda: agenda, style: style, s: 0.8 * max(f, 0.85), limit: 2, use24: state.use24Hour)
                    }
                    .offset(y: state.hovering ? -hoverShift : 0)     // stays where it is while the face slides
                }
            }
        case .extraLarge:
            HStack(alignment: .center, spacing: 16 * f) {
                DayBlock(m: m, style: style, s: 0.9 * f)
                Spacer(minLength: 0)
                BigTime(m: m, style: style, size: 132 * f, paused: state.paused)
                Spacer(minLength: 0)
                if state.showEvents {
                    VStack(alignment: .leading, spacing: 10) {
                        DateBlock(m: m, style: style, s: 0.82 * f)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Swoosh().stroke(m.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .frame(width: 60, height: 8)
                        EventsList(agenda: agenda, style: style, s: 0.86, limit: 3, use24: state.use24Hour)
                    }
                    .frame(width: 176)
                    .padding(.top, Config.controlSize)
                } else {
                    DateBlock(m: m, style: style, s: 0.95 * f)
                }
            }
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: Config.controlSpacing) {
            HStack(spacing: Config.controlSpacing) {
                if state.hovering {
                    control("textformat", index: 0) {
                        let all = Lettering.allCases
                        state.lettering = all[(all.firstIndex(of: state.lettering)! + 1) % all.count]
                        state.flash(state.lettering.rawValue)
                    }
                    control("calendar", index: 1) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
                    }
                }
            }
        }
        .frame(width: Config.controlsWidth, height: Config.controlSize, alignment: .trailing)
        .padding(Config.controlInset)
        .animation(.spring(duration: 0.45, bounce: 0.25), value: state.hovering)
    }

    private func control(_ symbol: String, index: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.tone.opacity(0.85))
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

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let state = WidgetState()
    let agenda = Agenda()
    var minuteTimer: Timer?
    var subscriptions = Set<AnyCancellable>()
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var resizeStartCard = CGSize.zero
    var dragTarget: CGPoint?
    var others: [CGRect]?                         // other widgets' cards, cached during a drag
    var container: CardContainerView!

    func applicationDidFinishLaunching(_ note: Notification) {
        makeWindow()
        makeMenuBarItem()
        observeSystem()
        connectHub()
        if state.showEvents { agenda.start() }
        // Keep "now" / "next" current, just after each minute ticks over.
        let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 1),
                                             matchingPolicy: .nextTime) ?? Date().addingTimeInterval(60)
        let t = Timer(fire: next, interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.agenda.reload() }
        }
        RunLoop.main.add(t, forMode: .common)
        minuteTimer = t
        // Waking up or changing time zone: refresh straight away.
        for name in [NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.agenda.reload() }
            }
        }
    }

    // MARK: Window

    private func makeWindow() {
        window = SnapWindow(contentRect: CGRect(origin: .zero, size: state.windowSize),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]

        let host = DragHostingView(rootView: ClockWidgetView(state: state, agenda: agenda))
        host.onDoubleClick = {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        }
        host.onHover = { [weak self] inside in
            self?.state.hovering = inside
            self?.container.setHovering(inside)
        }
        host.onMouseMove = { [weak self] p in self?.trackPointer(p) }
        host.isResizeZone = { [weak self] p in self?.isInResizeCorner(p) ?? false }
        host.isControlZone = { [weak self] p in self?.isInControls(p) ?? false }
        host.onDrag = { [weak self] freeOrigin in
            guard let self else { return }
            let target = self.snapped(freeOrigin)
            if target != self.dragTarget {
                self.dragTarget = target
                self.window.setFrame(CGRect(origin: target, size: self.window.frame.size), display: true, animate: true)
            }
        }
        host.onDragBegin = { [weak self] in
            self?.dragTarget = nil
            self?.others = self?.otherWidgetCards()
        }
        host.onResizeBegin = { [weak self] in
            guard let self else { return }
            self.resizeStartCard = self.state.size.card
            self.others = self.otherWidgetCards()
        }
        host.onResize = { [weak self] dx, dy in
            guard let self else { return }
            let wanted = CGSize(width: self.resizeStartCard.width + dx, height: self.resizeStartCard.height + dy)
            self.setSize(WidgetSize.nearest(to: wanted))
        }
        host.onResizeEnd = { [weak self] in
            guard let self else { return }
            self.glide(to: self.snapped(self.window.frame.origin))
            self.others = nil
        }
        container = CardContainerView(content: host)
        container.cornerRadius = Config.cornerRadius
        container.inset = Config.shadowPadding
        container.cardSize = state.size.card
        window.contentView = container
        position()
        window.orderFrontRegardless()
        withAnimation(.easeOut(duration: 0.9)) { state.appeared = true }

        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification,
                                               object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                UserDefaults.standard.set(NSStringFromPoint(self.window.frame.origin), forKey: "origin")
                self.scheduleTintRefresh()
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                                               object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleTintRefresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleTintRefresh() }
        }
        refreshTint()
    }

    private var tintWork: DispatchWorkItem?

    private func scheduleTintRefresh() {
        tintWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshTint() } }
        tintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func refreshTint() {
        let pad = Config.shadowPadding
        let tint = WallpaperTint.color(behind: window.frame.insetBy(dx: pad, dy: pad))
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
        window.setFrameOrigin(snapped(Placement.topLeft.origin(for: window.frame.size, in: screen.visibleFrame)))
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

    func glide(to origin: CGPoint, duration: Double = 0.22) {
        guard origin != window.frame.origin else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrameOrigin(origin)
        }
    }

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

    func setSize(_ newSize: WidgetSize) {
        guard newSize != state.size || window.frame.size != state.windowSize else { return }
        let topLeft = CGPoint(x: window.frame.minX, y: window.frame.maxY)
        withAnimation(.easeInOut(duration: 0.25)) { state.size = newSize }
        container.cardSize = newSize.card
        let size = state.windowSize
        window.setFrame(CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height),
                        display: true)
    }

    private func observeSystem() {
        // Nothing animates while the widget is covered; sampling carries on so the history is complete.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                               object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visible = self.window.occlusionState.contains(.visible)
                self.state.paused = !visible
                if !visible { self.state.hovering = false }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.position() }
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
        case "lettering": setLettering(hubItem(value))
        case "use24Hour": state.use24Hour = on
        case "showEvents":
            state.showEvents = on
            if on { agenda.start() }
        case "openCalendar": openCalendar()
        default: break
        }
    }

    // MARK: Menu bar

    private func makeMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "Clock Widget")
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        info.attributedTitle = NSAttributedString(
            string: Date().formatted(.dateTime.weekday(.wide).month(.wide).day().year()),
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                         .foregroundColor: NSColor.secondaryLabelColor])
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        menu.addItem(submenu("Theme", Theme.allCases.map {
            item($0.rawValue, #selector(setTheme(_:)), value: $0.rawValue, on: state.theme == $0)
        }))
        menu.addItem(submenu("Lettering", Lettering.allCases.map {
            item($0.rawValue, #selector(setLettering(_:)), value: $0.rawValue, on: state.lettering == $0)
        }))
        menu.addItem(submenu("Size", WidgetSize.allCases.map {
            item("\($0.rawValue) (\($0.grid))", #selector(setSizePreset(_:)), value: $0.rawValue, on: state.size == $0)
        }))
        menu.addItem(submenu("Position", Placement.allCases.map {
            item($0.rawValue, #selector(setPlacement(_:)), value: $0.rawValue)
        }))
        menu.addItem(.separator())
        menu.addItem(item("24-Hour Clock", #selector(toggle24), on: state.use24Hour))
        menu.addItem(item("Show Calendar Events", #selector(toggleEvents), on: state.showEvents))
        if state.showEvents && agenda.access == .denied {
            menu.addItem(item("Allow Calendar Access…", #selector(openPrivacy)))
        }
        menu.addItem(item("Open Calendar", #selector(openCalendar), key: "o"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Clock Widget", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func setTheme(_ sender: NSMenuItem) {
        guard let t = (sender.representedObject as? String).flatMap(Theme.init) else { return }
        state.theme = t
    }

    @objc func setLettering(_ sender: NSMenuItem) {
        guard let l = (sender.representedObject as? String).flatMap(Lettering.init) else { return }
        state.lettering = l
    }

    @objc func setSizePreset(_ sender: NSMenuItem) {
        guard let s = (sender.representedObject as? String).flatMap(WidgetSize.init) else { return }
        others = otherWidgetCards()
        setSize(s)
        glide(to: snapped(window.frame.origin))
        others = nil
    }

    @objc func setPlacement(_ sender: NSMenuItem) {
        guard let p = (sender.representedObject as? String).flatMap(Placement.init),
              let screen = NSScreen.screens.first else { return }
        glide(to: snapped(p.origin(for: window.frame.size, in: screen.visibleFrame)), duration: 0.35)
    }

    @objc func toggle24() { state.use24Hour.toggle() }

    @objc func toggleEvents() {
        state.showEvents.toggle()
        if state.showEvents { agenda.start() }
    }

    @objc func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openCalendar() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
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
