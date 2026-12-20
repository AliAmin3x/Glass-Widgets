// The Widget Pack's Mac widgets: Activity (disk and top apps), Wi-Fi, Uptime & Screen Time, Quick Toggles.

import AppKit
import CoreLocation
import CoreWLAN
import IOKit.pwr_mgt
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

private func bytes(_ b: Double, perSecond: Bool = false) -> String {
    let s = ByteCountFormatter.string(fromByteCount: Int64(max(0, b)), countStyle: .file)
    return perSecond ? s + "/s" : s
}

// MARK: - Activity (disk and top apps)

struct ProcUsage: Identifiable, Equatable {
    let id: String
    let name: String
    var cpu: Double
    var memory: Double
    var disk: Double            // bytes per second, read + written
    static func == (a: ProcUsage, b: ProcUsage) -> Bool {
        a.id == b.id && a.cpu == b.cpu && a.memory == b.memory && a.disk == b.disk
    }
}

@MainActor
final class ActivityWidget: ObservableObject, PackWidget {
    let id = "activity"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "activity")
    private var timer: Timer?
    private var paused = false
    private let queue = DispatchQueue(label: "activity.sample", qos: .utility)

    @Published var rank = "CPU"
    @Published var top: [ProcUsage] = []
    @Published var readRate: Double = 0
    @Published var writeRate: Double = 0
    @Published var history: [Double] = []        // read + write, newest last

    // Sampling state, only touched on `queue`.
    nonisolated(unsafe) private var lastCPU: [pid_t: UInt64] = [:]
    nonisolated(unsafe) private var lastIO: [pid_t: (UInt64, UInt64)] = [:]
    nonisolated(unsafe) private var lastTime: UInt64 = 0
    nonisolated(unsafe) private var names: [pid_t: (String, String)] = [:]

    var controls: [HoverControl] {
        [HoverControl(symbol: rank == "CPU" ? "cpu" : rank == "Memory" ? "memorychip" : "internaldrive") { [weak self] in
            guard let self else { return }
            let order = ["CPU", "Memory", "Disk"]
            self.hub("rank", order[((order.firstIndex(of: self.rank) ?? 0) + 1) % order.count])
        }]
    }

    func start(_ host: HostState) {
        rank = prefs.string("rank", "CPU")
        sample()
        timer = everyInterval(3) { [weak self] in if self?.paused == false { self?.sample() } }
    }

    func stop() { timer?.invalidate() }
    func setPaused(_ p: Bool) { paused = p }

    private func sample() {
        queue.async { [weak self] in
            guard let self else { return }
            let r = self.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.apply(r)
                }
            }
        }
    }

    private func apply(_ r: (procs: [ProcUsage], read: Double, write: Double)?) {
        guard let r else { return }
        readRate = r.read; writeRate = r.write
        history.append(r.read + r.write)
        if history.count > 40 { history.removeFirst(history.count - 40) }
        let sorted: [ProcUsage]
        switch rank {
        case "Memory": sorted = r.procs.sorted { $0.memory > $1.memory }
        case "Disk": sorted = r.procs.sorted { $0.disk > $1.disk }
        default: sorted = r.procs.sorted { $0.cpu > $1.cpu }
        }
        top = Array(sorted.prefix(6))
    }

    nonisolated private func read() -> (procs: [ProcUsage], read: Double, write: Double)? {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(n) + 32)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = lastTime > 0 ? Double(now - lastTime) : 0
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        var groups: [String: ProcUsage] = [:]
        var cpuNow: [pid_t: UInt64] = [:], ioNow: [pid_t: (UInt64, UInt64)] = [:]
        var totalR = 0.0, totalW = 0.0

        for pid in pids.prefix(got) where pid > 0 {
            var ri = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0 else { continue }
            let ns = (ri.ri_user_time + ri.ri_system_time) * UInt64(tb.numer) / UInt64(tb.denom)
            cpuNow[pid] = ns
            ioNow[pid] = (ri.ri_diskio_bytesread, ri.ri_diskio_byteswritten)
            var cpu = 0.0, dr = 0.0, dw = 0.0
            if elapsed > 0 {
                if let b = lastCPU[pid], ns >= b { cpu = Double(ns - b) / elapsed / cores }
                if let b = lastIO[pid] {
                    let secs = elapsed / 1e9
                    if ri.ri_diskio_bytesread >= b.0 { dr = Double(ri.ri_diskio_bytesread - b.0) / secs }
                    if ri.ri_diskio_byteswritten >= b.1 { dw = Double(ri.ri_diskio_byteswritten - b.1) / secs }
                }
            }
            totalR += dr; totalW += dw
            guard let g = group(pid) else { continue }
            var e = groups[g.0] ?? ProcUsage(id: g.0, name: g.1, cpu: 0, memory: 0, disk: 0)
            e.cpu += cpu; e.memory += Double(ri.ri_phys_footprint); e.disk += dr + dw
            groups[g.0] = e
        }
        names = names.filter { cpuNow[$0.key] != nil }
        lastCPU = cpuNow; lastIO = ioNow; lastTime = now
        guard elapsed > 0 else { return nil }
        return (Array(groups.values), totalR, totalW)
    }

    nonisolated private func group(_ pid: pid_t) -> (String, String)? {
        if let g = names[pid] { return g }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        let key = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } ?? path
        var name = (key as NSString).lastPathComponent
        if name.hasSuffix(".app") { name.removeLast(4) }
        names[pid] = (key, name)
        return (key, name)
    }

    func doubleClick() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "rank": rank = value; prefs.set(value, "rank"); sample()
        case "openActivityMonitor": doubleClick()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(ActivityView(w: self, host: host)) }
}

