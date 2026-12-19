// The Widget Pack's device and media widgets: Battery, Clipboard, Launcher, Now Playing.

import AppKit
import IOKit
import IOKit.ps
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

// MARK: - Battery & Devices

struct Gadget: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let kind: String
    let level: Int
}

@MainActor
final class BatteryWidget: ObservableObject, PackWidget {
    let id = "battery"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "battery")
    private var source: CFRunLoopSource?
    private var deviceTimer: Timer?

    @Published var percent = 0
    @Published var charging = false
    @Published var plugged = false
    @Published var minutesLeft: Int?
    @Published var health: Int?
    @Published var cycles: Int?
    @Published var hasBattery = true
    @Published var gadgets: [Gadget] = []
    /// Devices macOS lists as power sources (headsets such as JBL or Sony report battery this way).
    private var accessories: [Gadget] = []
    /// Devices from the Bluetooth report (AirPods, Magic Mouse and other Apple devices).
    private var bluetooth: [Gadget] = []
    private var kinds: [String: String] = [:]

    private func mergeGadgets() {
        var byName: [String: Gadget] = [:]
        for g in bluetooth + accessories {                       // the live power-source reading wins
            byName[g.name] = Gadget(name: g.name, kind: kinds[g.name] ?? g.kind, level: g.level)
        }
        let merged = byName.values.sorted { $0.name < $1.name }
        if merged != gadgets { gadgets = merged }
    }
    @Published var paused = false

    var controls: [HoverControl] {
        [HoverControl(symbol: "arrow.clockwise") { [weak self] in self?.readGadgets() }]
    }

    func start(_ host: HostState) {
        read()
        // Woken by the system whenever the power source changes: no polling for the Mac's battery.
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let s = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<BatteryWidget>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.read() }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
            source = s
        }
        readGadgets()
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read(); self?.readGadgets() }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        deviceTimer = t
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        deviceTimer?.invalidate()
    }

    func setPaused(_ p: Bool) {
        paused = p
        if !p { read() }
    }

    func doubleClick() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }

    func read() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            hasBattery = false
            return
        }
        let sources = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
        accessories = BatteryWidget.accessorySources().compactMap { d in
            guard (d[kIOPSTypeKey] as? String) != kIOPSInternalBatteryType,
                  (d[kIOPSIsPresentKey] as? Bool) ?? true,
                  let name = d[kIOPSNameKey] as? String,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int else { return nil }
            let max = Swift.max(1, d[kIOPSMaxCapacityKey] as? Int ?? 100)
            let kind = (d["Accessory Category"] as? String) ?? (d[kIOPSTransportTypeKey] as? String) ?? ""
            return Gadget(name: name, kind: kind.isEmpty ? "Headphones" : kind,
                          level: Int((Double(cur) / Double(max) * 100).rounded()))
        }
        mergeGadgets()
        guard let ps = sources.first(where: { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType }) else {
            hasBattery = false
            return
        }
        let cur = ps[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = ps[kIOPSMaxCapacityKey] as? Int ?? 100
        percent = Int((Double(cur) / Double(Swift.max(1, max)) * 100).rounded())
        charging = ps[kIOPSIsChargingKey] as? Bool ?? false
        plugged = (ps[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        let mins = charging ? ps[kIOPSTimeToFullChargeKey] as? Int : ps[kIOPSTimeToEmptyKey] as? Int
        minutesLeft = (mins ?? -1) > 0 ? mins : nil

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            func num(_ k: String) -> Int? {
                IORegistryEntryCreateCFProperty(service, k as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Int
            }
            cycles = num("CycleCount")
            let data = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            let design = num("DesignCapacity") ?? data?["DesignCapacity"] as? Int
            if let design, design > 0,
               let full = num("NominalChargeCapacity") ?? data?["NominalChargeCapacity"] as? Int ?? num("AppleRawMaxCapacity") {
                health = Swift.min(100, Int((Double(full) / Double(design) * 100).rounded()))
            }
        }
    }

    /// Headsets and other accessories macOS tracks as power sources (what `pmset -g accps` shows).
    /// The public list only has the Mac's own battery; this call, looked up at runtime, has them all.
    /// If a future macOS removes it, the widget just falls back to the Bluetooth report.
    nonisolated static func accessorySources() -> [[String: Any]] {
        typealias ByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let sym = dlsym(h, "IOPSCopyPowerSourcesByType"),
              let info = unsafeBitCast(sym, to: ByType.self)(0)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
    }

    /// AirPods, mice, keyboards… whatever Bluetooth reports a battery for. Read every 5 minutes.
    func readGadgets() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let out = Shell.run("/usr/sbin/system_profiler", ["-json", "SPBluetoothDataType"], timeout: 8),
                  let data = out.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let bt = (root["SPBluetoothDataType"] as? [[String: Any]])?.first else { return }
            var found: [Gadget] = []
            var kinds: [String: String] = [:]
            for dev in bt["device_connected"] as? [[String: Any]] ?? [] {
                for (name, raw) in dev {
                    guard let info = raw as? [String: Any] else { continue }
                    kinds[name] = info["device_minorType"] as? String
                    let levels = info.filter { $0.key.lowercased().contains("batterylevel") }
                        .compactMap { Int(($0.value as? String ?? "").filter(\.isNumber)) }
                    guard let level = levels.min() else { continue }
                    found.append(Gadget(name: name, kind: info["device_minorType"] as? String ?? "", level: level))
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A connected device the report knows the type of, but not the battery, still
                    // tells us what icon to use for a power-source reading of the same name.
                    self.bluetooth = found
                    self.kinds = kinds
                    self.mergeGadgets()
                }
            }
        }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "refresh": read(); readGadgets()
        case "openBattery": doubleClick()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(BatteryView(w: self, host: host)) }
}

