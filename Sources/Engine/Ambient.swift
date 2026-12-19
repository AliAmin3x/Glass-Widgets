// The Widget Pack's ambient widgets: World Clocks, Photo Frame, Year Progress, Breathing, Developer.

import AppKit
import ImageIO
import Photos
import Security
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}
private let handDigits = "Noteworthy-Bold"
private let handCaps = "MarkerFelt-Wide"

// MARK: - World Clocks

@MainActor
final class WorldClocksWidget: ObservableObject, PackWidget {
    struct City: Equatable { let name: String; let zone: TimeZone }

    let id = "worldclocks"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "worldclocks")
    @Published var cities: [City] = []
    @Published var use24 = false

    var controls: [HoverControl] { [] }

    static let presets: [(String, String)] = [
        ("Lahore", "Asia/Karachi"), ("Dubai", "Asia/Dubai"), ("London", "Europe/London"), ("New York", "America/New_York"),
        ("San Francisco", "America/Los_Angeles"), ("Tokyo", "Asia/Tokyo"), ("Sydney", "Australia/Sydney"),
        ("Paris", "Europe/Paris"), ("Berlin", "Europe/Berlin"), ("Istanbul", "Europe/Istanbul"), ("Riyadh", "Asia/Riyadh"),
        ("Delhi", "Asia/Kolkata"), ("Singapore", "Asia/Singapore"), ("Hong Kong", "Asia/Hong_Kong"),
        ("Toronto", "America/Toronto"), ("Chicago", "America/Chicago"), ("São Paulo", "America/Sao_Paulo"),
        ("Cairo", "Africa/Cairo"), ("Moscow", "Europe/Moscow"), ("Seoul", "Asia/Seoul"), ("Auckland", "Pacific/Auckland"),
    ]

    func start(_ host: HostState) { load() }
    func stop() {}

    private func load() {
        let saved = prefs.strings("cities") ?? ["London|Europe/London", "New York|America/New_York",
                                                "Dubai|Asia/Dubai", "Tokyo|Asia/Tokyo"]
        cities = saved.compactMap {
            let p = $0.split(separator: "|").map(String.init)
            guard p.count == 2, let z = TimeZone(identifier: p[1]) else { return nil }
            return City(name: p[0], zone: z)
        }
        use24 = prefs.bool("use24", false)
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "use24": use24 = value == "1"; prefs.set(use24, "use24")
        case "editCities":
            var picked: [String] = []
            for slot in 1...4 {
                let current = slot <= cities.count ? cities[slot - 1].name : nil
                let opts = (slot > 1 ? ["None"] : []) + WorldClocksWidget.presets.map(\.0)
                guard let pick = Ask.choice("City \(slot) of 4", slot > 1 ? "Choose None to stop here." : "",
                                            options: opts, selected: current ?? (slot > 1 ? "None" : nil)) else { return }
                if pick == "None" { break }
                if let z = WorldClocksWidget.presets.first(where: { $0.0 == pick }) { picked.append("\(z.0)|\(z.1)") }
            }
            if !picked.isEmpty { prefs.set(picked, "cities"); load() }
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(WorldClocksView(w: self, host: host)) }
}