struct ActivityView: View {
    @ObservedObject var w: ActivityWidget
    @ObservedObject var host: HostState

    private var accent: Color { Color(Palette.purple.0) }

    var body: some View {
        Group {
            if host.size == .small {
                VStack(alignment: .leading, spacing: 4) {
                    WidgetHeader(symbol: "internaldrive", title: "Disk", tint: accent)
                        .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                    Sparkline(values: w.history, color: accent).frame(maxHeight: .infinity)
                    io("arrow.down", "Read", w.readRate)
                    io("arrow.up", "Write", w.writeRate)
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    if host.size == .medium {
                        VStack(alignment: .leading, spacing: 6) {
                            WidgetHeader(symbol: "internaldrive", title: "Disk", tint: accent)
                            Sparkline(values: w.history, color: accent).frame(maxHeight: .infinity)
                            io("arrow.down", "Read", w.readRate)
                            io("arrow.up", "Write", w.writeRate)
                        }
                        .frame(width: 120)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if host.size == .large {
                            WidgetHeader(symbol: "list.number", title: "Top Apps", trailing: "by \(w.rank)", tint: accent)
                                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                                .frame(height: 18)
                            HStack(spacing: 14) {
                                io("arrow.down", "Read", w.readRate)
                                io("arrow.up", "Write", w.writeRate)
                            }
                            Sparkline(values: w.history, color: accent).frame(height: 54).padding(.bottom, 4)
                        } else {
                            Text("BY \(w.rank.uppercased())").font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint)
                                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                                .frame(height: 16)
                        }
                        ForEach(w.top.prefix(host.size == .large ? 6 : 4)) { row($0) }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(host.size.padding)
    }

    private func io(_ symbol: String, _ label: String, _ v: Double) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
            Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft)
            Spacer(minLength: 2)
            Text(bytes(v, perSecond: true)).font(rounded(11, .semibold)).monospacedDigit().foregroundStyle(inkStrong).lineLimit(1)
        }
    }

    private func row(_ p: ProcUsage) -> some View {
        let value: String
        switch w.rank {
        case "Memory": value = bytes(p.memory)
        case "Disk": value = bytes(p.disk, perSecond: true)
        default: value = String(format: "%.1f%%", p.cpu * 100)
        }
        return HStack(spacing: 7) {
            Image(nsImage: AppIcons.icon(p.id)).resizable().frame(width: 16, height: 16)
            Text(p.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
            Spacer(minLength: 4)
            Text(value).font(rounded(11.5, .semibold)).monospacedDigit().foregroundStyle(inkSoft)
        }
        .frame(height: host.size == .large ? 24 : 21)
    }
}

@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ path: String) -> NSImage {
        if let i = cache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 32, height: 32)
        if cache.count > 200 { cache.removeAll() }
        cache[path] = i
        return i
    }
}

// MARK: - Wi-Fi