/// The liquid: a gently rolling wave whose motion is one Core Animation loop on the GPU.
final class LiquidLayerView: NSView {
    private let back = CAShapeLayer()
    private let front = CAShapeLayer()
    private let holder = CALayer()
    var level: CGFloat = 0.5 { didSet { if oldValue != level { needsLayout = true } } }
    var colors: (NSColor, NSColor) = Palette.green { didSet { recolor() } }
    var moving = true { didSet { if oldValue != moving { updateMotion() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(holder)
        holder.addSublayer(back)
        holder.addSublayer(front)
        recolor()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func recolor() {
        back.fillColor = colors.0.withAlphaComponent(0.28).cgColor
        front.fillColor = colors.0.withAlphaComponent(0.5).cgColor
    }

    private func wave(width: CGFloat, height: CGFloat, top: CGFloat, amp: CGFloat, phase: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let wl = width / 2           // two waves across the view; the path is twice as wide so it can scroll
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 0, y: top))
        var x: CGFloat = 0
        while x <= width * 2 {
            p.addLine(to: CGPoint(x: x, y: top + amp * sin((x / wl) * 2 * .pi + phase)))
            x += 4
        }
        p.addLine(to: CGPoint(x: width * 2, y: 0))
        p.closeSubpath()
        _ = height
        return p
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let b = bounds
        holder.frame = b
        let top = b.height * level
        let amp = level > 0.97 || level < 0.03 ? 1.5 : 4
        back.path = wave(width: b.width, height: b.height, top: top + 2, amp: amp, phase: .pi)
        front.path = wave(width: b.width, height: b.height, top: top, amp: amp, phase: 0)
        for l in [back, front] { l.frame = CGRect(x: 0, y: 0, width: b.width * 2, height: b.height) }
        CATransaction.commit()
        updateMotion()
    }

    private func updateMotion() {
        for (l, d) in [(front, 4.0), (back, 6.5)] {
            l.removeAnimation(forKey: "roll")
            guard moving, bounds.width > 0 else { continue }
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = 0
            a.toValue = -bounds.width / 2              // one wavelength: the loop is seamless
            a.duration = d
            a.repeatCount = .infinity
            l.add(a, forKey: "roll")
        }
    }
}

struct Liquid: NSViewRepresentable {
    var level: Double
    var colors: (NSColor, NSColor)
    var moving: Bool
    func makeNSView(context: Context) -> LiquidLayerView { LiquidLayerView() }
    func updateNSView(_ v: LiquidLayerView, context: Context) {
        v.colors = colors
        v.level = CGFloat(level)
        v.moving = moving
    }
}

struct BatteryView: View {
    @ObservedObject var w: BatteryWidget
    @ObservedObject var host: HostState

    private var colors: (NSColor, NSColor) {
        if w.charging || w.plugged { return Palette.green }
        if w.percent <= 20 { return Palette.red }
        return w.percent <= 40 ? Palette.orange : Palette.green
    }

