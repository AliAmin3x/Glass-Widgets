// NetWidget — live upload and download speed on the macOS desktop, drawn as a flowing,
// ECG-like wave. Same look and behaviour as QuoteWidget: native Liquid Glass, Apple's fixed
// widget sizes, grid snapping, hidden in Mission Control.

import AppKit
import Combine
import SwiftUI
import SystemConfiguration

// MARK: - Settings

enum Config {
    // Desktop grid, like native widgets: one cell is a Small widget, with 16 pt gaps.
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

    static let downColor = Color(red: 0.38, green: 0.86, blue: 0.50)    // soft system green
    static let upColor = Color(red: 0.42, green: 0.66, blue: 1.0)       // soft system blue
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
    var titleSize: CGFloat { switch self { case .small: 12; case .medium: 13; case .large: 15; case .extraLarge: 15 } }
    var valueSize: CGFloat { switch self { case .small: 18; case .medium: 22; case .large: 29; case .extraLarge: 36 } }

    static func nearest(to s: CGSize) -> WidgetSize {
        allCases.min { a, b in
            func d(_ w: WidgetSize) -> CGFloat {
                abs(log(max(s.width, 40) / w.card.width)) + abs(log(max(s.height, 40) / w.card.height))
            }
            return d(a) < d(b)
        }!
    }
}

enum GraphSpan: String, CaseIterable {
    case short = "30 Seconds", medium = "1 Minute", long = "2 Minutes"
    var seconds: Double { switch self { case .short: 30; case .medium: 60; case .long: 120 } }
}

enum Units: String, CaseIterable {
    case bytes = "Bytes (MB/s)", bits = "Bits (Mbps)"
}

// MARK: - Reading the network

struct NetCounters { var rx: UInt64 = 0; var tx: UInt64 = 0 }

enum NetStats {
    /// Interfaces that would double-count traffic (VPN tunnels, AirDrop, bridges) or aren't real links.
    private static let skipped = ["lo", "utun", "awdl", "llw", "bridge", "gif", "stf", "anpi", "ap", "ipsec", "vmenet"]

    /// Total bytes received / sent on all real interfaces, from the kernel's 64-bit counters.
    static func counters() -> NetCounters {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return .init() }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return .init() }

        var total = NetCounters()
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0 else { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let m = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    if m.ifm_flags & IFF_UP != 0, m.ifm_flags & IFF_LOOPBACK == 0 {
                        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                        if if_indextoname(UInt32(m.ifm_index), &name) != nil {
                            let n = String(cString: name)
                            if !skipped.contains(where: { n.hasPrefix($0) }) {
                                total.rx &+= m.ifm_data.ifi_ibytes
                                total.tx &+= m.ifm_data.ifi_obytes
                            }
                        }
                    }
                }
                off += msgLen
            }
        }
        return total
    }

    /// The interface macOS currently routes through and its name ("Wi-Fi"). No addresses are read.
    static func primaryLink() -> (bsd: String, kind: String)? {
        guard let store = SCDynamicStoreCreate(nil, "NetWidget" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let bsd = dict["PrimaryInterface"] as? String else { return nil }
        var kind = bsd
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
           let match = all.first(where: { (SCNetworkInterfaceGetBSDName($0) as String?) == bsd }),
           let name = SCNetworkInterfaceGetLocalizedDisplayName(match) as String? {
            kind = name
        }
        return (bsd, kind)
    }
}

enum Format {
    /// "4.3" + "MB/s", or "34" + "Mbps" in bits. Never below KB/s, so idle reads "0.2 KB/s".
    static func rate(_ bytesPerSecond: Double, _ units: Units) -> (value: String, unit: String) {
        let names = units == .bits ? ["Kbps", "Mbps", "Gbps", "Tbps"] : ["KB/s", "MB/s", "GB/s", "TB/s"]
        var v = (units == .bits ? bytesPerSecond * 8 : bytesPerSecond) / 1000
        var i = 0
        while v >= 999.5 && i < names.count - 1 { v /= 1000; i += 1 }
        return (number(v), names[i])
    }

    static func bytes(_ b: UInt64) -> String {
        let names = ["KB", "MB", "GB", "TB"]
        var v = Double(b) / 1000
        var i = 0
        while v >= 999.5 && i < names.count - 1 { v /= 1000; i += 1 }
        return "\(number(v)) \(names[i])"
    }

