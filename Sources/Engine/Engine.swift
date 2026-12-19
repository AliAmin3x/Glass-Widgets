// Widget Engine — hosts the Widget Pack (14 desktop widgets) in one lightweight process.
//
// Every widget gets the same card as the standalone widgets: native Liquid Glass or a theme,
// Apple's fixed sizes, grid snapping that never overlaps another widget, hidden in Mission
// Control. Widgets that are switched off cost nothing: no window, no timers. Anything that moves
// is drawn with Core Animation on the GPU; text redraws only when it changes.

import AppKit
import Combine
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
    static func controlsWidth(_ n: Int) -> CGFloat {
        CGFloat(n) * controlSize + CGFloat(max(0, n - 1)) * controlSpacing
    }
}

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
    var padding: CGFloat {
        switch self { case .small: 14; case .medium: 16; case .large: 18; case .extraLarge: 22 }
    }

    static func nearest(to s: CGSize, among options: [WidgetSize]) -> WidgetSize {
        options.min { a, b in
            func d(_ w: WidgetSize) -> CGFloat {
                abs(log(max(s.width, 40) / w.card.width)) + abs(log(max(s.height, 40) / w.card.height))
            }
            return d(a) < d(b)
        } ?? .medium
    }
}

let inkStrong = Ink.tone.opacity(0.92)
let inkSoft = Ink.tone.opacity(0.58)
let inkFaint = Ink.tone.opacity(0.3)

/// Settings of one widget, stored in the engine's defaults as "<widget>.<key>".
struct Prefs {
    let id: String
    private var d: UserDefaults { .standard }
    func key(_ k: String) -> String { "\(id).\(k)" }
    func string(_ k: String) -> String? { d.string(forKey: key(k)) }
    func string(_ k: String, _ fallback: String) -> String { d.string(forKey: key(k)) ?? fallback }
    func bool(_ k: String, _ fallback: Bool) -> Bool { d.object(forKey: key(k)) as? Bool ?? fallback }
    func int(_ k: String, _ fallback: Int) -> Int { d.object(forKey: key(k)) as? Int ?? fallback }
    func double(_ k: String, _ fallback: Double) -> Double { d.object(forKey: key(k)) as? Double ?? fallback }
    func strings(_ k: String) -> [String]? { d.stringArray(forKey: key(k)) }
    func data(_ k: String) -> Data? { d.data(forKey: key(k)) }
    func set(_ v: Any?, _ k: String) { d.set(v, forKey: key(k)) }
}

// MARK: - What a widget provides

struct HoverControl {
    let symbol: String
    let action: () -> Void
}

/// Shared, per-window state the card chrome needs.
final class HostState: ObservableObject {
    @Published var size: WidgetSize
    @Published var theme: Theme
    @Published var hovering = false
    @Published var paused = false
    @Published var appeared = false
    @Published var glassTint: NSColor?
    @Published var toast: String?
    let pointer = PointerState()

    init(size: WidgetSize, theme: Theme) {
        self.size = size
        self.theme = theme
    }

    var windowSize: CGSize {
        CGSize(width: size.card.width + Config.shadowPadding * 2, height: size.card.height + Config.shadowPadding * 2)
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

@MainActor
protocol PackWidget: AnyObject {
    var id: String { get }
    var sizes: [WidgetSize] { get }
    var defaultSize: WidgetSize { get }
    var defaultTheme: Theme { get }
    /// Paints its own full-bleed background (photos, music art) instead of the theme.
    var ownsBackground: Bool { get }
    /// Takes typing (Quick Notes): its window may become key.
    var wantsKeyboard: Bool { get }
    var controls: [HoverControl] { get }
    func start(_ host: HostState)
    func stop()
    func setPaused(_ paused: Bool)
    func view(_ host: HostState) -> AnyView
    /// Points (card coordinates, top-left origin) where clicks go to the widget, not to dragging.
    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool
    func doubleClick()
    func hub(_ key: String, _ value: String)
}

extension PackWidget {
    var defaultTheme: Theme { .glass }
    var ownsBackground: Bool { false }
    var wantsKeyboard: Bool { false }
    func setPaused(_ paused: Bool) {}
    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { false }
    func doubleClick() {}
    func hub(_ key: String, _ value: String) {}
}

// MARK: - Card chrome

struct CardView: View {
    @ObservedObject var host: HostState
    let content: AnyView
    let controls: () -> [HoverControl]           // read on each render, so icons follow state
    let ownsBackground: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Config.cornerRadius, style: .continuous)
        ZStack {
            if !ownsBackground { background }
            PointerSheen(pointer: host.pointer, visible: host.hovering, radius: 220)
            content
        }
        .frame(width: host.size.card.width, height: host.size.card.height)
        .clipShape(shape)
        .overlay(NativeEdge(radius: Config.cornerRadius, bright: host.hovering))
        .overlay(alignment: .topTrailing) { controlStrip }
        .overlay(alignment: .bottomTrailing) {
            ResizeGrip()
                .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 12, height: 12)
                .padding(9)
                .opacity(host.hovering ? 1 : 0)
        }
        .overlay(alignment: .top) {
            if let t = host.toast {
                Text(t)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(inkStrong)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(.black.opacity(0.35)))
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(.easeInOut(duration: 0.4), value: host.hovering)
        .opacity(host.appeared ? 1 : 0)
        .padding(Config.shadowPadding)
    }