struct WorldClocksView: View {
    @ObservedObject var w: WorldClocksWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let shown = Array(w.cities.prefix(host.size == .small ? 2 : 4))
            Group {
                if host.size == .large {
                    VStack(spacing: 8) { ForEach(shown, id: \.name) { row($0, ctx.date) } }
                } else if host.size == .medium {
                    HStack(spacing: 8) { ForEach(shown, id: \.name) { tile($0, ctx.date) } }
                } else {
                    VStack(spacing: 8) { ForEach(shown, id: \.name) { mini($0, ctx.date) } }
                }
            }
            .padding(host.size.padding)
        }
    }

    private func info(_ c: WorldClocksWidget.City, _ now: Date) -> (time: String, ampm: String, hour: Double, offset: String, day: String) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = c.zone
        let h = cal.component(.hour, from: now), m = cal.component(.minute, from: now)
        let time = w.use24 ? String(format: "%d:%02d", h, m) : String(format: "%d:%02d", h % 12 == 0 ? 12 : h % 12, m)
        let diff = (c.zone.secondsFromGMT(for: now) - TimeZone.current.secondsFromGMT(for: now)) / 60
        let off = diff == 0 ? "Local" : String(format: "%@%d%@", diff > 0 ? "+" : "−", abs(diff) / 60,
                                              abs(diff) % 60 == 0 ? "h" : ":\(String(format: "%02d", abs(diff) % 60))")
        var local = Calendar.current; local.timeZone = .current
        let dayDiff = cal.component(.day, from: now) - local.component(.day, from: now)
        let day = dayDiff == 0 ? "Today" : (dayDiff == 1 || dayDiff < -20 ? "Tomorrow" : "Yesterday")
        return (time, w.use24 ? "" : (h < 12 ? "AM" : "PM"), Double(h) + Double(m) / 60, off, day)
    }

    /// Day/night shading: a sky tint for the local hour of each city.
    private func shade(_ hour: Double) -> LinearGradient {
        let day = hour >= 7 && hour < 18, dusk = (hour >= 18 && hour < 20) || (hour >= 5 && hour < 7)
        let colors: [Color] = day ? [Color(red: 0.36, green: 0.62, blue: 0.95).opacity(0.38), Color(red: 0.55, green: 0.78, blue: 1).opacity(0.18)]
            : dusk ? [Color(red: 0.95, green: 0.55, blue: 0.4).opacity(0.34), Color(red: 0.45, green: 0.3, blue: 0.6).opacity(0.2)]
            : [Color(red: 0.06, green: 0.08, blue: 0.22).opacity(0.5), Color(red: 0.12, green: 0.1, blue: 0.3).opacity(0.3)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    private func symbol(_ hour: Double) -> String {
        hour >= 7 && hour < 18 ? "sun.max.fill" : ((hour >= 18 && hour < 20) || (hour >= 5 && hour < 7) ? "sun.horizon.fill" : "moon.stars.fill")
    }

    private func tile(_ c: WorldClocksWidget.City, _ now: Date) -> some View {
        let i = info(c, now)
        return VStack(spacing: 2) {
            Image(systemName: symbol(i.hour)).font(.system(size: 12)).foregroundStyle(inkSoft).symbolRenderingMode(.hierarchical)
            Spacer(minLength: 0)
            Text(i.time).font(.custom(handDigits, size: 28)).foregroundStyle(inkStrong).minimumScaleFactor(0.6).lineLimit(1)
            Text(i.ampm).font(.custom(handCaps, size: 10)).foregroundStyle(inkSoft).frame(height: i.ampm.isEmpty ? 0 : 12)
            Spacer(minLength: 0)
            Text(c.name.uppercased()).font(.custom(handCaps, size: 11)).foregroundStyle(inkStrong).lineLimit(1).minimumScaleFactor(0.7)
            Text(i.day == "Today" ? i.offset : "\(i.day.prefix(3)) · \(i.offset)")
                .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(inkSoft).lineLimit(1)
        }
        .padding(.vertical, 9).padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(shade(i.hour)))
    }

    private func mini(_ c: WorldClocksWidget.City, _ now: Date) -> some View {
        let i = info(c, now)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(c.name).font(.custom(handCaps, size: 12)).foregroundStyle(inkStrong).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 2)
                Image(systemName: symbol(i.hour)).font(.system(size: 10)).foregroundStyle(inkSoft).symbolRenderingMode(.hierarchical)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(i.time).font(.custom(handDigits, size: 24)).foregroundStyle(inkStrong)
                Text(i.ampm).font(.custom(handCaps, size: 9)).foregroundStyle(inkSoft)
                Spacer(minLength: 0)
                Text(i.offset).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(inkSoft)
            }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(shade(i.hour)))
    }

    private func row(_ c: WorldClocksWidget.City, _ now: Date, compact: Bool = false) -> some View {
        let i = info(c, now)
        return HStack(spacing: 8) {
            if !compact {
                Image(systemName: symbol(i.hour)).font(.system(size: 14)).foregroundStyle(inkSoft).symbolRenderingMode(.hierarchical)
                    .frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(c.name).font(.custom(handCaps, size: compact ? 13 : 17)).foregroundStyle(inkStrong).lineLimit(1)
                Text(i.day == "Today" ? i.offset : "\(i.day) · \(i.offset)")
                    .font(.system(size: compact ? 9.5 : 11, weight: .semibold)).foregroundStyle(inkSoft).lineLimit(1)
            }
            Spacer(minLength: 2)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(i.time).font(.custom(handDigits, size: compact ? 22 : 32)).foregroundStyle(inkStrong)
                Text(i.ampm).font(.custom(handCaps, size: compact ? 9 : 11)).foregroundStyle(inkSoft)
            }
        }
        .padding(.horizontal, compact ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(shade(i.hour)))
    }
}

// MARK: - Photo Frame

@MainActor
final class PhotoWidget: ObservableObject, PackWidget {
    let id = "photos"
    let sizes: [WidgetSize] = [.small, .medium, .large, .extraLarge]
    let defaultSize = WidgetSize.large
    let ownsBackground = true
    let prefs = Prefs(id: "photos")
    private var timer: Timer?
    private var files: [URL] = []
    private var assets: [PHAsset] = []
    private var order: [Int] = []
    private var cursor = 0
    private var visible = true
    weak var host: HostState?

    @Published var image: CGImage?
    @Published var caption: String?
    @Published var message: String?

    var source: String { prefs.string("source", "Folder") }
    var folder: String { prefs.string("folder", NSHomeDirectory() + "/Pictures") }
    var interval: Double { Double(prefs.int("minutes", 5)) * 60 }

    var controls: [HoverControl] {
        [HoverControl(symbol: "forward.fill") { [weak self] in self?.advance() },
         HoverControl(symbol: "folder") { [weak self] in self?.hub("chooseFolder", "") }]
    }

    func start(_ host: HostState) {
        self.host = host
        reload()
    }

    func stop() { timer?.invalidate(); image = nil }

    func setPaused(_ p: Bool) {
        visible = !p
        if p { timer?.invalidate() } else { schedule() }
    }