    private static func number(_ v: Double) -> String {
        if v < 10 { return String(format: "%.1f", v) }
        return String(format: "%.0f", v)
    }
}

// MARK: - Live model

/// The figures shown as text; updated once a second so they're readable.
final class Readout: ObservableObject {
    @Published var down = 0.0
    @Published var up = 0.0
    @Published var peakDown = 0.0
    @Published var peakUp = 0.0
    @Published var totalDown: UInt64 = 0
    @Published var totalUp: UInt64 = 0
}

final class LinkInfo: ObservableObject {
    @Published var online = false
    @Published var bsd: String?
    @Published var kind: String?
}

@MainActor
final class NetMonitor {
    static let interval = 0.5                      // a sample every half second
    struct Sample { let t: Date; let down: Double; let up: Double }

    /// Read directly by the graph every frame; deliberately not @Published, so new samples
    /// never make the rest of the widget redraw.
    private(set) var samples: [Sample] = []
    private(set) var lastTick = Date()
    private(set) var scaleDown = 40_000.0, prevScaleDown = 40_000.0
    private(set) var scaleUp = 20_000.0, prevScaleUp = 20_000.0
    var span: Double = 60

    let readout = Readout()
    let link = LinkInfo()

    private var last: NetCounters?
    private var lastTime = Date()
    private var tickCount = 0
    private var timer: Timer?

