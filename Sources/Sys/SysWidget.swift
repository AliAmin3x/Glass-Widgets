// SysWidget — CPU, GPU, RAM and storage as smooth animated rings, a scrolling history wave, and the
// apps using the most, on the macOS desktop. Same look and behaviour as the other widgets: native
// Liquid Glass edges, Apple's fixed widget sizes, grid snapping without overlapping, hidden in
// Mission Control. Everything is read locally; nothing leaves the Mac.

import AppKit
import Combine
import Darwin
import IOKit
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
    static let historyLength = 60                 // seconds of history in the wave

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
        switch self { case .small: 14; case .medium: 16; case .large: 18; case .extraLarge: 22 }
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

// MARK: - Readings

struct AppUsage: Identifiable {
    let id: String              // the app's bundle path (or the program's path)
    let name: String
    let icon: NSImage
    var cpu: Double             // share of the whole Mac, 0…1
    var memory: UInt64          // bytes, as Activity Monitor's "Memory" column
}

enum Pressure: Int {
    case normal = 1, warning = 2, critical = 4
    var text: String {
        switch self { case .normal: "Normal"; case .warning: "Elevated"; case .critical: "High" }
    }
}

struct Snapshot {
    var cpu = 0.0
    var gpu: Double?
    var ramUsed: UInt64 = 0
    var ramTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var swapUsed: UInt64 = 0
    var pressure = Pressure.normal
    var diskUsed: UInt64 = 0
    var diskTotal: UInt64 = 0
    var topCPU: [AppUsage] = []
    var topMemory: [AppUsage] = []
    var cpuHistory: [Double] = []
    var gpuHistory: [Double] = []
    var ramHistory: [Double] = []
    var tick = 0

    var ram: Double { ramTotal > 0 ? Double(ramUsed) / Double(ramTotal) : 0 }
    var disk: Double { diskTotal > 0 ? Double(diskUsed) / Double(diskTotal) : 0 }
}

enum Bytes {
    static func memory(_ b: UInt64, digits: Int = 1) -> String {
        let gb = Double(b) / 1_073_741_824
        if gb >= 1 { return String(format: "%.\(digits)f GB", gb) }
        return String(format: "%.0f MB", Double(b) / 1_048_576)
    }
    static func disk(_ b: UInt64) -> String {
        let gb = Double(b) / 1_000_000_000
        if gb >= 1000 { return String(format: "%.1f TB", gb / 1000) }
        return String(format: "%.0f GB", gb)
    }
}

enum Chip {
    static let name: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf)
    }()
    static let cores = ProcessInfo.processInfo.activeProcessorCount
}

/// Reads the Mac's load once a second. Per-app usage is read every two seconds.
@MainActor
final class SysMonitor: ObservableObject {
    @Published private(set) var snapshot = Snapshot()
    /// While the widget is covered, readings carry on (so the history stays whole) but nothing redraws.
    var paused = false { didSet { if !paused && oldValue { snapshot = working } } }
    var onTick: ((Snapshot) -> Void)?