    @ViewBuilder private var background: some View {
        if host.theme.isGlass {
            NativeGlass(cornerRadius: Config.cornerRadius, clear: host.theme == .clearGlass, tint: host.glassTint)
        } else {
            FlowingBackground(colors: host.theme.colors, paused: host.paused)
            RadialGradient(colors: [.clear, .black.opacity(0.35)], center: .center, startRadius: 60, endRadius: 420)
        }
    }

    private var controlStrip: some View {
        GlassEffectContainer(spacing: Config.controlSpacing) {
            HStack(spacing: Config.controlSpacing) {
                if host.hovering {
                    ForEach(Array(controls().enumerated()), id: \.offset) { i, c in
                        Button(action: c.action) {
                            Image(systemName: c.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Ink.tone.opacity(0.88))
                                .frame(width: Config.controlSize, height: Config.controlSize)
                                .contentShape(Circle())
                                .glassEffect(.regular.tint(.white.opacity(0.06)).interactive(), in: .circle)
                        }
                        .buttonStyle(.plain)
                        .frame(width: Config.controlSize, height: Config.controlSize)
                        .transition(.opacity.combined(with: .scale(scale: 0.6))
                            .animation(.spring(duration: 0.45, bounce: 0.3).delay(Double(i) * 0.04)))
                    }
                }
            }
        }
        .frame(width: Config.controlsWidth(controls().count), height: Config.controlSize, alignment: .trailing)
        .padding(Config.controlInset)
        .animation(.spring(duration: 0.45, bounce: 0.25), value: host.hovering)
    }
}

/// A borderless window that may take typing when its widget needs it.
final class EngineWindow: NSWindow {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.12 }
}

// MARK: - Host: one window per widget that's switched on

@MainActor
final class WidgetHost {
    let widget: PackWidget
    let state: HostState
    let prefs: Prefs
    private(set) var window: EngineWindow!
    private var container: CardContainerView!
    private var observers: [NSObjectProtocol] = []
    private var resizeStartCard = CGSize.zero
    private var dragTarget: CGPoint?
    private var others: [CGRect]?
    private var tintWork: DispatchWorkItem?

    /// The engine's widgets, so each can avoid the others even before macOS lists their windows.
    private static var live: [ObjectIdentifier: WidgetHost] = [:]

    init(widget: PackWidget) {
        self.widget = widget
        prefs = Prefs(id: widget.id)
        var size = WidgetSize(rawValue: prefs.string("widgetSize", "")) ?? widget.defaultSize
        if !widget.sizes.contains(size) { size = widget.defaultSize }
        state = HostState(size: size, theme: Theme(rawValue: prefs.string("theme", "")) ?? widget.defaultTheme)
        makeWindow()
        WidgetHost.live[ObjectIdentifier(self)] = self
        widget.start(state)
    }