    func start() {
        last = NetStats.counters()
        lastTime = Date()
        refreshLink()
        let t = Timer(timeInterval: NetMonitor.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func resetPeaks() {
        readout.peakDown = 0
        readout.peakUp = 0
    }

    private func tick() {
        let now = Date()
        let c = NetStats.counters()
        let dt = max(0.05, now.timeIntervalSince(lastTime))
        var dRx: UInt64 = 0, dTx: UInt64 = 0
        if let last {
            dRx = c.rx >= last.rx ? c.rx - last.rx : 0          // counters reset (interface went down)
            dTx = c.tx >= last.tx ? c.tx - last.tx : 0
        }
        last = c
        lastTime = now
        let down = Double(dRx) / dt, up = Double(dTx) / dt

        samples.append(Sample(t: now, down: down, up: up))
        let keep = now.addingTimeInterval(-(GraphSpan.long.seconds + 4))
        if let i = samples.firstIndex(where: { $0.t >= keep }), i > 0 { samples.removeFirst(i) }

        // Vertical scale: rises quickly to fit a burst, settles slowly so the wave doesn't jump.
        let visible = samples.filter { $0.t >= now.addingTimeInterval(-span) }
        let targetDown = max(40_000, (visible.map(\.down).max() ?? 0) * 1.25)
        let targetUp = max(20_000, (visible.map(\.up).max() ?? 0) * 1.25)
        prevScaleDown = scaleDown
        prevScaleUp = scaleUp
        scaleDown += (targetDown - scaleDown) * (targetDown > scaleDown ? 0.6 : 0.12)
        scaleUp += (targetUp - scaleUp) * (targetUp > scaleUp ? 0.6 : 0.12)
        lastTick = now

        readout.totalDown &+= dRx
        readout.totalUp &+= dTx
        tickCount += 1
        if tickCount % 2 == 0 {
            // Text: the average of the last second.
            let recent = samples.suffix(2)
            let d = recent.map(\.down).reduce(0, +) / Double(max(1, recent.count))
            let u = recent.map(\.up).reduce(0, +) / Double(max(1, recent.count))
            // Plain update: a rolling-digit animation would re-render the whole card ~30× a second.
            readout.down = d
            readout.up = u
            if d > readout.peakDown { readout.peakDown = d }
            if u > readout.peakUp { readout.peakUp = u }
        }
        if tickCount % 10 == 0 { refreshLink() }      // every 5 s: Wi-Fi changes, VPNs, cables
    }

    private func refreshLink() {
        let l = NetStats.primaryLink()
        if link.online != (l != nil) { link.online = l != nil }
        if link.bsd != l?.bsd { link.bsd = l?.bsd }
        if link.kind != l?.kind { link.kind = l?.kind }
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

    @Published var size: WidgetSize = loadPref("widgetSize", WidgetSize.large) {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: "widgetSize") }
    }
    @Published var theme: Theme = loadPref("theme", Theme.glass) {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
    @Published var units: Units = loadPref("units", Units.bits) {
        didSet { UserDefaults.standard.set(units.rawValue, forKey: "units") }
    }
    @Published var span: GraphSpan = loadPref("span", GraphSpan.medium) {
        didSet { UserDefaults.standard.set(span.rawValue, forKey: "span") }
    }
    @Published var menuBarSpeed: Bool = UserDefaults.standard.bool(forKey: "menuBarSpeed") {
        didSet { UserDefaults.standard.set(menuBarSpeed, forKey: "menuBarSpeed") }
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

// MARK: - The wave

/// The live graph, as a SwiftUI view. The drawing itself happens in `WaveLayerView` with Core
/// Animation layers updated by a display link, so the wave animates on the GPU and never makes
/// SwiftUI re-render the rest of the widget.
struct WaveGraph: NSViewRepresentable {
    let monitor: NetMonitor
    let span: Double
    let paused: Bool
    let k: CGFloat
    var compact = false

    func makeNSView(context: Context) -> WaveLayerView {
        let v = WaveLayerView(monitor: monitor)
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: WaveLayerView, context: Context) {
        v.span = span
        v.k = k
        if v.compact != compact { v.compact = compact; v.needsLayout = true }
        v.paused = paused
    }
}

/// Download as a glowing green wave with a soft fill, upload as a dashed blue line along the
/// bottom. Drawn one sample behind real time, so the head glides smoothly between samples
/// instead of jumping, while the history flows steadily to the left.
@MainActor
final class WaveLayerView: NSView {
    let monitor: NetMonitor
    var span = 60.0
    var k: CGFloat = 1
    var compact = false
    var paused = false { didSet { if paused != oldValue { link?.isPaused = paused; if !paused { step() } } } }

    private var link: CADisplayLink?
    private let content = CALayer()
    private let fade = CAGradientLayer()
    private let grid = CAShapeLayer()
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private let downLine = CAShapeLayer()
    private let upLine = CAShapeLayer()
    private let downDot = CAShapeLayer(), downRing = CAShapeLayer()
    private let upDot = CAShapeLayer(), upRing = CAShapeLayer()

    private static let down = NSColor(srgbRed: 0.38, green: 0.86, blue: 0.50, alpha: 1)
    private static let up = NSColor(srgbRed: 0.42, green: 0.66, blue: 1.0, alpha: 1)
    private static let ink = NSColor(srgbRed: 0.87, green: 0.87, blue: 0.89, alpha: 1)

    init(monitor: NetMonitor) {
        self.monitor = monitor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(content)
        content.mask = fade                          // older history fades in from the left
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 0.1, y: 0.5)
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]

        grid.strokeColor = NSColor.white.withAlphaComponent(0.045).cgColor
        grid.fillColor = nil
        grid.lineWidth = 1

        fill.colors = [WaveLayerView.down.withAlphaComponent(0.26).cgColor,
                       WaveLayerView.down.withAlphaComponent(0.02).cgColor]
        fill.mask = fillMask

        downLine.fillColor = nil
        downLine.strokeColor = WaveLayerView.down.withAlphaComponent(0.95).cgColor
        downLine.lineCap = .round
        downLine.lineJoin = .round
        downLine.shadowColor = WaveLayerView.down.cgColor   // glow, blurred by the GPU
        downLine.shadowOpacity = 0.75
        downLine.shadowOffset = .zero

        upLine.fillColor = nil
        upLine.strokeColor = WaveLayerView.up.withAlphaComponent(0.9).cgColor
        upLine.lineCap = .round

        downDot.fillColor = WaveLayerView.ink.cgColor
        upDot.fillColor = NSColor.black.withAlphaComponent(0.25).cgColor
        upDot.strokeColor = WaveLayerView.ink.cgColor
        upDot.lineWidth = 1.4
        for (ring, color) in [(downRing, WaveLayerView.down), (upRing, WaveLayerView.up)] {
            ring.fillColor = nil
            ring.strokeColor = color.cgColor
            ring.lineWidth = 1.2
        }
        [grid, fill, downLine, upLine, downRing, downDot, upRing, upDot].forEach(content.addSublayer)
        for l in [content, fade, grid, fill, fillMask, downLine, upLine, downDot, downRing, upDot, upRing] as [CALayer] {
            l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull(),
                         "frame": NSNull(), "startPoint": NSNull(), "endPoint": NSNull()]
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 24, preferred: 24)
        quiet = false
        l.isPaused = paused
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        for l in [content, fade, grid, fill, fillMask, downLine, upLine, downDot, downRing, upDot, upRing] as [CALayer] {
            l.frame = bounds
            l.contentsScale = scale
        }
        step()
    }

    // Layout in a top-down space (like SwiftUI); flipped into the layer's bottom-up space at the end.
    private var downArea: CGRect {
        let w = bounds.width, h = bounds.height, room = 6 * k
        return CGRect(x: 0, y: room, width: w - room, height: h * 0.78 - room)
    }
    private var upArea: CGRect {
        let w = bounds.width, h = bounds.height
        return CGRect(x: 0, y: h * 0.84, width: w - 6 * k, height: h * 0.16 - 2)
    }
    private var flip: CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height) }

    /// While the line lies flat (no traffic in view), the wave barely changes on screen, so it's
    /// redrawn a few times a second instead of 24: that's most of the time on an idle Mac.
    private var quiet = false
    private func updatePace(_ m: NetMonitor, _ sDown: Double, _ sUp: Double) {
        let recent = m.samples.suffix(Int(span / NetMonitor.interval) + 3)
        let flat = !recent.contains { $0.down > sDown * 0.012 || $0.up > sUp * 0.012 }
        guard flat != quiet, let link else { return }
        quiet = flat
        link.preferredFrameRateRange = flat ? CAFrameRateRange(minimum: 4, maximum: 8, preferred: 6)
                                            : CAFrameRateRange(minimum: 15, maximum: 24, preferred: 24)
    }

    @objc private func step() {
        let w = bounds.width, h = bounds.height
        guard w > 10, h > 10 else { return }
        let m = monitor
        let now = Date()
        let render = now.addingTimeInterval(-NetMonitor.interval)
        let f = min(1, max(0, now.timeIntervalSince(m.lastTick) / NetMonitor.interval))
        let sDown = m.prevScaleDown + (m.scaleDown - m.prevScaleDown) * f
        let sUp = m.prevScaleUp + (m.scaleUp - m.prevScaleUp) * f
        let da = downArea, ua = upArea, t = flip
        updatePace(m, sDown, sUp)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let g = CGMutablePath()
        if !compact {
            for i in 1...3 {
                let y = (da.minY + da.height * CGFloat(i) / 4).rounded() + 0.5
                g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: w, y: y))
            }
        }
        grid.path = g.copy(using: [t])

        let lw = max(1.6, 2.3 * k)
        downLine.lineWidth = lw
        downLine.shadowRadius = 3.5 * k
        let down = points(\.down, render: render, scale: sDown, area: da)
        if down.count > 1 {
            let line = smooth(down, floor: da.maxY)
            downLine.path = line.copy(using: [t])
            let area = line.mutableCopy()!
            area.addLine(to: CGPoint(x: down.last!.x, y: da.maxY))
            area.addLine(to: CGPoint(x: down.first!.x, y: da.maxY))
            area.closeSubpath()
            fillMask.path = area.copy(using: [t])
            fill.startPoint = CGPoint(x: 0.5, y: 1 - da.minY / h)
            fill.endPoint = CGPoint(x: 0.5, y: 1 - da.maxY / h)
            head(downDot, downRing, at: down.last!, now: now)
        } else {
            downLine.path = nil; fillMask.path = nil; downDot.path = nil; downRing.path = nil
        }

        let up = points(\.up, render: render, scale: sUp, area: ua)
        if up.count > 1 {
            upLine.path = smooth(up, floor: ua.maxY).copy(using: [t])
            let pitch: CGFloat = 9 * max(0.8, k)
            upLine.lineWidth = max(1.3, 1.7 * k)
            upLine.lineDashPattern = [NSNumber(value: Double(pitch * 0.55)), NSNumber(value: Double(pitch * 0.45))]
            // Dashes stay put on the line as it flows (the phase follows the line's start).
            let startX = CGFloat(m.samples.first?.t.timeIntervalSinceReferenceDate ?? 0) * w / CGFloat(span)
            upLine.lineDashPhase = startX.truncatingRemainder(dividingBy: pitch)
            head(upDot, upRing, at: up.last!, now: now)
        } else {
            upLine.path = nil; upDot.path = nil; upRing.path = nil
        }

        CATransaction.commit()
    }

    /// Points for one series: every sample in view, plus a head exactly at "render time",
    /// eased between the two samples around it.
    private func points(_ key: KeyPath<NetMonitor.Sample, Double>, render: Date,
                        scale: Double, area: CGRect) -> [CGPoint] {
        let samples = monitor.samples
        let oldest = render.addingTimeInterval(-span - NetMonitor.interval * 2)
        func pt(_ t: Date, _ v: Double) -> CGPoint {
            let x = area.maxX - area.width * CGFloat(render.timeIntervalSince(t) / span)
            let y = area.maxY - 1 - (area.height - 2) * CGFloat(min(1, max(0, v / scale)))
            return CGPoint(x: x, y: y)
        }
        var out: [CGPoint] = []
        var prev: NetMonitor.Sample?
        for s in samples {
            if s.t > render {
                if let p = prev {
                    let u = render.timeIntervalSince(p.t) / max(0.01, s.t.timeIntervalSince(p.t))
                    let e = u * u * (3 - 2 * u)                       // smoothstep
                    out.append(pt(render, p[keyPath: key] + (s[keyPath: key] - p[keyPath: key]) * e))
                }
                break
            }
            if s.t >= oldest { out.append(pt(s.t, s[keyPath: key])) }
            prev = s
        }
        return out
    }

    /// Catmull-Rom through the points, so the wave is smooth; control points never dip below the floor.
    private func smooth(_ p: [CGPoint], floor: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        path.move(to: p[0])
        for i in 0..<(p.count - 1) {
            let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: min(floor, p1.y + (p2.y - p0.y) / 6))
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: min(floor, p2.y - (p3.y - p1.y) / 6))
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    /// The live point: a dot with a slow sonar ring, like a heart monitor.
    private func head(_ dot: CAShapeLayer, _ ring: CAShapeLayer, at p: CGPoint, now: Date) {
        let r = max(2.6, 3.4 * k)
        let phase = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
        let rr = r + CGFloat(phase) * 9 * k
        var t = flip
        dot.path = CGPath(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2), transform: &t)
        ring.path = CGPath(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2), transform: &t)
        ring.opacity = Float(0.45 * (1 - phase))
    }
}