    private func schedule() {
        timer?.invalidate()
        guard visible else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func reload() {
        message = nil
        files = []; assets = []
        if source == "Photos Library" {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard status == .authorized || status == .limited else {
                            self.message = "Allow Photos in System Settings › Privacy & Security › Photos."
                            return
                        }
                        self.loadLibrary()
                    }
                }
            }
        } else {
            let root = URL(fileURLWithPath: folder)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let exts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp"]
                var found: [URL] = []
                if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let u as URL in e where exts.contains(u.pathExtension.lowercased()) {
                        found.append(u)
                        if found.count >= 2000 { break }
                    }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.files = found
                        if found.isEmpty { self.message = "No photos in \(root.lastPathComponent). Choose a folder with the folder button." }
                        self.shuffle()
                    }
                }
            }
        }
    }

    private func loadLibrary() {
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 3000
        var list: [PHAsset] = []
        let cal = Calendar.current
        let today = cal.dateComponents([.month, .day, .year], from: Date())
        var onThisDay: [PHAsset] = []
        PHAsset.fetchAssets(with: opts).enumerateObjects { a, _, _ in
            list.append(a)
            if let d = a.creationDate {
                let c = cal.dateComponents([.month, .day, .year], from: d)
                if c.month == today.month && c.day == today.day && c.year != today.year { onThisDay.append(a) }
            }
        }
        // "On this day" memories first, then everything else.
        assets = prefs.bool("onThisDay", true) && !onThisDay.isEmpty ? onThisDay + list.filter { !onThisDay.contains($0) } : list
        if assets.isEmpty { message = "Your Photos library has no pictures yet." }
        shuffle(keepFirst: prefs.bool("onThisDay", true) ? onThisDay.count : 0)
    }

    private func shuffle(keepFirst: Int = 0) {
        let n = source == "Photos Library" ? assets.count : files.count
        guard n > 0 else { return }
        order = Array(0..<min(keepFirst, n)) + Array(min(keepFirst, n)..<n).shuffled()
        cursor = 0
        show()
        schedule()
    }

    func advance() {
        guard !order.isEmpty else { return }
        cursor = (cursor + 1) % order.count
        show()
    }

    private func show() {
        guard !order.isEmpty else { return }
        let idx = order[cursor]
        let side = (host?.size.card.width ?? 344) * 2.2
        if source == "Photos Library", idx < assets.count {
            let a = assets[idx]
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat
            o.isNetworkAccessAllowed = true
            o.resizeMode = .fast
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: side, height: side),
                                                  contentMode: .aspectFill, options: o) { [weak self] img, _ in
                let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.present(cg, date: a.creationDate) }
                }
            }
        } else if idx < files.count {
            let url = files[idx]
            DispatchQueue.global(qos: .utility).async { [weak self] in
                // A thumbnail sized for the card: decoding full photos would waste memory and CPU.
                var cg: CGImage?
                var date: Date?
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
                    if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                       let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
                       let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                        let f = DateFormatter(); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
                        date = f.date(from: s)
                    }
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.present(cg, date: date) } }
            }
        }
    }

    private func present(_ cg: CGImage?, date: Date?) {
        guard let cg else { return }
        image = cg
        if let date {
            let cal = Calendar.current
            let years = cal.component(.year, from: Date()) - cal.component(.year, from: date)
            let same = cal.component(.month, from: date) == cal.component(.month, from: Date())
                && cal.component(.day, from: date) == cal.component(.day, from: Date())
            caption = same && years > 0 ? "On this day · \(years) year\(years == 1 ? "" : "s") ago"
                : date.formatted(.dateTime.month(.wide).day().year())
        } else { caption = nil }
    }

    func doubleClick() { advance() }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "source": prefs.set(value, "source"); reload()
        case "minutes": prefs.set(Int(value.split(separator: " ").first ?? "") ?? 5, "minutes"); schedule()
        case "onThisDay": prefs.set(value == "1", "onThisDay"); if source == "Photos Library" { reload() }
        case "showCaption": prefs.set(value == "1", "showCaption"); objectWillChange.send()
        case "next": advance()
        case "chooseFolder":
            let p = NSOpenPanel()
            p.canChooseDirectories = true; p.canChooseFiles = false
            p.message = "Choose a folder of photos"
            p.directoryURL = URL(fileURLWithPath: folder)
            Focus.borrow()
            if p.runModalReturningFocus() == .OK, let u = p.url {
                prefs.set(u.path, "folder"); prefs.set("Folder", "source"); reload()
            }
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(PhotoView(w: self, host: host)) }
}

/// Shows the photo in a layer and crossfades to the next with one GPU transition.
final class CrossfadeView: NSView {
    private let imageLayer = CALayer()
    var image: CGImage? {
        didSet {
            guard image !== oldValue else { return }
            let t = CATransition()
            t.type = .fade
            t.duration = 1.2
            imageLayer.add(t, forKey: "fade")
            imageLayer.contents = image
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(imageLayer)
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }
}

struct Crossfade: NSViewRepresentable {
    var image: CGImage?
    func makeNSView(context: Context) -> CrossfadeView { CrossfadeView() }
    func updateNSView(_ v: CrossfadeView, context: Context) { v.image = image }
}

struct PhotoView: View {
    @ObservedObject var w: PhotoWidget
    @ObservedObject var host: HostState

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if host.theme.isGlass {
                NativeGlass(cornerRadius: Config.cornerRadius, clear: host.theme == .clearGlass, tint: host.glassTint)
            } else {
                FlowingBackground(colors: host.theme.colors, paused: true)
            }
            Crossfade(image: w.image)
            if let m = w.message, w.image == nil {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 26)).foregroundStyle(inkSoft)
                    Text(m).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft).multilineTextAlignment(.center)
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let c = w.caption, w.image != nil, w.prefs.bool("showCaption", true), host.size != .small {
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
                    .allowsHitTesting(false)
                Text(c).font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
                    .padding(host.size.padding)
            }
        }
    }
}

// MARK: - Year Progress

@MainActor
final class YearProgressWidget: ObservableObject, PackWidget {
    let id = "yearprogress"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "yearprogress")
    @Published var style = "Bars"
    var controls: [HoverControl] {
        [HoverControl(symbol: style == "Bars" ? "circle.circle" : "chart.bar.fill") { [weak self] in
            guard let self else { return }
            self.hub("style", self.style == "Bars" ? "Rings" : "Bars")
        }]
    }
    func start(_ host: HostState) { style = prefs.string("style", "Bars") }
    func stop() {}
    func hub(_ key: String, _ value: String) {
        if key == "style" { style = value; prefs.set(value, "style") }
    }
    func view(_ host: HostState) -> AnyView { AnyView(YearProgressView(w: self, host: host)) }
}

struct YearProgressView: View {
    @ObservedObject var w: YearProgressWidget
    @ObservedObject var host: HostState