    func close() {
        WidgetHost.live[ObjectIdentifier(self)] = nil
        widget.stop()
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    // MARK: Window

    private func makeWindow() {
        let w = EngineWindow(contentRect: CGRect(origin: .zero, size: state.windowSize),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]
        w.allowsKey = widget.wantsKeyboard
        window = w

        let host = DragHostingView(rootView: CardView(host: state, content: widget.view(state),
                                                      controls: { [weak widget] in widget?.controls ?? [] }, ownsBackground: widget.ownsBackground))
        host.onDoubleClick = { [weak self] in self?.widget.doubleClick() }
        host.onHover = { [weak self] inside in
            guard let self else { return }
            self.state.hovering = inside
            self.container.setHovering(inside)
        }
        host.onMouseMove = { [weak self] p in self?.trackPointer(p) }
        host.isResizeZone = { [weak self] p in self?.isInResizeCorner(p) ?? false }
        host.isControlZone = { [weak self] p in
            guard let self else { return false }
            if self.isInControls(p) { return true }
            guard let c = self.cardPoint(p) else { return false }
            let hit = self.widget.isInteractive(c, size: self.state.size)
            if hit && self.widget.wantsKeyboard {
                Focus.borrow()
                self.window.makeKey()
            }
            return hit
        }
        host.onDrag = { [weak self] free in
            guard let self else { return }
            let target = self.snapped(free)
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
            self.setSize(WidgetSize.nearest(to: wanted, among: self.widget.sizes))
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
        w.contentView = container
        w.setContentSize(state.windowSize)        // the card no longer sizes the window itself
        position()
        if !prefs.bool("widgetHidden", false) { w.orderFrontRegardless() }
        withAnimation(.easeOut(duration: 0.8)) { state.appeared = true }

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.prefs.set(NSStringFromPoint(self.window.frame.origin), "origin")
                self.scheduleTint()
            }
        })
        if widget.wantsKeyboard {
            // Quick Notes: when you click away from the note, focus goes back where it was.
            observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated {
                    DispatchQueue.main.async { if NSApp.keyWindow == nil && NSApp.modalWindow == nil { Focus.giveBack() } }
                }
            })
        }
        observers.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w,
                                        queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visible = self.window.occlusionState.contains(.visible)
                if self.state.paused == visible {
                    self.state.paused = !visible
                    self.widget.setPaused(!visible)
                }
                if !visible { self.state.hovering = false }
            }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleTint() }
        })
        refreshTint()
    }

    private func scheduleTint() {
        tintWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshTint() } }
        tintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func refreshTint() {
        guard state.theme.isGlass, !widget.ownsBackground else { return }
        let pad = Config.shadowPadding
        let tint = WallpaperTint.color(behind: window.frame.insetBy(dx: pad, dy: pad))
        if tint != state.glassTint { state.glassTint = tint }
    }

    func position() {
        if let raw = prefs.string("origin") {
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

    /// Every other desktop widget's card (the standalone ones and this engine's other windows).
    func otherWidgetCards() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
              let mainHeight = NSScreen.screens.first?.frame.height else { return [] }
        let mine = window.windowNumber
        let layer = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        let pad = Config.shadowPadding
        let ids: Set<String> = ["local.quotewidget", "local.netwidget", "local.clockwidget", "local.skywidget",
                                "local.syswidget"]
        let siblings = WidgetHost.live.values.filter { $0 !== self && $0.window.isVisible }
            .map { $0.window.frame.insetBy(dx: pad, dy: pad) }
        return siblings + list.compactMap { w in
            guard (w[kCGWindowNumber as String] as? Int) != mine,
                  let pid = w[kCGWindowOwnerPID as String] as? Int32,
                  let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, ids.contains(id),
                  (w[kCGWindowLayer as String] as? Int) == layer,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 150, r.height > 150 else { return nil }
            return CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height).insetBy(dx: pad, dy: pad)
        }
    }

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
            CGRect(x: f.minX + m + CGFloat(c) * pitch, y: f.maxY - m - CGFloat(r) * pitch - card.height,
                   width: card.width, height: card.height)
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
        window.contentView?.bounds.insetBy(dx: Config.shadowPadding, dy: Config.shadowPadding) ?? .zero
    }

    /// Window point → card point, top-left origin.
    private func cardPoint(_ p: NSPoint) -> CGPoint? {
        let c = cardRect
        guard c.contains(p) else { return nil }
        return CGPoint(x: p.x - c.minX, y: c.maxY - p.y)
    }

    private func isInResizeCorner(_ p: NSPoint) -> Bool {
        let c = cardRect, zone: CGFloat = 22
        return p.x > c.maxX - zone && p.x < c.maxX + 6 && p.y > c.minY - 6 && p.y < c.minY + zone
    }

    private func isInControls(_ p: NSPoint) -> Bool {
        guard state.hovering, !widget.controls.isEmpty else { return false }
        let c = cardRect
        let w = Config.controlsWidth(widget.controls.count)
        let r = CGRect(x: c.maxX - Config.controlInset - w, y: c.maxY - Config.controlInset - Config.controlSize,
                       width: w, height: Config.controlSize).insetBy(dx: -4, dy: -4)
        return r.contains(p)
    }

    private func trackPointer(_ p: NSPoint) {
        let c = cardRect
        guard c.width > 0 else { return }
        state.pointer.position = CGPoint(x: (p.x - c.minX) / c.width, y: 1 - (p.y - c.minY) / c.height)
    }

    func setSize(_ newSize: WidgetSize) {
        guard widget.sizes.contains(newSize),
              newSize != state.size || window.frame.size != state.windowSize else { return }
        let topLeft = CGPoint(x: window.frame.minX, y: window.frame.maxY)
        withAnimation(.easeInOut(duration: 0.25)) { state.size = newSize }
        prefs.set(newSize.rawValue, "widgetSize")
        container.cardSize = newSize.card
        let size = state.windowSize
        window.setFrame(CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height),
                        display: true)
    }

    // MARK: Commands (from the Hub or the menu)

    func command(_ key: String, _ value: String) {
        switch key {
        case "widgetSize":
            guard let s = WidgetSize(rawValue: value) else { return }
            others = otherWidgetCards()
            setSize(s)
            glide(to: snapped(window.frame.origin))
            others = nil
        case "theme":
            guard let t = Theme(rawValue: value) else { return }
            prefs.set(t.rawValue, "theme")
            withAnimation(.easeInOut(duration: 0.4)) { state.theme = t }
            refreshTint()
        case "placement":
            guard let p = Placement(rawValue: value), let screen = NSScreen.screens.first else { return }
            glide(to: snapped(p.origin(for: window.frame.size, in: screen.visibleFrame)), duration: 0.35)
        case "widgetHidden":
            let on = value == "1"
            prefs.set(on, "widgetHidden")
            if on { window.orderOut(nil) } else { window.orderFrontRegardless() }
        default:
            widget.hub(key, value)
        }
    }
}