@MainActor
final class WiFiWidget: NSObject, ObservableObject, PackWidget, CLLocationManagerDelegate {
    let id = "wifi"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "wifi")
    private var timer: Timer?
    private var paused = false
    private var location: CLLocationManager?

    @Published var ssid: String?
    @Published var connected = false
    @Published var rssi = 0
    @Published var noise = 0
    @Published var txRate = 0.0
    @Published var channel = ""
    @Published var ping: Double?
    @Published var pings: [Double] = []
    @Published var target = "1.1.1.1"

    var controls: [HoverControl] { [] }

    func start(_ host: HostState) {
        target = prefs.string("target", "1.1.1.1")
        // macOS only reveals the network name to apps allowed to use location.
        let lm = CLLocationManager()
        lm.delegate = self
        if lm.authorizationStatus == .notDetermined { lm.requestWhenInUseAuthorization() }
        location = lm
        refresh()
        timer = everyInterval(10) { [weak self] in if self?.paused == false { self?.refresh() } }
    }

    func stop() { timer?.invalidate(); location = nil }
    func setPaused(_ p: Bool) { paused = p }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
    }

    func refresh() {
        let i = CWWiFiClient.shared().interface()
        rssi = i?.rssiValue() ?? 0
        noise = i?.noiseMeasurement() ?? 0
        txRate = i?.transmitRate() ?? 0
        connected = rssi != 0
        ssid = i?.ssid()
        if let c = i?.wlanChannel() {
            let band: String
            switch c.channelBand {
            case .band2GHz: band = "2.4 GHz"
            case .band5GHz: band = "5 GHz"
            case .band6GHz: band = "6 GHz"
            default: band = ""
            }
            channel = "Ch \(c.channelNumber)" + (band.isEmpty ? "" : " · \(band)")
        } else { channel = "" }
        let host = target
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let out = Shell.run("/sbin/ping", ["-c", "1", "-t", "2", "-q", host], timeout: 4) ?? ""
            // "round-trip min/avg/max/stddev = 12.3/12.3/12.3/0.000 ms"
            let ms = out.split(separator: "=").last.flatMap { Double($0.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.ping = ms
                    self.pings.append(ms ?? 0)
                    if self.pings.count > 30 { self.pings.removeFirst(self.pings.count - 30) }
                }
            }
        }
    }

    /// 0…4 bars from signal strength.
    var bars: Int {
        guard connected else { return 0 }
        if rssi >= -55 { return 4 }
        if rssi >= -67 { return 3 }
        if rssi >= -75 { return 2 }
        return 1
    }

    var quality: String {
        guard connected else { return "Not connected" }
        return ["Weak", "Weak", "Fair", "Good", "Excellent"][bars]
    }

    func doubleClick() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") { NSWorkspace.shared.open(u) }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "target": target = value; prefs.set(value, "target"); pings = []; refresh()
        case "openSettings": doubleClick()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(WiFiView(w: self, host: host)) }
}

struct WiFiView: View {
    @ObservedObject var w: WiFiWidget
    @ObservedObject var host: HostState

    private var tint: Color { w.bars >= 3 ? Color(Palette.green.0) : w.bars == 2 ? Color(Palette.orange.0) : Color(Palette.red.1) }