    private func fraction(_ unit: Calendar.Component, _ now: Date) -> Double {
        let cal = Calendar.current
        guard let iv = cal.dateInterval(of: unit, for: now) else { return 0 }
        return now.timeIntervalSince(iv.start) / iv.duration
    }

    private func items(_ now: Date) -> [(String, String, Double, (NSColor, NSColor))] {
        let cal = Calendar.current
        let dayOfYear = cal.ordinality(of: .day, in: .year, for: now) ?? 1
        let daysInYear = cal.range(of: .day, in: .year, for: now)?.count ?? 365
        return [
            ("Day", now.formatted(.dateTime.weekday(.wide)), fraction(.day, now), Palette.orange),
            ("Week", "Week \(cal.component(.weekOfYear, from: now))", fraction(.weekOfYear, now), Palette.teal),
            ("Month", now.formatted(.dateTime.month(.wide)), fraction(.month, now), Palette.purple),
            ("Year", "Day \(dayOfYear) of \(daysInYear)", fraction(.year, now), Palette.blue),
        ]
    }

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let list = items(ctx.date)
            Group {
                if host.size == .small {
                    let y = list[3]
                    VStack(spacing: 6) {
                        ZStack {
                            Ring(value: y.2, colors: y.3, lineWidth: 9).frame(width: 100, height: 100)
                            VStack(spacing: 0) {
                                Text("\(Int(y.2 * 100))%").font(rounded(24, .bold)).foregroundStyle(inkStrong)
                                Text(String(Calendar.current.component(.year, from: ctx.date))).font(rounded(10, .bold)).foregroundStyle(inkSoft)
                            }
                        }
                        Text(y.1).font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
                    }
                } else if w.style == "Rings" {
                    VStack(spacing: 10) {
                        if host.size == .large {
                            WidgetHeader(symbol: "calendar.day.timeline.left", title: "Progress", trailing: String(Calendar.current.component(.year, from: ctx.date)))
                                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                        }
                        let side: CGFloat = host.size == .large ? 112 : 64
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: host.size == .large ? 2 : 4),
                                  spacing: host.size == .large ? 18 : 0) {
                            ForEach(list, id: \.0) { i in
                                VStack(spacing: 5) {
                                    ZStack {
                                        Ring(value: i.2, colors: i.3, lineWidth: host.size == .large ? 10 : 7).frame(width: side, height: side)
                                        Text("\(Int(i.2 * 100))%").font(rounded(host.size == .large ? 20 : 13, .bold)).foregroundStyle(inkStrong)
                                    }
                                    Text(i.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
                                }
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: host.size == .large ? 18 : 9) {
                        if host.size == .large {
                            WidgetHeader(symbol: "calendar.day.timeline.left", title: "Progress", trailing: String(Calendar.current.component(.year, from: ctx.date)))
                                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                        }
                        ForEach(list, id: \.0) { i in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(i.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
                                    Text(i.1).font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
                                    Spacer()
                                    Text("\(Int(i.2 * 100))%").font(rounded(12)).monospacedDigit().foregroundStyle(inkStrong)
                                }
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.white.opacity(0.09))
                                        Capsule().fill(LinearGradient(colors: [Color(i.3.0), Color(i.3.1)], startPoint: .leading, endPoint: .trailing))
                                            .frame(width: max(5, g.size.width * i.2))
                                    }
                                }
                                .frame(height: host.size == .large ? 8 : 5)
                            }
                        }
                        if host.size == .large { Spacer(minLength: 0) }
                    }
                }
            }
            .padding(host.size.padding)
            .animation(.easeInOut(duration: 0.4), value: w.style)
        }
    }
}

// MARK: - Breathing

@MainActor
final class BreathingWidget: ObservableObject, PackWidget {
    enum Pattern: String, CaseIterable {
        case calm = "Calm 4-6", box = "Box 4-4-4-4", relax = "Relax 4-7-8"
        /// in, hold, out, hold (seconds)
        var steps: (Double, Double, Double, Double) {
            switch self { case .calm: (4, 0, 6, 0); case .box: (4, 4, 4, 4); case .relax: (4, 7, 8, 0) }
        }
    }

    let id = "breathing"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "breathing")
    private var reminder: Timer?
    private var stopTimer: Timer?
    weak var host: HostState?

    @Published var active = false
    @Published var pattern = Pattern.calm
    @Published var startedAt = Date()

    var controls: [HoverControl] {
        [HoverControl(symbol: active ? "stop.fill" : "play.fill") { [weak self] in self?.toggle() }]
    }

    func start(_ host: HostState) {
        self.host = host
        pattern = Pattern(rawValue: prefs.string("pattern", "")) ?? .calm
        scheduleReminder()
    }

    func stop() { reminder?.invalidate(); stopTimer?.invalidate() }

    func doubleClick() { toggle() }

    func toggle() {
        active.toggle()
        startedAt = Date()
        stopTimer?.invalidate()
        if active {
            let mins = Double(prefs.int("minutes", 1))
            let t = Timer(timeInterval: mins * 60, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.active else { return }
                    self.active = false
                    self.host?.flash("Well done")
                    NSSound(named: "Purr")?.play()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            stopTimer = t
        }
    }

    /// Optional nudge at the top of every hour: a soft sound and a note on the widget.
    private func scheduleReminder() {
        reminder?.invalidate()
        guard prefs.bool("hourly", false) else { return }
        let cal = Calendar.current
        let next = cal.nextDate(after: Date(), matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime)!
        let t = Timer(fire: next, interval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.active else { return }
                NSSound(named: "Tink")?.play()
                self.host?.flash("Time for a one-minute breather")
            }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        reminder = t
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "pattern": if let p = Pattern(rawValue: value) { pattern = p; prefs.set(value, "pattern"); if active { startedAt = Date() } }
        case "minutes": prefs.set(Int(value.split(separator: " ").first ?? "") ?? 1, "minutes")
        case "hourly": prefs.set(value == "1", "hourly"); scheduleReminder()
        case "start": toggle()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(BreathingView(w: self, host: host)) }
}