    private var timeText: String {
        if w.plugged && !w.charging { return w.percent >= 99 ? "Fully charged" : "Not charging" }
        guard let m = w.minutesLeft else { return w.charging ? "Charging…" : "Estimating…" }
        let t = m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
        return w.charging ? "\(t) to full" : "\(t) left"
    }

    private func gadgetSymbol(_ g: Gadget) -> String {
        let n = g.name.lowercased(), k = g.kind.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if k.contains("mouse") || n.contains("mouse") { return "magicmouse.fill" }
        if k.contains("keyboard") || n.contains("keyboard") { return "keyboard.fill" }
        if n.contains("trackpad") { return "rectangle.and.hand.point.up.left.fill" }
        if k.contains("headphone") || k.contains("headset") { return "headphones" }
        if k.contains("speaker") { return "hifispeaker.fill" }
        if k.contains("game") { return "gamecontroller.fill" }
        return "dot.radiowaves.left.and.right"
    }

    var body: some View {
        switch host.size {
        case .small: small
        case .medium: medium
        default: large
        }
    }

    private var tank: some View {
        ZStack {
            Liquid(level: Double(w.percent) / 100, colors: colors, moving: !host.paused)
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(w.percent)").font(rounded(34, .bold)).monospacedDigit()
                    Text("%").font(rounded(15, .bold)).opacity(0.7)
                }
                if w.charging || w.plugged {
                    Image(systemName: "bolt.fill").font(.system(size: 11, weight: .bold))
                }
            }
            .foregroundStyle(inkStrong)
        }
    }

    private var small: some View {
        VStack(spacing: 8) {
            tank
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 1))
            Text(timeText).font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft).lineLimit(1)
        }
        .padding(host.size.padding)
    }

    private var medium: some View {
        HStack(spacing: 16) {
            tank
                .frame(width: 112)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 1))
            VStack(alignment: .leading, spacing: 7) {
                Text("MacBook").font(.system(size: 13, weight: .semibold)).foregroundStyle(inkStrong)
                Text(timeText).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                if w.gadgets.isEmpty {
                    stats
                } else {
                    ForEach(w.gadgets.prefix(3)) { g in gadgetRow(g, bar: false) }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .padding(host.size.padding)
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let h = w.health { statRow("heart.fill", "Health", "\(h)%") }
            if let c = w.cycles { statRow("arrow.triangle.2.circlepath", "Cycles", "\(c)") }
        }
    }

    private func statRow(_ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(inkSoft).frame(width: 14)
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
            Spacer(minLength: 4)
            Text(value).font(rounded(12)).monospacedDigit().foregroundStyle(inkStrong)
        }
    }

    private func gadgetRow(_ g: Gadget, bar: Bool = true) -> some View {
        HStack(spacing: 7) {
            Image(systemName: gadgetSymbol(g)).font(.system(size: 12)).foregroundStyle(inkSoft).frame(width: 16)
            Text(g.name).font(.system(size: 12, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
            Spacer(minLength: 4)
            if bar {
                Capsule().fill(Color.white.opacity(0.1)).frame(width: 34, height: 5)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color(g.level <= 20 ? Palette.red.1 : Palette.green.0))
                            .frame(width: max(3, 34 * CGFloat(g.level) / 100), height: 5)
                    }
            }
            Text("\(g.level)%").font(rounded(11)).monospacedDigit()
                .foregroundStyle(g.level <= 20 ? Color(Palette.red.1) : inkSoft).frame(width: 32, alignment: .trailing)
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            WidgetHeader(symbol: "battery.100percent", title: "Batteries", tint: Color(colors.0))
                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            HStack(spacing: 16) {
                tank
                    .frame(width: 120, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 1))
                VStack(alignment: .leading, spacing: 8) {
                    Text("MacBook").font(.system(size: 14, weight: .semibold)).foregroundStyle(inkStrong)
                    Text(timeText).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                    Divider().overlay(Color.white.opacity(0.1))
                    stats
                    statRow("powerplug.fill", "Power", w.plugged ? "Adapter" : "Battery")
                }
            }
            VStack(spacing: 8) {
                if w.gadgets.isEmpty {
                    Text("No Bluetooth devices reporting a battery right now.")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(inkFaint)
                } else {
                    ForEach(w.gadgets.prefix(4)) { g in gadgetRow(g) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(host.size.padding)
    }
}

// MARK: - Clipboard history

struct ClipItem: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let date: Date
}

@MainActor
final class ClipboardWidget: ObservableObject, PackWidget {
    let id = "clipboard"
    let sizes: [WidgetSize] = [.medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "clipboard")
    private var timer: Timer?
    private var lastCount = NSPasteboard.general.changeCount
    private var ignoreCount = -1
    weak var host: HostState?

    /// Kept in memory only, never written to disk. Passwords (marked concealed by password managers)
    /// are skipped.
    @Published var items: [ClipItem] = []

    var controls: [HoverControl] {
        [HoverControl(symbol: "trash") { [weak self] in self?.items.removeAll() }]
    }

    func start(_ host: HostState) {
        self.host = host
        // The pasteboard has no change notification; reading its counter is a single integer, so
        // checking it once a second costs next to nothing.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() { timer?.invalidate(); items.removeAll() }

    private func check() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        guard lastCount != ignoreCount else { return }
        let types = pb.types ?? []
        let secret = types.contains { t in
            ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
             "com.agilebits.onepassword", "org.nspasteboard.AutoGeneratedType"].contains(t.rawValue)
        }
        guard !secret, let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty else { return }
        items.removeAll { $0.text == s }
        items.insert(ClipItem(text: String(s.prefix(2000)), date: Date()), at: 0)
        let keep = prefs.int("keep", 10)
        if items.count > keep { items.removeLast(items.count - keep) }
    }

    func copy(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        ignoreCount = pb.changeCount
        lastCount = pb.changeCount
        items.removeAll { $0.id == item.id }
        items.insert(ClipItem(text: item.text, date: Date()), at: 0)
        host?.flash("Copied")
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { p.y > size.padding + 22 }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "keep": prefs.set(Int(value) ?? 10, "keep")
        case "clear": items.removeAll()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(ClipboardView(w: self, host: host)) }
}