    private var signal: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 2).fill(i < w.bars ? tint : Color.white.opacity(0.12))
                    .frame(width: 7, height: CGFloat(8 + i * 7))
            }
        }
    }

    private var pingText: String { w.ping.map { "\(Int($0.rounded())) ms" } ?? "—" }

    var body: some View {
        Group {
            switch host.size {
            case .small:
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Image(systemName: w.connected ? "wifi" : "wifi.slash").font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
                        Spacer()
                        signal
                    }
                    Spacer(minLength: 0)
                    Text(w.ssid ?? (w.connected ? "Wi-Fi" : "Offline")).font(.system(size: 14, weight: .bold)).foregroundStyle(inkStrong).lineLimit(1)
                    Text(w.quality + (w.connected ? " · \(w.rssi) dBm" : "")).font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
                    HStack(spacing: 4) {
                        Image(systemName: "stopwatch").font(.system(size: 10))
                        Text("Ping " + pingText).font(rounded(11.5, .semibold)).monospacedDigit()
                    }
                    .foregroundStyle(inkSoft)
                }
            default:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: w.connected ? "wifi" : "wifi.slash").font(.system(size: 22, weight: .semibold)).foregroundStyle(tint)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(w.ssid ?? (w.connected ? "Wi-Fi" : "Offline")).font(.system(size: 15, weight: .bold)).foregroundStyle(inkStrong).lineLimit(1)
                            Text(w.quality).font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
                        }
                        Spacer()
                        signal
                    }
                    HStack(spacing: 0) {
                        stat("SIGNAL", w.connected ? "\(w.rssi)" : "—", "dBm")
                        stat("NOISE", w.connected ? "\(w.noise)" : "—", "dBm")
                        stat("SPEED", w.connected ? "\(Int(w.txRate))" : "—", "Mbps")
                        stat("PING", w.ping.map { "\(Int($0.rounded()))" } ?? "—", "ms")
                    }
                    if host.size == .large {
                        if !w.channel.isEmpty {
                            Text(w.channel + (w.connected ? " · SNR \(w.rssi - w.noise) dB" : ""))
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
                        }
                        Text("PING TO \(w.target.uppercased())").font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint).padding(.top, 4)
                        Sparkline(values: w.pings, color: tint)
                        if w.ssid == nil && w.connected {
                            Text("To show the network name, allow Widget Engine in Privacy & Security › Location Services.")
                                .font(.system(size: 10, weight: .medium)).foregroundStyle(inkFaint)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(host.size.padding)
    }

    private func stat(_ name: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 9, weight: .bold)).foregroundStyle(inkFaint)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(rounded(16, .semibold)).monospacedDigit().foregroundStyle(inkStrong)
                Text(unit).font(.system(size: 9, weight: .medium)).foregroundStyle(inkSoft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Uptime & Screen Time

@MainActor
final class UptimeWidget: ObservableObject, PackWidget {
    let id = "uptime"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "uptime")
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var screenAsleep = false
    private var locked = false
    private static let step = 30.0

    @Published var boot = Date()
    @Published var wake: Date?
    /// Active seconds per hour of today (24 slots). Counted while the widget is on.
    @Published var hours: [Double] = Array(repeating: 0, count: 24)
    @Published var yesterday: Double = 0
    private var day = ""

    var controls: [HoverControl] { [] }

    private static func dayKey(_ d: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    func start(_ host: HostState) {
        boot = Self.sysctlDate("kern.boottime") ?? Date()
        wake = Self.sysctlDate("kern.waketime").flatMap { $0 > boot ? $0 : nil }
        day = prefs.string("day", Self.dayKey())
        hours = (prefs.data("hours").flatMap { try? JSONDecoder().decode([Double].self, from: $0) }) ?? hours
        if hours.count != 24 { hours = Array(repeating: 0, count: 24) }
        yesterday = prefs.double("yesterday", 0)
        rollDay()

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenAsleep = true }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenAsleep = false }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake = Date() }
        })
        let dn = DistributedNotificationCenter.default()
        observers.append(dn.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.locked = true }
        })
        observers.append(dn.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.locked = false }
        })
        timer = everyInterval(Self.step) { [weak self] in self?.count() }
    }

    func stop() {
        timer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
        save()
    }

    private static func sysctlDate(_ name: String) -> Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname(name, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    /// Counts a step as "in use" if there was keyboard, mouse or trackpad input in the last two
    /// minutes and the screen is awake and unlocked.
    private func count() {
        rollDay()
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard idle < 120, !screenAsleep, !locked else { return }
        let h = Calendar.current.component(.hour, from: Date())
        hours[h] += Self.step
        if Int(hours.reduce(0, +)) % 300 == 0 { save() }
    }

    private func rollDay() {
        let today = Self.dayKey()
        guard today != day else { return }
        let wasYesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()).map(Self.dayKey) == day
        yesterday = wasYesterday ? hours.reduce(0, +) : 0
        hours = Array(repeating: 0, count: 24)
        day = today
        save()
    }

    private func save() {
        prefs.set(try? JSONEncoder().encode(hours), "hours")
        prefs.set(day, "day")
        prefs.set(yesterday, "yesterday")
    }

    var today: Double { hours.reduce(0, +) }

    func hub(_ key: String, _ value: String) {
        if key == "resetToday" { hours = Array(repeating: 0, count: 24); save() }
    }

    func view(_ host: HostState) -> AnyView { AnyView(UptimeView(w: self, host: host)) }
}

private func span(_ s: Double) -> String {
    let m = Int(s / 60)
    if m < 60 { return "\(m)m" }
    let h = m / 60
    if h < 24 { return "\(h)h \(m % 60)m" }
    return "\(h / 24)d \(h % 24)h"
}