/// The breathing circle and its words: one keyframe loop each, all on the GPU, zero CPU while it runs.
final class BreathLayerView: NSView {
    private let glow = CAGradientLayer()
    private let circle = CAShapeLayer()
    private let ring = CAShapeLayer()
    private var words: [CATextLayer] = []
    private var key = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        glow.type = .radial
        glow.colors = [Palette.teal.0.withAlphaComponent(0.45).cgColor, Palette.teal.1.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        circle.fillColor = Palette.teal.0.withAlphaComponent(0.28).cgColor
        circle.strokeColor = Palette.teal.0.withAlphaComponent(0.7).cgColor
        circle.lineWidth = 1.5
        ring.fillColor = nil
        ring.strokeColor = NSColor.white.withAlphaComponent(0.12).cgColor
        ring.lineWidth = 1
        ring.lineDashPattern = [2, 4]
        for l in [ring, glow, circle] as [CALayer] { layer?.addSublayer(l) }
        for t in ["Breathe in", "Hold", "Breathe out", "Hold"] {
            let w = CATextLayer()
            w.string = t
            w.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            w.foregroundColor = NSColor(white: 0.88, alpha: 0.9).cgColor
            w.alignmentMode = .center
            w.contentsScale = 2
            w.opacity = 0
            layer?.addSublayer(w)
            words.append(w)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(active: Bool, steps: (Double, Double, Double, Double), started: Date, fontSize: CGFloat) {
        let k = "\(active)|\(steps)|\(started.timeIntervalSince1970)|\(fontSize)|\(bounds.size)"
        guard k != key else { return }
        key = k
        for w in words { w.fontSize = fontSize }
        layoutLayers()
        circle.removeAllAnimations(); glow.removeAllAnimations()
        words.forEach { $0.removeAllAnimations() }
        let small: CGFloat = 0.55
        guard active else {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            circle.transform = CATransform3DMakeScale(small, small, 1)
            glow.transform = CATransform3DMakeScale(small, small, 1)
            words.forEach { $0.opacity = 0 }
            CATransaction.commit()
            return
        }
        let (i, h1, o, h2) = steps
        let total = i + h1 + o + h2
        let t1 = i / total, t2 = (i + h1) / total, t3 = (i + h1 + o) / total
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [small, 1, 1, small, small]
        scale.keyTimes = [0, t1, t2, t3, 1].map { NSNumber(value: $0) }
        let ease = CAMediaTimingFunction(name: .easeInEaseOut), lin = CAMediaTimingFunction(name: .linear)
        scale.timingFunctions = [ease, lin, ease, lin]
        scale.duration = total
        scale.repeatCount = .infinity
        scale.beginTime = CACurrentMediaTime()
        circle.add(scale, forKey: "breath")
        glow.add(scale, forKey: "breath")
        // Each word fades in for its own phase.
        let phases: [(Double, Double)] = [(0, t1), (t1, t2), (t2, t3), (t3, 1)]
        for (n, w) in words.enumerated() {
            let (a, b) = phases[n]
            guard b - a > 0.001 else { continue }
            let f = CAKeyframeAnimation(keyPath: "opacity")
            let edge = min(0.06, (b - a) / 3)
            var times = [0.0, a, a + edge, b - edge, b, 1.0]
            var vals: [Double] = [0, 0, 1, 1, 0, 0]
            if a == 0 { times = [0, edge, b - edge, b, 1]; vals = [0, 1, 1, 0, 0] }
            f.values = vals.map { NSNumber(value: $0) }
            f.keyTimes = times.map { NSNumber(value: $0) }
            f.duration = total
            f.repeatCount = .infinity
            f.beginTime = scale.beginTime
            w.add(f, forKey: "word")
        }
    }

    private func layoutLayers() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let b = bounds
        let d = min(b.width, b.height)
        let r = CGRect(x: b.midX - d / 2, y: b.midY - d / 2, width: d, height: d)
        ring.frame = b
        ring.path = CGPath(ellipseIn: r.insetBy(dx: 1, dy: 1), transform: nil)
        // bounds + position (not frame): these layers are scaled, and frame is undefined under a transform.
        let center = CGPoint(x: r.midX, y: r.midY)
        circle.bounds = CGRect(origin: .zero, size: r.size)
        circle.position = center
        circle.path = CGPath(ellipseIn: circle.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        glow.bounds = CGRect(origin: .zero, size: CGSize(width: d * 1.24, height: d * 1.24))
        glow.position = center
        for w in words {
            let h = w.fontSize * 1.35
            w.frame = CGRect(x: 0, y: b.midY - h / 2, width: b.width, height: h)
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        key = ""
        layoutLayers()
    }
}

struct Breath: NSViewRepresentable {
    var active: Bool
    var steps: (Double, Double, Double, Double)
    var started: Date
    var fontSize: CGFloat
    func makeNSView(context: Context) -> BreathLayerView { BreathLayerView() }
    func updateNSView(_ v: BreathLayerView, context: Context) {
        DispatchQueue.main.async { v.configure(active: active, steps: steps, started: started, fontSize: fontSize) }
    }
}

struct BreathingView: View {
    @ObservedObject var w: BreathingWidget
    @ObservedObject var host: HostState

    var body: some View {
        let side: CGFloat = host.size == .large ? 230 : 120
        let breath = Breath(active: w.active && !host.paused, steps: w.pattern.steps, started: w.startedAt,
                            fontSize: host.size == .large ? 16 : 12)
        Group {
            if host.size == .medium {
                HStack(spacing: 18) {
                    ZStack {
                        breath.frame(width: side, height: side)
                        if !w.active { Image(systemName: "wind").font(.system(size: 18)).foregroundStyle(inkSoft) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Breathe").font(.system(size: 17, weight: .semibold)).foregroundStyle(inkStrong)
                        Text(w.pattern.rawValue).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                        Text(w.active ? "Follow the circle" : "Double-click to begin")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(inkFaint)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, host.size.padding)
            } else {
                ZStack {
                    breath.frame(width: side, height: side)
                    if !w.active {
                        VStack(spacing: 4) {
                            Image(systemName: "wind").font(.system(size: host.size == .large ? 26 : 18)).foregroundStyle(inkSoft)
                            Text("Breathe").font(.system(size: host.size == .large ? 15 : 12, weight: .semibold)).foregroundStyle(inkSoft)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Developer dashboard

struct RepoStatus: Identifiable, Equatable {
    var id: String { path }
    let path: String
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var branch = "—"
    var changed = 0
    var ahead = 0
    var behind = 0
    var ok = true
}

struct PullRequest: Identifiable, Equatable {
    let id: Int
    let title: String
    let repo: String
    let url: String
}

/// Your GitHub token lives in the login Keychain, never in a settings file.
enum TokenStore {
    static let service = "local.widgetengine.github"
    static func read() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func save(_ token: String) {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "github", kSecValueData as String: Data(token.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
}

@MainActor
final class DevWidget: ObservableObject, PackWidget {
    let id = "dev"
    let sizes: [WidgetSize] = [.medium, .large, .extraLarge]
    let defaultSize = WidgetSize.large
    let prefs = Prefs(id: "dev")
    private var timer: Timer?
    private var visible = true
    private var lastRefresh = Date.distantPast

    @Published var repos: [RepoStatus] = []
    @Published var pulls: [PullRequest] = []
    @Published var weeks: [[Int]] = []        // contributions per day, by week, for the past year
    var days: [Int] { weeks.suffix(12).flatMap { $0 } }
    @Published var signedIn = false
    @Published var login = ""

    var controls: [HoverControl] {
        [HoverControl(symbol: "arrow.clockwise") { [weak self] in self?.refresh() },
         HoverControl(symbol: "folder.badge.plus") { [weak self] in self?.hub("addRepo", "") }]
    }

    /// Read once, off the main thread: macOS may ask you to allow the Keychain access (after an
    /// update, for instance), and the widgets must keep running while it asks.
    private var token: String?
    private var tokenLoaded = false

    func start(_ host: HostState) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let t = TokenStore.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.token = t
                    self.tokenLoaded = true
                    self.signedIn = t != nil
                    self.fetchGitHub()
                }
            }
        }
        refresh()
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.visible == true { self?.refresh() } }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() { timer?.invalidate() }

    func setPaused(_ p: Bool) {
        visible = !p
        if !p && Date().timeIntervalSince(lastRefresh) > 600 { refresh() }
    }

    func refresh() {
        lastRefresh = Date()
        let paths = prefs.strings("repos") ?? []
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let git = FileManager.default.fileExists(atPath: "/opt/homebrew/bin/git") ? "/opt/homebrew/bin/git" : "/usr/bin/git"
            let list: [RepoStatus] = paths.map { path in
                var r = RepoStatus(path: path)
                guard let out = Shell.run(git, ["status", "--porcelain=v1", "--branch"], cwd: path, timeout: 6) else {
                    r.ok = false; return r
                }
                let lines = out.split(separator: "\n")
                if let head = lines.first, head.hasPrefix("## ") {
                    let h = head.dropFirst(3)
                    r.branch = String(h.split(separator: ".").first ?? h).replacingOccurrences(of: "No commits yet on ", with: "")
                    if let a = h.range(of: "ahead ") { r.ahead = Int(h[a.upperBound...].prefix { $0.isNumber }) ?? 0 }
                    if let b = h.range(of: "behind ") { r.behind = Int(h[b.upperBound...].prefix { $0.isNumber }) ?? 0 }
                }
                r.changed = lines.count - 1
                return r
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.repos = list } }
        }
        fetchGitHub()
    }

    /// Open pull requests you authored and your contribution calendar, straight from api.github.com.
    private func fetchGitHub() {
        guard tokenLoaded else { return }
        guard let token else { signedIn = false; return }
        signedIn = true
        let query = """
        {"query":"query { viewer { login contributionsCollection { contributionCalendar { weeks { contributionDays { contributionCount } } } } pullRequests(states: OPEN, first: 8, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { number title url repository { nameWithOwner } } } } }"}
        """
        var req = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        req.httpMethod = "POST"
        req.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("WidgetEngine", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(query.utf8)
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let data, (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let viewer = (root["data"] as? [String: Any])?["viewer"] as? [String: Any] else { return }
            let login = viewer["login"] as? String ?? ""
            let weeks = (((viewer["contributionsCollection"] as? [String: Any])?["contributionCalendar"] as? [String: Any])?["weeks"] as? [[String: Any]]) ?? []
            let counts = weeks.map { ($0["contributionDays"] as? [[String: Any]] ?? []).map { $0["contributionCount"] as? Int ?? 0 } }
            let nodes = ((viewer["pullRequests"] as? [String: Any])?["nodes"] as? [[String: Any]]) ?? []
            let prs = nodes.map {
                PullRequest(id: $0["number"] as? Int ?? 0, title: $0["title"] as? String ?? "",
                            repo: ($0["repository"] as? [String: Any])?["nameWithOwner"] as? String ?? "",
                            url: $0["url"] as? String ?? "")
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.login = login; self?.weeks = counts; self?.pulls = prs
                }
            }
        }.resume()
    }

    func doubleClick() {
        if let r = repos.first { NSWorkspace.shared.open(URL(fileURLWithPath: r.path)) }
    }

    func openPR(_ p: PullRequest) {
        if let u = URL(string: p.url), u.host == "github.com" { NSWorkspace.shared.open(u) }
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { false }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "addRepo":
            let p = NSOpenPanel()
            p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
            p.message = "Choose project folders (git repositories) to watch"
            Focus.borrow()
            guard p.runModalReturningFocus() == .OK else { return }
            var list = prefs.strings("repos") ?? []
            for u in p.urls where !list.contains(u.path) { list.append(u.path) }
            prefs.set(list, "repos"); refresh()
        case "removeRepo":
            let list = prefs.strings("repos") ?? []
            guard !list.isEmpty,
                  let pick = Ask.choice("Stop Watching", "", options: list.map { URL(fileURLWithPath: $0).lastPathComponent }, selected: nil)
            else { return }
            prefs.set(list.filter { URL(fileURLWithPath: $0).lastPathComponent != pick }, "repos"); refresh()
        case "connectGitHub":
            // The token is typed by you into a secure field and stored only in your Keychain.
            let alert = NSAlert()
            alert.messageText = "Connect GitHub"
            alert.informativeText = "Paste a fine-grained personal access token (read-only is enough). Create one at github.com › Settings › Developer settings. It's stored in your Keychain and only sent to api.github.com."
            let field = NSSecureTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 24))
            alert.accessoryView = field
            alert.addButton(withTitle: "Connect"); alert.addButton(withTitle: "Cancel")
            Focus.borrow()
            alert.window.initialFirstResponder = field
            if alert.runModalReturningFocus() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
                let t = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                TokenStore.save(t)
                token = t; tokenLoaded = true
                refresh()
            }
        case "disconnectGitHub":
            TokenStore.delete(); token = nil; signedIn = false; pulls = []; weeks = []; login = ""
        case "refresh": refresh()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(DevView(w: self, host: host)) }
}

struct DevView: View {
    @ObservedObject var w: DevWidget
    @ObservedObject var host: HostState

    var body: some View {
        if host.size == .extraLarge { wide } else { regular }
    }

    private var header: some View {
        WidgetHeader(symbol: "chevron.left.forwardslash.chevron.right", title: "Developer",
                     trailing: w.login.isEmpty ? nil : "@" + w.login, tint: Color(Palette.green.0))
            .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
            .frame(height: 18)
    }

    // MARK: Extra Large (4×2): the year's contribution graph, then pull requests (and projects, if any)

    private var wide: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if w.signedIn {
                if w.weeks.isEmpty {
                    Text("Loading from GitHub…").font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkSoft)
                } else {
                    yearGraph
                }
                Divider().overlay(Color.white.opacity(0.08))
                if w.repos.isEmpty {
                    pullList(limit: 5)
                } else {
                    HStack(alignment: .top, spacing: 22) {
                        VStack(alignment: .leading, spacing: 5) {
                            sectionTitle("Projects", "\(w.repos.count)")
                            ForEach(w.repos.prefix(4)) { r in repoRow(r) }
                        }
                        .frame(maxWidth: .infinity)
                        pullList(limit: 4).frame(maxWidth: .infinity)
                    }
                }
            } else {
                Text("Connect GitHub in the Widget Hub to see your contribution graph and pull requests.")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                if !w.repos.isEmpty { VStack(spacing: 5) { ForEach(w.repos.prefix(6)) { r in repoRow(r) } } }
            }
            Spacer(minLength: 0)
        }
        .padding(host.size.padding)
    }

    private func sectionTitle(_ t: String, _ n: String) -> some View {
        HStack {
            Text(t).font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
            Spacer()
            Text(n).font(rounded(11)).foregroundStyle(inkSoft)
        }
    }

    private func pullList(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Open pull requests", "\(w.pulls.count)")
            if w.pulls.isEmpty {
                Text("None open. Nice and tidy.").font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkFaint)
            }
            ForEach(w.pulls.prefix(limit)) { p in
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.pull").font(.system(size: 10)).foregroundStyle(Color(Palette.green.0))
                    Text(p.title).font(.system(size: 12, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
                    Spacer(minLength: 6)
                    Text("\(p.repo.split(separator: "/").last.map(String.init) ?? "") #\(p.id)")
                        .font(.system(size: 10.5)).foregroundStyle(inkFaint).lineLimit(1)
                }
            }
        }
    }

    /// The past year like GitHub's own graph: a column per week, month names on top, totals beside it.
    private var yearGraph: some View { graph(weeks: 52, cell: 8, gap: 2.6, compact: false) }

    private func graph(weeks count: Int, cell: CGFloat, gap: CGFloat, compact: Bool) -> some View {
        let weeks = Array(w.weeks.suffix(count))
        let all = weeks.flatMap { $0 }
        let maxC = max(1, all.max() ?? 1)
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        // The month each column starts in (the graph's last column is this week).
        let starts: [Date] = (0..<weeks.count).map {
            cal.date(byAdding: .weekOfYear, value: -(weeks.count - 1 - $0), to: today) ?? today
        }
        // A month name where a month starts, skipping the first column (usually a month's tail) and
        // any name that would crowd the one before it.
        var labels = Set<Int>()
        var last = -10
        for i in 1..<max(1, starts.count) where cal.component(.month, from: starts[i]) != cal.component(.month, from: starts[i - 1]) {
            if i - last >= 3 && i < starts.count - 1 { labels.insert(i); last = i }
        }
        // Days in a row with a contribution, ending today (or yesterday, if nothing yet today).
        var streak = 0
        for c in (all.last == 0 ? all.dropLast() : all[...]).reversed() { if c > 0 { streak += 1 } else { break } }
        return HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                if !compact { HStack(spacing: gap) {
                    ForEach(Array(starts.enumerated()), id: \.offset) { i, d in
                        Text(labels.contains(i) ? d.formatted(.dateTime.month(.abbreviated)) : "")
                            .font(.system(size: 8.5, weight: .medium)).foregroundStyle(inkFaint)
                            .fixedSize().frame(width: cell, alignment: .leading)
                    }
                } }
                HStack(alignment: .top, spacing: gap) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: gap) {
                            ForEach(Array(week.enumerated()), id: \.offset) { _, c in
                                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                                    .fill(c == 0 ? Color.white.opacity(0.07)
                                          : Color(Palette.green.0).opacity(0.3 + 0.7 * Double(c) / Double(maxC)))
                                    .frame(width: cell, height: cell)
                            }
                        }
                    }
                }
            }
            VStack(alignment: .trailing, spacing: compact ? 5 : 8) {
                stat("\(all.reduce(0, +))", compact ? "\(count / 4) months" : "past year")
                if !compact { stat("\(weeks.suffix(1).flatMap { $0 }.reduce(0, +))", "this week") }
                stat("\(streak)d", "streak")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(big).font(rounded(15, .bold)).foregroundStyle(inkStrong)
            Text(small).font(.system(size: 9.5, weight: .medium)).foregroundStyle(inkFaint)
        }
    }

    // MARK: Medium and Large

    /// Medium (2×1) with no project folders: half a year of contributions and your newest PRs.
    private var compactGitHub: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            if w.weeks.isEmpty {
                Text("Loading from GitHub…").font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkSoft)
            } else {
                graph(weeks: 24, cell: 6.6, gap: 2.2, compact: true)
            }
            if w.pulls.isEmpty {
                Text("No open pull requests").font(.system(size: 11, weight: .medium)).foregroundStyle(inkFaint)
            } else {
                ForEach(w.pulls.prefix(2)) { p in
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.pull").font(.system(size: 9)).foregroundStyle(Color(Palette.green.0))
                        Text(p.title).font(.system(size: 11, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(w.pulls.count > 2 && p == w.pulls[1] ? "+\(w.pulls.count - 2) more" : "#\(p.id)")
                            .font(.system(size: 10)).foregroundStyle(inkFaint).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(host.size.padding)
    }

    @ViewBuilder private var regular: some View {
        if host.size == .medium && w.repos.isEmpty && w.signedIn { compactGitHub } else { regularBody }
    }

    private var regularBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(symbol: "chevron.left.forwardslash.chevron.right", title: "Developer",
                         trailing: w.login.isEmpty ? nil : "@" + w.login, tint: Color(Palette.green.0))
                .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
                .frame(height: 18)
            if w.repos.isEmpty {
                Text("Add project folders from the Widget Hub or the + folder button.")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkSoft)
            } else {
                VStack(spacing: 5) {
                    ForEach(w.repos.prefix(host.size == .large ? 4 : 3)) { r in repoRow(r) }
                }
            }
            if host.size == .large {
                Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 2)
                if w.signedIn {
                    if !w.days.isEmpty { contributions }
                    HStack {
                        Text("Open pull requests").font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
                        Spacer()
                        Text("\(w.pulls.count)").font(rounded(11)).foregroundStyle(inkSoft)
                    }
                    ForEach(w.pulls.prefix(3)) { p in
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.pull").font(.system(size: 10)).foregroundStyle(Color(Palette.green.0))
                            Text(p.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(p.repo.split(separator: "/").last.map(String.init) ?? "").font(.system(size: 10)).foregroundStyle(inkFaint).lineLimit(1)
                        }
                    }
                } else {
                    Text("Connect GitHub in the Widget Hub to see pull requests and contributions.")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(inkFaint)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(host.size.padding)
    }

    private func repoRow(_ r: RepoStatus) -> some View {
        HStack(spacing: 7) {
            Circle().fill(!r.ok ? Color.gray : r.changed > 0 ? Color(Palette.orange.0) : Color(Palette.green.0)).frame(width: 7, height: 7)
            Text(r.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
            Text(r.ok ? r.branch : "not a git repo").font(.system(size: 11, design: .monospaced)).foregroundStyle(inkSoft).lineLimit(1)
            Spacer(minLength: 4)
            if r.ahead > 0 { Label("\(r.ahead)", systemImage: "arrow.up").font(.system(size: 10, weight: .semibold)).foregroundStyle(inkSoft) }
            if r.behind > 0 { Label("\(r.behind)", systemImage: "arrow.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(inkSoft) }
            Text(r.changed == 0 ? "clean" : "\(r.changed) changed").font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(r.changed == 0 ? inkFaint : Color(Palette.orange.0))
        }
        .labelStyle(.titleAndIcon)
    }

    private var contributions: some View {
        let maxC = max(1, w.days.max() ?? 1)
        let weeks = stride(from: 0, to: w.days.count, by: 7).map { Array(w.days[$0..<min($0 + 7, w.days.count)]) }
        return HStack(alignment: .top, spacing: 3) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                VStack(spacing: 3) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, c in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(c == 0 ? Color.white.opacity(0.07) : Color(Palette.green.0).opacity(0.3 + 0.7 * Double(c) / Double(maxC)))
                            .frame(width: 9, height: 9)
                    }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(w.days.reduce(0, +))").font(rounded(16, .bold)).foregroundStyle(inkStrong)
                Text("contributions\n12 weeks").font(.system(size: 9.5, weight: .medium)).foregroundStyle(inkFaint)
                    .multilineTextAlignment(.trailing).fixedSize()
            }
        }
    }
}