    private var working = Snapshot()
    private var timer: Timer?
    private var lastTicks: [UInt32]?
    private var gpuService: io_registry_entry_t = 0
    private var lastProc: [pid_t: UInt64] = [:]       // CPU time, nanoseconds
    private var lastProcTime: UInt64 = 0
    private var groupOf: [pid_t: (key: String, name: String, icon: NSImage)] = [:]
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return (UInt64(t.numer), UInt64(t.denom))
    }()

    func start() {
        var it: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS {
            gpuService = IOIteratorNext(it)
            IOObjectRelease(it)
        }
        readDisk()
        sample()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func sample() {
        var s = working
        s.tick += 1
        s.cpu = readCPU() ?? s.cpu
        s.gpu = readGPU()
        readMemory(&s)
        if s.tick % 30 == 0 { readDisk() ; s.diskUsed = working.diskUsed; s.diskTotal = working.diskTotal }
        if s.tick % 2 == 1 { readApps(&s) }
        func push(_ a: inout [Double], _ v: Double) {
            a.append(v)
            if a.count > Config.historyLength + 1 { a.removeFirst(a.count - Config.historyLength - 1) }
        }
        push(&s.cpuHistory, s.cpu)
        push(&s.gpuHistory, s.gpu ?? 0)
        push(&s.ramHistory, s.ram)
        working = s
        if !paused { snapshot = s }
        onTick?(s)
    }

    // MARK: CPU

    private func readCPU() -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]   // user, system, idle, nice
        defer { lastTicks = t }
        guard let last = lastTicks else { return nil }
        let d = zip(t, last).map { Double($0 &- $1) }
        let total = d.reduce(0, +)
        guard total > 0 else { return nil }
        return min(1, max(0, (d[0] + d[1] + d[3]) / total))
    }

    // MARK: GPU

    private func readGPU() -> Double? {
        guard gpuService != 0,
              let stats = IORegistryEntryCreateCFProperty(gpuService, "PerformanceStatistics" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
        else { return nil }
        let v = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber
        return v.map { min(1, max(0, $0.doubleValue / 100)) }
    }

    // MARK: Memory

    private func readMemory(_ s: inout Snapshot) {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if r == KERN_SUCCESS {
            // Activity Monitor's "Memory Used": app memory + wired + compressed.
            let page = UInt64(getpagesize())
            let app = UInt64(vm.internal_page_count) &- UInt64(vm.purgeable_count)
            s.ramUsed = min(s.ramTotal, (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { s.swapUsed = swap.xsu_used }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            s.pressure = Pressure(rawValue: Int(level)) ?? .normal
        }
    }

    // MARK: Storage

    private func readDisk() {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage else { return }
        working.diskTotal = UInt64(total)
        working.diskUsed = UInt64(max(0, Int64(total) - free))
    }

    // MARK: Apps

    /// CPU and memory per app. Helper processes count towards the app they belong to
    /// (all of Chrome's helpers are "Google Chrome"), as in Activity Monitor's app view.
    private func readApps(_ s: inout Snapshot) {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(n) + 32)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = lastProcTime > 0 ? Double(now - lastProcTime) : 0
        var groups: [String: AppUsage] = [:]
        var seen = Set<pid_t>()
        var times: [pid_t: UInt64] = [:]

        for pid in pids.prefix(got) where pid > 0 {
            var ri = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0 else { continue }                 // other users' and system processes are off limits
            seen.insert(pid)
            let ns = (ri.ri_user_time + ri.ri_system_time) * timebase.numer / timebase.denom
            times[pid] = ns
            guard let g = group(for: pid) else { continue }
            var cpu = 0.0
            if elapsed > 0, let before = lastProc[pid], ns >= before {
                cpu = Double(ns - before) / elapsed / Double(Chip.cores)
            }
            var entry = groups[g.key] ?? AppUsage(id: g.key, name: g.name, icon: g.icon, cpu: 0, memory: 0)
            entry.cpu += cpu
            entry.memory += ri.ri_phys_footprint
            groups[g.key] = entry
        }
        lastProc = times
        lastProcTime = now
        groupOf = groupOf.filter { seen.contains($0.key) }

        let all = Array(groups.values)
        if elapsed > 0 { s.topCPU = Array(all.sorted { $0.cpu > $1.cpu }.prefix(5)) }
        s.topMemory = Array(all.sorted { $0.memory > $1.memory }.prefix(5))
    }

    private func group(for pid: pid_t) -> (key: String, name: String, icon: NSImage)? {
        if let g = groupOf[pid] { return g }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        let key: String
        if let r = path.range(of: ".app/") {
            key = String(path[..<r.lowerBound]) + ".app"         // the outermost app bundle
        } else {
            key = path
        }
        var name = FileManager.default.displayName(atPath: key)
        if name.hasSuffix(".app") { name.removeLast(4) }
        let icon = NSWorkspace.shared.icon(forFile: key)
        icon.size = NSSize(width: 32, height: 32)
        let g = (key, name, icon)
        groupOf[pid] = g
        return g
    }
}

// MARK: - Colours

enum Palette {
    static func c(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    static let cpu = (c(0x64D2FF), c(0x3A8BFF))
    static let gpu = (c(0xD08CFF), c(0xFF6FB5))
    static let ram = (c(0x5EE38A), c(0xC4F25C))
    static let disk = (c(0xFFB340), c(0xFFDD55))
    static let warn = (c(0xFF9F0A), c(0xFF5E57))
}

// MARK: - Ring (Core Animation)

/// A gauge ring: a faint track and a gradient arc that eases to each new value on the GPU.
@MainActor
final class RingLayerView: NSView {
    private let track = CAShapeLayer()
    private let gradient = CAGradientLayer()
    private let arc = CAShapeLayer()
    private let cap = CAShapeLayer()            // rounded tip, so the gradient's seam never shows
    private var value: CGFloat = 0
    private var shown = false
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
        let c = CGPoint(x: b.midX, y: b.midY)
        let path = CGMutablePath()
        // From the top, clockwise (layers here are y-up).
        path.addArc(center: c, radius: max(1, r), startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for l in [track, arc] { l.path = path; l.lineWidth = lineWidth; l.frame = b }
        gradient.frame = b
        CATransaction.commit()
    }

    func set(_ v: Double, colors: (NSColor, NSColor)) {
        let target = CGFloat(min(1, max(0, v)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = [colors.0.cgColor, colors.1.cgColor, colors.0.cgColor]
        gradient.locations = [0, 0.72, 1]
        CATransaction.commit()
        guard target != value || !shown else { return }
        let from = arc.presentation()?.strokeEnd ?? arc.strokeEnd
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = from
        a.toValue = target
        a.duration = shown ? 0.85 : 1.2
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arc.strokeEnd = target
        CATransaction.commit()
        arc.add(a, forKey: "value")
        value = target
        shown = true
    }
}

struct Ring: NSViewRepresentable {
    let value: Double
    let colors: (NSColor, NSColor)
    let lineWidth: CGFloat

    func makeNSView(context: Context) -> RingLayerView {
        let v = RingLayerView()
        v.lineWidth = lineWidth
        DispatchQueue.main.async { v.set(value, colors: colors) }     // after the first layout, so it sweeps in
        return v
    }

    func updateNSView(_ v: RingLayerView, context: Context) {
        v.lineWidth = lineWidth
        v.set(value, colors: colors)
    }
}

// MARK: - History wave (Core Animation)

/// CPU, GPU and RAM over the last minute. Each new second the curves are redrawn one step to the
/// right and slid back left over that second, so the graph scrolls continuously without a
/// redraw per frame.
@MainActor
final class HistoryWaveView: NSView {
    private let content = CALayer()
    private let grid = CAShapeLayer()
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private let lines = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]   // RAM, GPU, CPU (CPU on top)
    private let fade = CAGradientLayer()
    private var lastTick = -1

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(grid)
        layer?.addSublayer(content)
        content.addSublayer(fill)
        fill.mask = fillMask
        fill.colors = [Palette.cpu.0.withAlphaComponent(0.32).cgColor, Palette.cpu.1.withAlphaComponent(0).cgColor]
        fill.startPoint = CGPoint(x: 0.5, y: 1); fill.endPoint = CGPoint(x: 0.5, y: 0)
        let colors = [Palette.ram.0, Palette.gpu.0, Palette.cpu.0]
        for (l, c) in zip(lines, colors) {
            l.fillColor = nil
            l.strokeColor = c.cgColor
            l.lineWidth = 1.6
            l.lineJoin = .round; l.lineCap = .round
            content.addSublayer(l)
        }
        lines[0].lineDashPattern = [3, 3]
        lines[0].opacity = 0.85
        lines[1].opacity = 0.85
        grid.strokeColor = NSColor.white.withAlphaComponent(0.08).cgColor
        grid.lineWidth = 1
        grid.lineDashPattern = [2, 4]
        // Fades the oldest samples out at the left edge.
        fade.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.white.cgColor]
        fade.locations = [0, 0.18, 1]
        fade.startPoint = CGPoint(x: 0, y: 0.5); fade.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.mask = fade
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [content, fill, fillMask, grid, fade] as [CALayer] { l.frame = bounds }
        for l in lines { l.frame = bounds }
        let g = CGMutablePath()
        for f in [0.25, 0.5, 0.75] as [CGFloat] {
            let y = inset + (bounds.height - 2 * inset) * f
            g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: bounds.width, y: y))
        }
        grid.path = g
        CATransaction.commit()
    }

    private var inset: CGFloat { 3 }

    func update(_ s: Snapshot, animate: Bool) {
        guard s.tick != lastTick, bounds.width > 10 else { return }
        let scroll = animate && lastTick >= 0 && s.tick == lastTick + 1
        lastTick = s.tick
        let w = bounds.width, h = bounds.height
        let step = w / CGFloat(Config.historyLength - 1)
        func points(_ values: [Double]) -> [CGPoint] {
            let n = values.count
            return values.enumerated().map { i, v in
                CGPoint(x: w - CGFloat(n - 1 - i) * step, y: inset + (h - 2 * inset) * CGFloat(min(1, max(0, v))))
            }
        }
        let cpu = points(s.cpuHistory)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        lines[2].path = HistoryWaveView.smooth(cpu)
        lines[1].path = HistoryWaveView.smooth(points(s.gpuHistory))
        lines[0].path = HistoryWaveView.smooth(points(s.ramHistory))
        if let first = cpu.first, let last = cpu.last {
            let area = CGMutablePath()
            area.addPath(HistoryWaveView.smooth(cpu))
            area.addLine(to: CGPoint(x: last.x, y: 0))
            area.addLine(to: CGPoint(x: first.x, y: 0))
            area.closeSubpath()
            fillMask.path = area
        }
        CATransaction.commit()
        if scroll {
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = step
            a.toValue = 0
            a.duration = 1
            content.add(a, forKey: "scroll")
        }
    }

    /// Catmull-Rom through the samples: smooth, and it never overshoots much at this density.
    static func smooth(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard p.count > 1 else { return path }
        path.move(to: p[0])
        for i in 0..<(p.count - 1) {
            let p0 = p[max(0, i - 1)], p1 = p[i], p2 = p[i + 1], p3 = p[min(p.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

struct HistoryWave: NSViewRepresentable {
    let snapshot: Snapshot
    let animate: Bool

    func makeNSView(context: Context) -> HistoryWaveView { HistoryWaveView() }

    func updateNSView(_ v: HistoryWaveView, context: Context) {
        v.layoutSubtreeIfNeeded()
        v.update(snapshot, animate: animate)
    }
}

// MARK: - Pieces

let inkStrong = Ink.tone.opacity(0.92)
let inkSoft = Ink.tone.opacity(0.58)

func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

struct Metric: Identifiable {
    let id: String              // "CPU", "GPU", "RAM", "SSD"
    let value: Double
    let detail: String
    let colors: (NSColor, NSColor)
    var available = true

    static func all(_ s: Snapshot) -> [Metric] {
        [
            Metric(id: "CPU", value: s.cpu, detail: "\(Chip.cores) cores", colors: Palette.cpu),
            Metric(id: "GPU", value: s.gpu ?? 0, detail: Chip.name.replacingOccurrences(of: "Apple ", with: ""),
                   colors: Palette.gpu, available: s.gpu != nil),
            Metric(id: "RAM", value: s.ram,
                   detail: "\(Bytes.memory(s.ramUsed)) of \(Bytes.memory(s.ramTotal, digits: 0))",
                   colors: s.pressure == .critical ? Palette.warn : Palette.ram),
            Metric(id: "SSD", value: s.disk, detail: "\(Bytes.disk(s.diskTotal - s.diskUsed)) free",
                   colors: s.disk > 0.9 ? Palette.warn : Palette.disk),
        ]
    }
}

/// One ring, with its percentage (and optionally its name) in the middle.
struct Gauge: View {
    let m: Metric
    let diameter: CGFloat
    var labelInside = true

    var body: some View {
        ZStack {
            Ring(value: m.value, colors: m.colors, lineWidth: max(4.5, diameter * 0.1))
            VStack(spacing: 0) {
                Text(m.available ? pct(m.value) : "–")
                    .font(.system(size: diameter * (labelInside ? 0.25 : 0.27), weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(inkStrong)
                if labelInside {
                    Text(m.id)
                        .font(.system(size: max(7.5, diameter * 0.13), weight: .bold, design: .rounded))
                        .foregroundStyle(inkSoft)
                }
            }
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .padding(diameter * 0.16)
        }
        .frame(width: diameter, height: diameter)
    }
}

struct GaugeWithCaption: View {
    let m: Metric
    let diameter: CGFloat
    let k: CGFloat

    var body: some View {
        VStack(spacing: 5 * k) {
            Gauge(m: m, diameter: diameter, labelInside: false)
            VStack(spacing: 1) {
                Text(m.id)
                    .font(.system(size: 11 * k + 1.5, weight: .bold, design: .rounded))
                    .foregroundStyle(inkStrong)
                Text(m.detail)
                    .font(.system(size: 9.5 * k + 1.5, weight: .medium))
                    .foregroundStyle(inkSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// "Using the most: [icon] Safari 18%".
struct TopLine: View {
    let s: Snapshot
    let k: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            Text("Using the most")
                .font(.system(size: 10 * k + 1.5, weight: .semibold))
                .foregroundStyle(inkSoft)
            if let a = s.topCPU.first {
                Image(nsImage: a.icon).resizable().frame(width: 13 * k + 3, height: 13 * k + 3)
                Text(a.name)
                    .font(.system(size: 11 * k + 1.5, weight: .semibold))
                    .foregroundStyle(inkStrong)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(pct(a.cpu)) CPU")
                    .font(.system(size: 10.5 * k + 1.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color(nsColor: Palette.cpu.0))
            } else {
                Spacer()
            }
        }
    }
}

enum TopBy: String { case cpu = "CPU", memory = "Memory" }

struct AppList: View {
    let apps: [AppUsage]
    let by: TopBy
    let count: Int
    let k: CGFloat
    var title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6 * k) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 9.5 * k + 1, weight: .bold))
                    .kerning(0.6)
                    .foregroundStyle(inkSoft)
            }
            let top = apps.prefix(count)
            let peak = by == .cpu ? max(0.01, top.first?.cpu ?? 0.01) : Double(max(1, top.first?.memory ?? 1))
            ForEach(Array(top)) { a in
                let v = by == .cpu ? a.cpu : Double(a.memory)
                HStack(spacing: 7) {
                    Image(nsImage: a.icon).resizable().frame(width: 15 * k + 3, height: 15 * k + 3)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(a.name)
                                .font(.system(size: 11 * k + 1.5, weight: .medium))
                                .foregroundStyle(inkStrong)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(by == .cpu ? String(format: "%.1f%%", a.cpu * 100) : Bytes.memory(a.memory))
                                .font(.system(size: 10.5 * k + 1.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(inkSoft)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule()
                                    .fill(LinearGradient(colors: by == .cpu
                                                         ? [Color(nsColor: Palette.cpu.0), Color(nsColor: Palette.cpu.1)]
                                                         : [Color(nsColor: Palette.ram.0), Color(nsColor: Palette.ram.1)],
                                                         startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(3, g.size.width * CGFloat(v / peak)))
                            }
                        }
                        .frame(height: 2.5)
                    }
                }
            }
            if top.isEmpty {
                Text("Measuring…").font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
            }
        }
    }
}

struct Legend: View {
    var body: some View {
        HStack(spacing: 10) {
            item("CPU", Palette.cpu.0, dashed: false)
            item("GPU", Palette.gpu.0, dashed: false)
            item("RAM", Palette.ram.0, dashed: true)
            Spacer(minLength: 0)
            Text("60 s").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(inkSoft)
        }
    }

    private func item(_ t: String, _ c: NSColor, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(Color(nsColor: c)).frame(width: dashed ? 5 : 10, height: 2.5)
                .overlay(alignment: .trailing) {
                    if dashed { Capsule().fill(Color(nsColor: c)).frame(width: 3, height: 2.5).offset(x: 6) }
                }
                .padding(.trailing, dashed ? 5 : 0)
            Text(t).font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(inkSoft)
        }
    }
}

struct DetailRows: View {
    let s: Snapshot

    var body: some View {
        VStack(spacing: 5) {
            row("memorychip", "Memory pressure", s.pressure.text,
                tint: s.pressure == .normal ? nil : Color(nsColor: Palette.warn.0))
            row("arrow.left.arrow.right", "Swap used", Bytes.memory(s.swapUsed))
            row("internaldrive", "Storage used", "\(Bytes.disk(s.diskUsed)) of \(Bytes.disk(s.diskTotal))")
            row("clock", "Up for", uptime())
        }
    }

    private func row(_ symbol: String, _ title: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)).frame(width: 14)
                .foregroundStyle(inkSoft)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
            Spacer(minLength: 4)
            Text(value).font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(tint ?? inkStrong)
                .lineLimit(1)
        }
    }

    private func uptime() -> String {
        let t = Int(ProcessInfo.processInfo.systemUptime)
        let d = t / 86400, h = (t % 86400) / 3600, m = (t % 3600) / 60
        return d > 0 ? "\(d)d \(h)h" : (h > 0 ? "\(h)h \(m)m" : "\(m)m")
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
    @Published var topBy: TopBy = loadPref("topBy", TopBy.cpu) {
        didSet { UserDefaults.standard.set(topBy.rawValue, forKey: "topBy") }
    }
    @Published var menuBarCPU: Bool = UserDefaults.standard.bool(forKey: "menuBarCPU") {
        didSet { UserDefaults.standard.set(menuBarCPU, forKey: "menuBarCPU") }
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

// MARK: - Widget

struct SysWidgetView: View {
    @ObservedObject var state: WidgetState
    @ObservedObject var monitor: SysMonitor

    var body: some View {
        let k = state.size.k
        let shape = RoundedRectangle(cornerRadius: Config.cornerRadius, style: .continuous)

        ZStack {
            background
            PointerSheen(pointer: state.pointer, visible: state.hovering, radius: 240 * k)
            layout(monitor.snapshot)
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
        .overlay(alignment: .top) {
            if let t = state.toast {
                Text(t)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(inkStrong)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(.black.opacity(0.3)))
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(.easeInOut(duration: 0.45), value: state.hovering)
        .opacity(state.appeared ? 1 : 0)
        .padding(Config.shadowPadding)
    }

    @ViewBuilder private var background: some View {
        if state.theme.isGlass {
            NativeGlass(cornerRadius: Config.cornerRadius, clear: state.theme == .clearGlass, tint: state.glassTint)
        } else {
            FlowingBackground(colors: state.theme.colors, paused: state.paused)
            RadialGradient(colors: [.clear, .black.opacity(0.35)], center: .center,
                           startRadius: 60 * state.size.k, endRadius: 420 * state.size.k)
        }
    }

    @ViewBuilder private func layout(_ s: Snapshot) -> some View {
        let metrics = Metric.all(s)
        switch state.size {
        case .small:
            let d: CGFloat = 60
            VStack(spacing: 10) {
                HStack(spacing: 12) { Gauge(m: metrics[0], diameter: d); Gauge(m: metrics[1], diameter: d) }
                HStack(spacing: 12) { Gauge(m: metrics[2], diameter: d); Gauge(m: metrics[3], diameter: d) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .medium:
            VStack(spacing: 10) {
                TopLine(s: s, k: 0.85)
                    .padding(.trailing, state.hovering ? Config.controlsWidth + 6 : 0)
                HStack(spacing: 6) {
                    ForEach(metrics) { GaugeWithCaption(m: $0, diameter: 58, k: 0.78) }
                }
            }
            .frame(maxHeight: .infinity)
        case .large:
            VStack(spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(metrics) { GaugeWithCaption(m: $0, diameter: 58, k: 0.8) }
                }
                .padding(.top, 6)
                VStack(spacing: 5) {
                    HistoryWave(snapshot: s, animate: !state.paused).frame(height: 54)
                    Legend()
                }
                AppList(apps: state.topBy == .cpu ? s.topCPU : s.topMemory, by: state.topBy, count: 3, k: 0.82,
                        title: state.topBy == .cpu ? "Top CPU" : "Top Memory")
                Spacer(minLength: 0)
            }
        case .extraLarge:
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 14) {
                    HStack(spacing: 16) { GaugeWithCaption(m: metrics[0], diameter: 84, k: 0.95)
                                          GaugeWithCaption(m: metrics[1], diameter: 84, k: 0.95) }
                    HStack(spacing: 16) { GaugeWithCaption(m: metrics[2], diameter: 84, k: 0.95)
                                          GaugeWithCaption(m: metrics[3], diameter: 84, k: 0.95) }
                }
                .frame(width: 214)
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(Chip.name) · \(Bytes.memory(s.ramTotal, digits: 0))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(inkStrong)
                    HistoryWave(snapshot: s, animate: !state.paused).frame(height: 104)
                    Legend()
                    Spacer(minLength: 6)
                    DetailRows(s: s)
                }
                .frame(width: 218)
                VStack(alignment: .leading, spacing: 16) {
                    AppList(apps: s.topCPU, by: .cpu, count: 4, k: 0.86, title: "Top CPU")
                    AppList(apps: s.topMemory, by: .memory, count: 4, k: 0.86, title: "Top Memory")
                }
                .padding(.top, Config.controlSize + 2)
            }
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: Config.controlSpacing) {
            HStack(spacing: Config.controlSpacing) {
                if state.hovering {
                    control("arrow.up.arrow.down", index: 0) {
                        state.topBy = state.topBy == .cpu ? .memory : .cpu
                        state.flash("Top apps by \(state.topBy.rawValue)")
                    }
                    control("gauge.with.dots.needle.67percent", index: 1) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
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
    let monitor = SysMonitor()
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
        monitor.onTick = { [weak self] s in self?.updateMenuBar(s) }
        monitor.start()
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

        let host = DragHostingView(rootView: SysWidgetView(state: state, monitor: monitor))
        host.onDoubleClick = { [weak self] in self?.openActivityMonitor() }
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
        window.setFrameOrigin(snapped(Placement.bottomRight.origin(for: window.frame.size, in: screen.visibleFrame)))
    }

    /// Cards of the other desktop widgets, so this one never lands on them.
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
                  ["local.quotewidget", "local.netwidget", "local.clockwidget", "local.skywidget",
                   "local.syswidget", "local.widgetengine"].contains(id),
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
                self.monitor.paused = !visible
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
        case "topBy": setTopBy(hubItem(value))
        case "menuBarCPU":
            state.menuBarCPU = on
            updateMenuBar(monitor.snapshot)
        case "openActivityMonitor": openActivityMonitor()
        case "openStorage": openStorage()
        default: break
        }
    }

    // MARK: Menu bar

    private func makeMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent",
                                           accessibilityDescription: "System Widget")
        statusItem.button?.imagePosition = .imageLeading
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

        let s = monitor.snapshot
        let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        info.attributedTitle = NSAttributedString(
            string: "CPU \(pct(s.cpu)) · GPU \(s.gpu.map(pct) ?? "–") · RAM \(pct(s.ram)) · SSD \(pct(s.disk))",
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
        menu.addItem(submenu("Top Apps By", [TopBy.cpu, TopBy.memory].map {
            item($0.rawValue, #selector(setTopBy(_:)), value: $0.rawValue, on: state.topBy == $0)
        }))
        menu.addItem(.separator())
        menu.addItem(item("Show CPU in Menu Bar", #selector(toggleMenuBarCPU), on: state.menuBarCPU))
        menu.addItem(item("Open Activity Monitor", #selector(openActivityMonitor), key: "o"))
        menu.addItem(item("Storage Settings…", #selector(openStorage)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit System Widget", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func updateMenuBar(_ s: Snapshot) {
        guard let b = statusItem?.button else { return }
        let title = state.menuBarCPU ? " \(pct(s.cpu))" : ""
        if b.title != title {
            b.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)])
        }
    }

    @objc func setTheme(_ sender: NSMenuItem) {
        guard let t = (sender.representedObject as? String).flatMap(Theme.init) else { return }
        withAnimation(.easeInOut(duration: 0.4)) { state.theme = t }
    }

    @objc func setTopBy(_ sender: NSMenuItem) {
        guard let t = (sender.representedObject as? String).flatMap(TopBy.init) else { return }
        state.topBy = t
    }

    @objc func toggleMenuBarCPU() {
        state.menuBarCPU.toggle()
        updateMenuBar(monitor.snapshot)
    }

    @objc func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc func openStorage() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { NSWorkspace.shared.open(url) }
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