struct UptimeView: View {
    @ObservedObject var w: UptimeWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let up = ctx.date.timeIntervalSince(w.boot)
            Group {
                switch host.size {
                case .small:
                    VStack(alignment: .leading, spacing: 3) {
                        WidgetHeader(symbol: "power", title: "Uptime", tint: Color(Palette.teal.0))
                        Text(span(up)).font(rounded(24, .bold)).foregroundStyle(inkStrong).minimumScaleFactor(0.6).lineLimit(1)
                        Text("since " + w.boot.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft)
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            Image(systemName: "hourglass").font(.system(size: 10)).foregroundStyle(Color(Palette.orange.0))
                            Text("Screen " + span(w.today)).font(rounded(12.5, .semibold)).foregroundStyle(inkStrong)
                        }
                        Text("in use today").font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft)
                    }
                default:
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 16) {
                            block("power", "UPTIME", span(up), "since " + w.boot.formatted(.dateTime.weekday(.abbreviated).hour().minute()), Palette.teal.0)
                            if let wk = w.wake, host.size == .large {
                                block("sun.horizon", "AWAKE", span(ctx.date.timeIntervalSince(wk)), "since " + wk.formatted(date: .omitted, time: .shortened), Palette.blue.0)
                            }
                            block("hourglass", "SCREEN TIME", span(w.today), w.yesterday > 0 ? "yesterday " + span(w.yesterday) : "in use today", Palette.orange.0)
                        }
                        chart(ctx.date)
                    }
                }
            }
            .padding(host.size.padding)
        }
    }

    private func block(_ symbol: String, _ title: String, _ value: String, _ note: String, _ c: NSColor) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color(c))
                Text(title).font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint)
            }
            Text(value).font(rounded(20, .bold)).foregroundStyle(inkStrong).lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
        }
    }

    private func chart(_ now: Date) -> some View {
        let current = Calendar.current.component(.hour, from: now)
        let peak = max(w.hours.max() ?? 1, 900)
        return VStack(spacing: 3) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(h == current ? Color(Palette.orange.0) : Color(Palette.orange.0).opacity(h < current ? 0.55 : 0.15))
                        .frame(height: max(2, CGFloat(w.hours[h] / peak) * (host.size == .large ? 120 : 42)))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            HStack {
                ForEach(["12a", "6a", "12p", "6p"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(inkFaint)
        }
    }
}

// MARK: - Quick Toggles

@MainActor
final class TogglesWidget: ObservableObject, PackWidget {
    struct Toggle: Identifiable {
        let id: String
        let name: String
        let on: String
        let off: String
    }

    let id = "toggles"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "toggles")
    weak var host: HostState?
    private var assertion: IOPMAssertionID = 0
    private var observers: [NSObjectProtocol] = []

    @Published var dark = false
    @Published var awake = false
    @Published var icons = true
    @Published var muted = false
    @Published var dnd = false

    static let all: [Toggle] = [
        Toggle(id: "dark", name: "Dark Mode", on: "moon.fill", off: "sun.max.fill"),
        Toggle(id: "awake", name: "Keep Awake", on: "cup.and.saucer.fill", off: "cup.and.saucer"),
        Toggle(id: "dnd", name: "Do Not Disturb", on: "moon.zzz.fill", off: "moon.zzz"),
        Toggle(id: "mute", name: "Mute", on: "speaker.slash.fill", off: "speaker.wave.2.fill"),
        Toggle(id: "icons", name: "Desktop Icons", on: "menubar.dock.rectangle", off: "rectangle.dashed"),
        Toggle(id: "sleep", name: "Screen Off", on: "display", off: "display"),
    ]

    var controls: [HoverControl] { [] }

    func start(_ host: HostState) {
        self.host = host
        dnd = prefs.bool("dnd", false)
        readState()
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readState() }
            })
    }

    func stop() {
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
        setAwake(false)
    }

    private func readState() {
        dark = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String == "Dark"
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        icons = (CFPreferencesCopyAppValue("CreateDesktop" as CFString, "com.apple.finder" as CFString) as? Bool) ?? true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let m = Shell.run("/usr/bin/osascript", ["-e", "output muted of (get volume settings)"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.muted = m } }
        }
    }

    func isOn(_ id: String) -> Bool {
        switch id {
        case "dark": return dark
        case "awake": return awake
        case "dnd": return dnd
        case "mute": return muted
        case "icons": return icons
        default: return false
        }
    }

    private func background(_ tool: String, _ args: [String], then: (@MainActor () -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Shell.run(tool, args, timeout: 20)
            DispatchQueue.main.async { MainActor.assumeIsolated { then?() } }
        }
    }

    func tap(_ id: String) {
        switch id {
        case "dark":
            dark.toggle()
            background("/usr/bin/osascript",
                       ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)"]) { [weak self] in
                self?.readState()
            }
        case "awake": setAwake(!awake)
        case "mute":
            muted.toggle()
            background("/usr/bin/osascript", ["-e", "set volume output muted \(muted)"])
        case "icons":
            icons.toggle()
            let v = icons
            DispatchQueue.global(qos: .userInitiated).async {
                _ = Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", v ? "true" : "false"])
                _ = Shell.run("/usr/bin/killall", ["Finder"])
            }
        case "dnd":
            let on = prefs.string("shortcutOn", ""), off = prefs.string("shortcutOff", "")
            if on.isEmpty || off.isEmpty {
                hub("setShortcuts", "")
                return
            }
            dnd.toggle()
            prefs.set(dnd, "dnd")
            background("/usr/bin/shortcuts", ["run", dnd ? on : off])
        case "sleep":
            background("/usr/bin/pmset", ["displaysleepnow"])
        default: break
        }
        host?.flash(Self.all.first { $0.id == id }.map { t in
            id == "sleep" ? "Screen off" : "\(t.name) \(isOn(id) ? "on" : "off")"
        } ?? "")
    }

    private func setAwake(_ on: Bool) {
        if on, assertion == 0 {
            var a: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Glass Widgets: Keep Awake" as CFString, &a) == kIOReturnSuccess {
                assertion = a
            }
        } else if !on, assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
        awake = assertion != 0
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { true }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "setShortcuts":
            guard let on = Ask.text("Do Not Disturb On", "macOS has no switch apps can use, so the button runs two of your Shortcuts. Make one with “Set Focus” turned on and one turned off, then type their names.",
                                    value: prefs.string("shortcutOn", ""), placeholder: "e.g. DND On") else { return }
            let off = Ask.text("Do Not Disturb Off", "The Shortcut that turns it off.",
                               value: prefs.string("shortcutOff", ""), placeholder: "e.g. DND Off") ?? ""
            prefs.set(on, "shortcutOn"); prefs.set(off, "shortcutOff")
        default:
            if Self.all.contains(where: { $0.id == key }) { tap(key) }
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(TogglesView(w: self, host: host)) }
}