// MARK: - Text pieces

struct Header: View {
    @ObservedObject var state: WidgetState
    @ObservedObject var link: LinkInfo
    let showsKind: Bool

    var body: some View {
        let s = state.size.titleSize
        HStack(spacing: 8 * s / 15) {
            Image(systemName: link.online ? "network" : "network.slash")
                .font(.system(size: s * 1.05, weight: .medium))
                .foregroundStyle(Ink.tone.opacity(0.7))
                .contentTransition(.symbolEffect(.replace))
            Text(state.toast ?? "Network")
                .font(.system(size: s, weight: .semibold))
                .foregroundStyle(Ink.tone.opacity(state.toast == nil ? 0.62 : 0.8))
                .lineLimit(1)
                .id(state.toast ?? "Network")
                .transition(.opacity.combined(with: .offset(y: 3)))
            Spacer(minLength: 6)
            if showsKind {
                Text(link.online ? (link.kind ?? "Connected") : "Offline")
                    .font(.system(size: s * 0.92, weight: .medium))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .opacity(state.hovering ? 0 : 1)
                    .animation(.easeInOut(duration: 0.25), value: state.hovering)
            }
        }
    }
}

/// "↓ 4.3 MB/s" — the number rolls to its new value, Apple-style.
struct SpeedLabel: View {
    let symbol: String
    let color: Color
    let bytesPerSecond: Double
    let units: Units
    let size: CGFloat