struct ClipboardView: View {
    @ObservedObject var w: ClipboardWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in list(ctx.date) }
    }

    private func list(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(symbol: "doc.on.clipboard", title: "Clipboard", trailing: w.items.isEmpty ? nil : "\(w.items.count)",
                         tint: Color(Palette.blue.0))
                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                .frame(height: 18)
            if w.items.isEmpty {
                Spacer()
                Text("Copy something and it shows up here.\nClick an item to copy it again.")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                Spacer()
            } else {
                VStack(spacing: 3) {
                    ForEach(w.items.prefix(host.size == .large ? 9 : 4)) { i in
                        Button { w.copy(i) } label: {
                            HStack(spacing: 8) {
                                Text(i.text.replacingOccurrences(of: "\n", with: " ⏎ "))
                                    .font(.system(size: 12, weight: .medium)).foregroundStyle(inkStrong)
                                    .lineLimit(host.size == .large ? 2 : 1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(ClipboardView.ago(i.date, now)).font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(inkFaint).lineLimit(1).frame(width: 30, alignment: .trailing)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(host.size.padding)
    }

    static func ago(_ d: Date, _ now: Date) -> String {
        let s = max(0, now.timeIntervalSince(d))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
}

// MARK: - Quick launcher

@MainActor
final class LauncherWidget: ObservableObject, PackWidget {
    struct Item: Identifiable, Equatable {
        var id: String { path }
        let path: String          // an app or folder path, or "shortcut:<name>"
        var name: String {
            path.hasPrefix("shortcut:") ? String(path.dropFirst(9))
                : FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
        }
        var isShortcut: Bool { path.hasPrefix("shortcut:") }
    }

    let id = "launcher"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "launcher")
    private var icons: [String: NSImage] = [:]

    @Published var items: [Item] = []

    var controls: [HoverControl] {
        [HoverControl(symbol: "plus") { [weak self] in self?.addFromPanel() }]
    }

    func start(_ host: HostState) {
        let saved = prefs.strings("items") ?? ["/System/Applications/Mail.app", "/Applications/Safari.app",
                                               "/System/Applications/Notes.app", "/System/Applications/Calendar.app",
                                               "/System/Applications/Music.app", "/System/Applications/Utilities/Terminal.app",
                                               NSHomeDirectory() + "/Downloads", "/System/Applications/System Settings.app"]
        items = saved.filter { $0.hasPrefix("shortcut:") || FileManager.default.fileExists(atPath: $0) }.map(Item.init)
    }

    func stop() { icons.removeAll() }

    func icon(_ i: Item) -> NSImage {
        if let c = icons[i.path] { return c }
        let img = i.isShortcut ? NSWorkspace.shared.icon(forFile: "/System/Applications/Shortcuts.app")
                               : NSWorkspace.shared.icon(forFile: i.path)
        img.size = NSSize(width: 64, height: 64)
        icons[i.path] = img
        return img
    }

    func open(_ i: Item) {
        if i.isShortcut {
            let name = String(i.path.dropFirst(9))
            DispatchQueue.global(qos: .userInitiated).async { _ = Shell.run("/usr/bin/shortcuts", ["run", name], timeout: 120) }
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: i.path))
        }
    }

    private func save() { prefs.set(items.map(\.path), "items") }

    func addFromPanel() {
        let panel = NSOpenPanel()
        panel.message = "Choose apps or folders to add to the launcher"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        Focus.borrow()
        guard panel.runModalReturningFocus() == .OK else { return }
        for url in panel.urls where !items.contains(where: { $0.path == url.path }) { items.append(Item(path: url.path)) }
        save()
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { true }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "add": addFromPanel()
        case "addShortcut":
            let names = (Shell.run("/usr/bin/shortcuts", ["list"]) ?? "").split(separator: "\n").map(String.init)
            guard !names.isEmpty else { return }
            if let pick = Ask.choice("Add a Shortcut", "It runs when you click it.", options: names, selected: nil) {
                items.append(Item(path: "shortcut:" + pick)); save()
            }
        case "removeItem":
            guard !items.isEmpty,
                  let pick = Ask.choice("Remove from Launcher", "", options: items.map(\.name), selected: nil) else { return }
            items.removeAll { $0.name == pick }; save()
        case "reset":
            prefs.set(nil, "items"); start(HostState(size: .medium, theme: .glass))
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(LauncherView(w: self, host: host)) }
}

struct LauncherView: View {
    @ObservedObject var w: LauncherWidget
    @ObservedObject var host: HostState

    var body: some View {
        let cols = host.size == .small ? 2 : 4
        let rows = host.size == .large ? 4 : 2
        let iconSize: CGFloat = host.size == .small ? 46 : 48
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: host.size == .large ? 14 : 8) {
            ForEach(w.items.prefix(cols * rows)) { i in
                Button { w.open(i) } label: {
                    VStack(spacing: 3) {
                        Image(nsImage: w.icon(i)).resizable().interpolation(.high).frame(width: iconSize, height: iconSize)
                        if host.size != .small {
                            Text(i.name).font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LauncherButtonStyle())
                .help(i.name)
            }
        }
        .padding(host.size.padding)
        .padding(.top, host.size == .large ? 6 : 0)
        .frame(maxHeight: .infinity, alignment: host.size == .large ? .top : .center)
    }
}

struct LauncherButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}

// MARK: - Now Playing (Apple Music and Spotify)

@MainActor
final class NowPlayingWidget: ObservableObject, PackWidget {
    let id = "nowplaying"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let ownsBackground = true
    let prefs = Prefs(id: "nowplaying")
    private var observers: [NSObjectProtocol] = []
    private var artKey = ""

    @Published var player: String?           // "Music" or "Spotify"
    @Published var title = ""
    @Published var artist = ""
    @Published var album = ""
    @Published var playing = false
    @Published var art: NSImage?

    var controls: [HoverControl] {
        [HoverControl(symbol: "backward.fill") { [weak self] in self?.command("previous track") },
         HoverControl(symbol: playing ? "pause.fill" : "play.fill") { [weak self] in self?.command("playpause") },
         HoverControl(symbol: "forward.fill") { [weak self] in self?.command("next track") }]
    }

    func start(_ host: HostState) {
        // Both players announce every change; nothing is polled.
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            observers.append(dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                let app = name.hasPrefix("com.apple") ? "Music" : "Spotify"
                let state = info["Player State"] as? String ?? ""
                let t = info["Name"] as? String ?? ""
                let a = info["Artist"] as? String ?? ""
                let al = info["Album"] as? String ?? ""
                MainActor.assumeIsolated { self?.update(app: app, state: state, title: t, artist: a, album: al) }
            })
        }
        refresh()
    }

    func stop() {
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
    }

    private func update(app: String, state: String, title t: String, artist a: String, album al: String) {
        if state == "Stopped" {
            if player == app { playing = false; if t.isEmpty { player = nil; title = ""; art = nil } }
            return
        }
        player = app
        playing = state == "Playing"
        if !t.isEmpty { title = t; artist = a; album = al }
        loadArt()
    }

    private func running(_ bundle: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
    }

    /// Asks the running player what it's doing (only at start and on request: never launches a player).
    func refresh() {
        let candidates = [("Spotify", "com.spotify.client"), ("Music", "com.apple.Music")].filter { running($0.1) }
        guard !candidates.isEmpty else { player = nil; return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for (app, _) in candidates {
                let script = """
                tell application "\(app)"
                  if player state is stopped then return ""
                  set t to current track
                  return (player state as text) & "\n" & (name of t) & "\n" & (artist of t) & "\n" & (album of t)
                end tell
                """
                guard let out = Shell.run("/usr/bin/osascript", ["-e", script], timeout: 5) else { continue }
                let parts = out.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
                guard parts.count >= 4 else { continue }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.update(app: app, state: parts[0] == "playing" ? "Playing" : "Paused",
                                     title: parts[1], artist: parts[2], album: parts[3])
                    }
                }
                return
            }
        }
    }

    private func loadArt() {
        guard let player else { return }
        let key = "\(player)|\(artist)|\(album)"
        guard key != artKey else { return }
        artKey = key
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("widgetengine-art").path
        let script = player == "Music"
            ? """
              tell application "Music"
                set d to raw data of artwork 1 of current track
              end tell
              set f to open for access (POSIX file "\(file)") with write permission
              set eof f to 0
              write d to f
              close access f
              return "file"
              """
            : "tell application \"Spotify\" to return artwork url of current track"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var image: NSImage?
            if let out = Shell.run("/usr/bin/osascript", ["-e", script], timeout: 5)?
                .trimmingCharacters(in: .whitespacesAndNewlines) {
                if out == "file" { image = NSImage(contentsOfFile: file) }
                else if let url = URL(string: out), url.scheme == "https", let d = try? Data(contentsOf: url) {
                    image = NSImage(data: d)
                }
            }
            let small = image.flatMap { NowPlayingWidget.downscale($0, to: 300) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.artKey == key else { return }
                    withAnimation(.easeInOut(duration: 0.6)) { self.art = small }
                }
            }
        }
    }

    nonisolated static func downscale(_ img: NSImage, to side: CGFloat) -> NSImage? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let s = min(1, side / CGFloat(max(cg.width, cg.height)))
        let w = Int(CGFloat(cg.width) * s), h = Int(CGFloat(cg.height) * s)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
    }

    func command(_ verb: String) {
        let app = player ?? (running("com.spotify.client") ? "Spotify" : "Music")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Shell.run("/usr/bin/osascript", ["-e", "tell application \"\(app)\" to \(verb)"], timeout: 5)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
        }
    }

    func doubleClick() {
        let bundle = player == "Spotify" ? "com.spotify.client" : "com.apple.Music"
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "playPause": command("playpause")
        case "next": command("next track")
        case "previous": command("previous track")
        case "openPlayer": doubleClick()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(NowPlayingView(w: self, host: host)) }
}