struct TogglesView: View {
    @ObservedObject var w: TogglesWidget
    @ObservedObject var host: HostState

    private let tints: [String: Color] = [
        "dark": Color(hex: 0x8E8CFF), "awake": Color(hex: 0xFFB340), "dnd": Color(hex: 0xA77BFF),
        "mute": Color(hex: 0xFF6B6B), "icons": Color(hex: 0x5CE1E6), "sleep": Color(hex: 0x9AA0A6),
    ]

    var body: some View {
        let list = host.size == .small ? Array(TogglesWidget.all.prefix(4)) : TogglesWidget.all
        let cols = host.size == .small ? 2 : 3
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
            ForEach(list) { t in button(t) }
        }
        .padding(host.size.padding)
        .frame(maxHeight: .infinity)
    }

    private func button(_ t: TogglesWidget.Toggle) -> some View {
        let on = w.isOn(t.id)
        let tint = tints[t.id] ?? .white
        let h: CGFloat = host.size == .large ? 92 : host.size == .medium ? 58 : 60
        return Button { w.tap(t.id) } label: {
            VStack(spacing: host.size == .small ? 0 : 5) {
                Image(systemName: on ? t.on : t.off)
                    .font(.system(size: host.size == .large ? 24 : 17, weight: .semibold))
                    .foregroundStyle(on ? Color.white : tint)
                    .frame(width: host.size == .large ? 46 : 32, height: host.size == .large ? 46 : 32)
                    .background(Circle().fill(on ? tint.opacity(0.85) : Color.white.opacity(0.1)))
                if host.size != .small {
                    Text(t.name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(on ? inkStrong : inkSoft).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: h)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(on ? 0.1 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(LauncherButtonStyle())
        .help(t.name)
        .animation(.easeInOut(duration: 0.25), value: on)
    }
}