    var body: some View {
        let f = Format.rate(bytesPerSecond, units)
        HStack(alignment: .firstTextBaseline, spacing: size * 0.16) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.62, weight: .semibold))
                .foregroundStyle(color.opacity(0.9))
            Text(f.value)
                .font(.system(size: size, weight: .semibold).monospacedDigit())
                .foregroundStyle(Ink.primary)
            Text(f.unit)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(Ink.secondary)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

struct Readouts: View {
    @ObservedObject var readout: Readout
    let units: Units
    let size: CGFloat
    let vertical: Bool

    var body: some View {
        let layout = vertical
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: size * 0.18))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: size * 0.75))
        layout {
            SpeedLabel(symbol: "arrow.down", color: Config.downColor, bytesPerSecond: readout.down, units: units, size: size)
            SpeedLabel(symbol: "arrow.up", color: Config.upColor, bytesPerSecond: readout.up, units: units, size: size)
        }
    }
}

/// Extra Large only: peaks, totals since the widget started, and the active connection.
struct StatsPanel: View {
    @ObservedObject var readout: Readout
    @ObservedObject var link: LinkInfo
    let units: Units

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
            row("Peak", Format.rate(readout.peakDown, units), Format.rate(readout.peakUp, units))
            GridRow {
                label("Session")
                value("↓ " + Format.bytes(readout.totalDown))
                value("↑ " + Format.bytes(readout.totalUp))
            }
            GridRow {
                label(link.kind ?? "Link")
                value(link.bsd ?? "—")
                value(link.online ? "Connected" : "Offline")
            }
        }
    }

    private func row(_ name: String, _ d: (value: String, unit: String), _ u: (value: String, unit: String)) -> some View {
        GridRow {
            label(name)
            value("↓ \(d.value) \(d.unit)")
            value("↑ \(u.value) \(u.unit)")
        }
    }
    private func label(_ s: String) -> some View {
        Text(s.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(1.4)
            .foregroundStyle(Ink.tertiary.opacity(1.4))
            .lineLimit(1)
    }
    private func value(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(Ink.secondary)
            .lineLimit(1)
    }
}