/// Bars that bob while music plays: each bar is one repeating GPU animation, nothing per frame.
final class EqualizerLayerView: NSView {
    private var bars: [CALayer] = []
    var playing = false { didSet { if oldValue != playing { animate() } } }
    var count = 5 { didSet { if oldValue != count { rebuild() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        bars.forEach { $0.removeFromSuperlayer() }
        bars = (0..<count).map { _ in
            let l = CALayer()
            l.backgroundColor = NSColor(white: 0.9, alpha: 0.85).cgColor
            l.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer?.addSublayer(l)
            return l
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let gap: CGFloat = 2.5
        let w = (bounds.width - gap * CGFloat(count - 1)) / CGFloat(count)
        for (i, b) in bars.enumerated() {
            b.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            b.position = CGPoint(x: CGFloat(i) * (w + gap) + w / 2, y: 0)
            b.cornerRadius = w / 2
        }
        CATransaction.commit()
        animate()
    }

    private func animate() {
        for (i, b) in bars.enumerated() {
            b.removeAnimation(forKey: "bob")
            if playing {
                let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
                let seeds: [[Double]] = [[0.3, 0.9, 0.5, 1, 0.4], [0.6, 0.3, 1, 0.5, 0.8], [1, 0.5, 0.7, 0.3, 0.9],
                                         [0.4, 1, 0.3, 0.8, 0.5], [0.8, 0.4, 0.9, 0.6, 0.3]]
                let v = seeds[i % seeds.count]
                a.values = (v + [v[0]]).map { NSNumber(value: $0) }
                a.duration = 1.1 + Double(i) * 0.13
                a.repeatCount = .infinity
                a.calculationMode = .cubic
                b.add(a, forKey: "bob")
                b.transform = CATransform3DIdentity
            } else {
                b.transform = CATransform3DMakeScale(1, 0.18, 1)
            }
        }
    }
}

struct Equalizer: NSViewRepresentable {
    var playing: Bool
    var count = 5
    func makeNSView(context: Context) -> EqualizerLayerView { EqualizerLayerView() }
    func updateNSView(_ v: EqualizerLayerView, context: Context) { v.count = count; v.playing = playing }
}

struct NowPlayingView: View {
    @ObservedObject var w: NowPlayingWidget
    @ObservedObject var host: HostState

    var body: some View {
        ZStack {
            backdrop
            if w.player == nil || w.title.isEmpty { idle } else { content }
        }
    }

    @ViewBuilder private var backdrop: some View {
        if let art = w.art {
            // The album art, blurred once into the glass (a static image: no ongoing cost).
            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                .blur(radius: 38).scaleEffect(1.4)
                .overlay(Color.black.opacity(0.45))
                .transition(.opacity)
        } else if host.theme.isGlass {
            NativeGlass(cornerRadius: Config.cornerRadius, clear: host.theme == .clearGlass, tint: host.glassTint)
        } else {
            FlowingBackground(colors: host.theme.colors, paused: host.paused)
        }
    }

    private var idle: some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note").font(.system(size: 26, weight: .medium)).foregroundStyle(inkSoft)
            Text("Nothing playing").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkSoft)
            if host.size != .small {
                Text("Play something in Music or Spotify").font(.system(size: 11)).foregroundStyle(inkFaint)
            }
        }
    }