// MARK: - Shared pieces

/// A gauge ring drawn by Core Animation. It eases to new values, or drains linearly over a
/// duration (the focus timer) with a single GPU animation and no per-second work.
@MainActor
final class RingLayerView: NSView {
    private let track = CAShapeLayer()
    private let gradient = CAGradientLayer()
    private let arc = CAShapeLayer()
    private var value: CGFloat = -1
    private var drainToken: Double = -1
    var lineWidth: CGFloat = 8 { didSet { needsLayout = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(gradient)
        track.fillColor = nil
        track.strokeColor = NSColor.white.withAlphaComponent(0.11).cgColor
        track.lineCap = .round
        arc.fillColor = nil
        arc.strokeColor = NSColor.white.cgColor
        arc.lineCap = .round
        arc.strokeEnd = 0
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        gradient.mask = arc
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let b = bounds
        let r = (min(b.width, b.height) - lineWidth) / 2
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: b.midX, y: b.midY), radius: max(1, r), startAngle: .pi / 2,
                    endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for l in [track, arc] { l.path = path; l.lineWidth = lineWidth; l.frame = b }
        gradient.frame = b
        CATransaction.commit()
    }

    func setColors(_ c: (NSColor, NSColor)) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gradient.colors = [c.0.cgColor, c.1.cgColor, c.0.cgColor]
        gradient.locations = [0, 0.72, 1]
        CATransaction.commit()
    }

    func set(_ v: Double) {
        let target = CGFloat(min(1, max(0, v)))
        drainToken = -1
        guard target != value else { return }
        let from = arc.presentation()?.strokeEnd ?? 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arc.strokeEnd = target
        CATransaction.commit()
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = from
        a.toValue = target
        a.duration = value < 0 ? 1.1 : 0.8
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        arc.add(a, forKey: "value")
        value = target
    }

    /// Runs from `from` down to 0 over `seconds`, entirely on the GPU. `token` identifies the run,
    /// so re-renders don't restart it.
    func drain(from: Double, seconds: Double, token: Double) {
        guard token != drainToken else { return }
        drainToken = token
        value = -2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arc.strokeEnd = 0
        CATransaction.commit()
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = from
        a.toValue = 0
        a.duration = max(0.1, seconds)
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        arc.add(a, forKey: "value")
    }
}

struct Ring: NSViewRepresentable {
    var value: Double
    var colors: (NSColor, NSColor)
    var lineWidth: CGFloat
    var drain: (from: Double, seconds: Double, token: Double)?