// MARK: - Widget

struct NetWidgetView: View {
    @ObservedObject var state: WidgetState
    let monitor: NetMonitor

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

            content
                .padding(state.size.padding)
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
        .animation(.easeInOut(duration: 0.45), value: state.hovering)
        .opacity(state.appeared ? 1 : 0)
        .padding(Config.shadowPadding)
    }

    @ViewBuilder private var content: some View {
        let size = state.size
        let graph = WaveGraph(monitor: monitor, span: state.span.seconds, paused: state.paused,
                              k: size.k, compact: size == .small)
        switch size {
        case .small:
            VStack(alignment: .leading, spacing: 7) {
                Header(state: state, link: monitor.link, showsKind: false)
                Readouts(readout: monitor.readout, units: state.units, size: size.valueSize, vertical: true)
                graph
            }
        case .medium:
            VStack(alignment: .leading, spacing: 8) {
                Header(state: state, link: monitor.link, showsKind: true)
                Readouts(readout: monitor.readout, units: state.units, size: size.valueSize, vertical: false)
                graph
            }
        case .large:
            VStack(alignment: .leading, spacing: 14) {
                Header(state: state, link: monitor.link, showsKind: true)
                Readouts(readout: monitor.readout, units: state.units, size: size.valueSize, vertical: false)
                graph
            }
        case .extraLarge:
            HStack(alignment: .top, spacing: 26) {
                VStack(alignment: .leading, spacing: 0) {
                    Header(state: state, link: monitor.link, showsKind: false)
                    Spacer(minLength: 16)
                    Readouts(readout: monitor.readout, units: state.units, size: size.valueSize, vertical: true)
                    Spacer(minLength: 16)
                    StatsPanel(readout: monitor.readout, link: monitor.link, units: state.units)
                }
                .frame(width: 236, alignment: .leading)
                graph
                    .padding(.top, Config.controlSize + 6)           // clear of the hover buttons
            }
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: Config.controlSpacing) {
            HStack(spacing: Config.controlSpacing) {
                if state.hovering {
                    control(state.units == .bits ? "b.circle" : "speedometer", index: 0) {
                        state.units = state.units == .bits ? .bytes : .bits
                        state.flash(state.units == .bits ? "Showing Mbps" : "Showing MB/s")
                    }
                    control("arrow.counterclockwise", index: 1) {
                        monitor.resetPeaks()
                        state.flash("Peaks reset")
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

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let state = WidgetState()
    let monitor = NetMonitor()
    var subscriptions = Set<AnyCancellable>()
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var resizeStartCard = CGSize.zero
    var dragTarget: CGPoint?
    var others: [CGRect]?                         // other widgets' cards, cached during a drag
    var container: CardContainerView!

    func applicationDidFinishLaunching(_ note: Notification) {
        monitor.span = state.span.seconds
        monitor.start()
        makeWindow()
        makeMenuBarItem()
        observeSystem()
        connectHub()

        state.$span.sink { [weak self] s in MainActor.assumeIsolated { self?.monitor.span = s.seconds } }
            .store(in: &subscriptions)
        // Optional live speed in the menu bar.
        Publishers.CombineLatest3(monitor.readout.$down, monitor.readout.$up, state.$menuBarSpeed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] d, u, on in MainActor.assumeIsolated { self?.updateMenuBar(d, u, on) } }
            .store(in: &subscriptions)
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

        let host = DragHostingView(rootView: NetWidgetView(state: state, monitor: monitor))
        host.onDoubleClick = { [weak self] in
            guard let self else { return }
            self.state.units = self.state.units == .bits ? .bytes : .bits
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
        window.setFrameOrigin(snapped(Placement.topRight.origin(for: window.frame.size, in: screen.visibleFrame)))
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
        case "units": setUnits(hubItem(value))
        case "span": setSpan(hubItem(value))
        case "menuBarSpeed": state.menuBarSpeed = on
        case "resetPeaks": resetPeaks()
        case "openNetworkSettings": openNetworkSettings()
        default: break
        }
    }

    // MARK: Menu bar

    private func makeMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Network Widget")
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateMenuBar(_ down: Double, _ up: Double, _ on: Bool) {
        guard let button = statusItem?.button else { return }
        guard on else {
            if button.title != "" { button.title = "" }
            return
        }
        let d = Format.rate(down, state.units), u = Format.rate(up, state.units)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        button.attributedTitle = NSAttributedString(string: " ↓\(d.value) \(d.unit)  ↑\(u.value) \(u.unit)",
                                                    attributes: [.font: font])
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

        let r = monitor.readout
        let d = Format.rate(r.down, state.units), u = Format.rate(r.up, state.units)
        let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        info.attributedTitle = NSAttributedString(
            string: "↓ \(d.value) \(d.unit)  ·  ↑ \(u.value) \(u.unit)  ·  \(monitor.link.kind ?? "Offline")",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                         .foregroundColor: NSColor.secondaryLabelColor])
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        menu.addItem(submenu("Theme", Theme.allCases.map {
            item($0.rawValue, #selector(setTheme(_:)), value: $0.rawValue, on: state.theme == $0)
        }))
        menu.addItem(submenu("Size", WidgetSize.allCases.map {
            item("\($0.rawValue) (\($0.grid))", #selector(setSizePreset(_:)), value: $0.rawValue, on: state.size == $0)
        }))
        menu.addItem(submenu("Position", Placement.allCases.map {
            item($0.rawValue, #selector(setPlacement(_:)), value: $0.rawValue)
        }))
        menu.addItem(.separator())
        menu.addItem(submenu("Units", Units.allCases.map {
            item($0.rawValue, #selector(setUnits(_:)), value: $0.rawValue, on: state.units == $0)
        }))
        menu.addItem(submenu("Graph Shows", GraphSpan.allCases.map {
            item($0.rawValue, #selector(setSpan(_:)), value: $0.rawValue, on: state.span == $0)
        }))
        menu.addItem(item("Show Speed in Menu Bar", #selector(toggleMenuBarSpeed), on: state.menuBarSpeed))
        menu.addItem(.separator())
        menu.addItem(item("Reset Peaks", #selector(resetPeaks)))
        menu.addItem(item("Network Settings…", #selector(openNetworkSettings)))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Network Widget", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc func setTheme(_ sender: NSMenuItem) {
        guard let t = (sender.representedObject as? String).flatMap(Theme.init) else { return }
        state.theme = t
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

    @objc func setUnits(_ sender: NSMenuItem) {
        guard let u = (sender.representedObject as? String).flatMap(Units.init) else { return }
        state.units = u
    }

    @objc func setSpan(_ sender: NSMenuItem) {
        guard let s = (sender.representedObject as? String).flatMap(GraphSpan.init) else { return }
        state.span = s
    }

    @objc func toggleMenuBarSpeed() { state.menuBarSpeed.toggle() }

    @objc func resetPeaks() {
        monitor.resetPeaks()
        state.flash("Peaks reset")
    }

    @objc func openNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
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