    private var cover: some View {
        Group {
            if let art = w.art {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack { Color.white.opacity(0.08); Image(systemName: "music.note").foregroundStyle(inkSoft) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.5))
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(w.title).font(.system(size: host.size == .small ? 13 : 15, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
            Text(w.artist).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
        }
    }

    @ViewBuilder private var content: some View {
        let pad = host.size.padding
        switch host.size {
        case .small:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    cover.frame(width: 58, height: 58)
                    Spacer()
                    Equalizer(playing: w.playing && !host.paused, count: 4).frame(width: 20, height: 16).padding(.top, 4)
                        .opacity(host.hovering ? 0 : 1)
                }
                Spacer(minLength: 0)
                labels
            }
            .padding(pad)
        case .medium:
            HStack(spacing: 14) {
                cover.frame(width: 128, height: 128)
                VStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Image(systemName: w.player == "Spotify" ? "dot.radiowaves.up.forward" : "music.note")
                            .font(.system(size: 9, weight: .bold))
                        Text(w.player ?? "").font(.system(size: 10, weight: .bold)).kerning(0.4)
                    }
                    .foregroundStyle(inkSoft)
                    labels
                    Text(w.album).font(.system(size: 11)).foregroundStyle(inkFaint).lineLimit(1)
                    Equalizer(playing: w.playing && !host.paused, count: 7).frame(width: 44, height: 18).padding(.top, 4)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .padding(pad)
        default:
            VStack(spacing: 12) {
                cover.frame(width: 190, height: 190).shadow(color: .black.opacity(0), radius: 0)
                VStack(spacing: 2) {
                    Text(w.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
                    Text(w.artist + (w.album.isEmpty ? "" : " — " + w.album))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
                }
                HStack(spacing: 26) {
                    playerButton("backward.fill") { w.command("previous track") }
                    playerButton(w.playing ? "pause.fill" : "play.fill", size: 22) { w.command("playpause") }
                    playerButton("forward.fill") { w.command("next track") }
                }
            }
            .padding(pad)
        }
    }

    private func playerButton(_ symbol: String, size: CGFloat = 16, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(inkStrong)
                .frame(width: 36, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(LauncherButtonStyle())
    }
}

extension NowPlayingWidget {
    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool {
        size == .large && p.y > size.card.height - size.padding - 36
    }
}