    func makeNSView(context: Context) -> RingLayerView {
        let v = RingLayerView()
        v.lineWidth = lineWidth
        v.setColors(colors)
        DispatchQueue.main.async { apply(v) }
        return v
    }

    func updateNSView(_ v: RingLayerView, context: Context) {
        v.lineWidth = lineWidth
        v.setColors(colors)
        apply(v)
    }

    private func apply(_ v: RingLayerView) {
        if let d = drain { v.drain(from: d.from, seconds: d.seconds, token: d.token) } else { v.set(value) }
    }
}

enum Palette {
    static func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    static let blue = (c(0x64D2FF), c(0x3A8BFF))
    static let purple = (c(0xD08CFF), c(0xFF6FB5))
    static let green = (c(0x5EE38A), c(0xC4F25C))
    static let orange = (c(0xFFB340), c(0xFFDD55))
    static let red = (c(0xFF9F0A), c(0xFF5E57))
    static let teal = (c(0x5CE1E6), c(0x4FA8FF))
}

extension Color {
    init(_ ns: NSColor) { self.init(nsColor: ns) }
}

/// A small header used by several widgets: symbol, title, and an optional trailing note.
struct WidgetHeader: View {
    let symbol: String
    let title: String
    var trailing: String?
    var tint: Color = inkSoft

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
            }
        }
    }
}

/// Simple modal questions, asked from the Hub's actions.
@MainActor
enum Ask {
    static func text(_ title: String, _ info: String, value: String = "", placeholder: String = "",
                     multiline: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let field: NSTextField
        if multiline {
            field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 72))
            field.cell?.wraps = true
            field.cell?.isScrollable = false
        } else {
            field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 24))
        }
        field.stringValue = value
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        Focus.borrow()
        alert.window.initialFirstResponder = field
        guard alert.runModalReturningFocus() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func choice(_ title: String, _ info: String, options: [String], selected: String?) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let pop = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        pop.addItems(withTitles: options)
        if let selected { pop.selectItem(withTitle: selected) }
        alert.accessoryView = pop
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        Focus.borrow()
        guard alert.runModalReturningFocus() == .alertFirstButtonReturn else { return nil }
        return pop.titleOfSelectedItem
    }

    static func event(_ title: String, name: String = "", date: Date) -> (String, Date)? {
        let alert = NSAlert()
        alert.messageText = title
        let box = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
        let field = NSTextField(frame: CGRect(x: 0, y: 34, width: 300, height: 24))
        field.placeholderString = "What are you counting down to?"
        field.stringValue = name
        let picker = NSDatePicker(frame: CGRect(x: 0, y: 2, width: 300, height: 26))
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinute]
        picker.dateValue = date
        box.addSubview(field)
        box.addSubview(picker)
        alert.accessoryView = box
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        Focus.borrow()
        alert.window.initialFirstResponder = field
        guard alert.runModalReturningFocus() == .alertFirstButtonReturn else { return nil }
        let n = field.stringValue.trimmingCharacters(in: .whitespaces)
        return (n.isEmpty ? "Countdown" : n, picker.dateValue)
    }
}

/// Runs a command line tool off the main thread and hands back its output.
enum Shell {
    static func run(_ tool: String, _ args: [String], cwd: String? = nil, timeout: Double = 10) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let deadline = DispatchTime.now() + timeout
        DispatchQueue.global().asyncAfter(deadline: deadline) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Focus

/// The engine is a background app. When it must show a dialog (or take typing for Quick Notes)
/// it borrows focus, and gives it straight back to the app you were in afterwards. Left active with
/// no window of its own, a background app confuses Stage Manager into not hiding the desktop.
@MainActor
enum Focus {
    private static var previous: NSRunningApplication?

    static func borrow() {
        if !NSApp.isActive {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previous = front }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func giveBack() {
        guard NSApp.isActive else { previous = nil; return }
        if let p = previous, !p.isTerminated {
            p.activate()
        } else if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            finder.activate()
        }
        previous = nil
    }
}

extension NSAlert {
    @MainActor func runModalReturningFocus() -> NSApplication.ModalResponse {
        let r = runModal()
        Focus.giveBack()
        return r
    }
}

extension NSSavePanel {
    @MainActor func runModalReturningFocus() -> NSApplication.ModalResponse {
        let r = runModal()
        Focus.giveBack()
        return r
    }
}
