// WidgetShared.swift — the look and behaviour shared by the desktop widgets (first written for
// QuoteWidget): themes, native Liquid Glass, wallpaper tint, edges, pointer sheen,
// grid placement, the snapping window and the drag/resize hosting view.

import AppKit
import SwiftUI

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

/// Text tones matched to macOS desktop widgets: never pure white.
enum Ink {
    /// A light, slightly cool grey: soft on the eyes but still clearly "white" on dark glass.
    static let tone = Color(red: 0.87, green: 0.87, blue: 0.89)
    static let primary = tone.opacity(0.84)                   // quote
    static let secondary = tone.opacity(0.5)                  // author, date
    static let tertiary = tone.opacity(0.3)                   // dash
}

/// Tiny helper for enum settings stored in UserDefaults.
func loadPref<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
    T(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? fallback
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

    /// The window's size is set by the widget, never by its content. Without this, every redraw
    /// (a number ticking once a second) re-measures the whole card to update window constraints.
    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) { fatalError() }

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

/// Holds the widget: a GPU-drawn contact shadow underneath, the SwiftUI card on top.
/// (A SwiftUI `.shadow` re-blurs the whole card on the CPU every time anything inside it changes.)
final class CardContainerView: NSView {
    private let contact = CALayer()
    private let edgeMask = CAShapeLayer()
    var cardSize: CGSize = .zero { didSet { needsLayout = true } }
    var cornerRadius: CGFloat = 22
    var inset: CGFloat = 24

    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(contact)
        contact.shadowColor = NSColor.black.cgColor
        contact.shadowOpacity = 0.2
        contact.shadowRadius = 3
        contact.shadowOffset = CGSize(width: 0, height: -1)      // 1 pt down
        contact.mask = edgeMask
        edgeMask.fillRule = .evenOdd
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setHovering(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.45)
        contact.shadowOpacity = on ? 0.3 : 0.2
        contact.shadowRadius = on ? 6 : 3
        contact.shadowOffset = CGSize(width: 0, height: on ? -2 : -1)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The card sits at the top-left of the shadow padding (sizes change around the top-left corner).
        let card = CGRect(x: inset, y: bounds.height - inset - cardSize.height,
                          width: cardSize.width, height: cardSize.height)
        contact.frame = bounds
        contact.shadowPath = CGPath(roundedRect: card, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        // Only outside the card, so it never darkens the glass.
        let m = CGMutablePath()
        m.addRect(bounds.insetBy(dx: -20, dy: -20))
        m.addPath(CGPath(roundedRect: card, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        edgeMask.frame = bounds
        edgeMask.path = m
        CATransaction.commit()
    }
}
