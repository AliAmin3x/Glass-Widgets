// The Widget Pack's information widgets: Stocks & Crypto, News, Currency, Air Quality & UV.
// All of them use free, keyless sources and refresh rarely (every few minutes at most).

import AppKit
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

// MARK: - Shared: fetching and places

enum Fetch {
    /// Gets a URL off the main thread and hands the body back on the main thread (nil on failure).
    static func data(_ url: URL, _ done: @escaping @MainActor (Data?) -> Void) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh) GlassWidgets", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok ? data : nil) } }
        }.resume()
    }

    static func json(_ url: URL, _ done: @escaping @MainActor ([String: Any]?) -> Void) {
        data(url) { d in done(d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) }
    }
}

/// A repeating timer with generous tolerance, so macOS can batch its wake-ups.
@MainActor
func everyInterval(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> Timer {
    let t = Timer(timeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { action() } }
    t.tolerance = seconds * 0.2
    RunLoop.main.add(t, forMode: .common)
    return t
}

struct GeoPlace: Equatable {
    var name: String
    var lat: Double
    var lon: Double
}

/// Where the location-based widgets look: their own choice, else the city picked in the Sky widget.
@MainActor
enum Places {
    static func load(_ prefs: Prefs) -> GeoPlace? {
        if let n = prefs.string("placeName") {
            return GeoPlace(name: n, lat: prefs.double("placeLat", 0), lon: prefs.double("placeLon", 0))
        }
        let sky = "local.skywidget" as CFString
        CFPreferencesAppSynchronize(sky)
        if let n = CFPreferencesCopyAppValue("manualName" as CFString, sky) as? String,
           let lat = CFPreferencesCopyAppValue("manualLat" as CFString, sky) as? Double,
           let lon = CFPreferencesCopyAppValue("manualLon" as CFString, sky) as? Double {
            return GeoPlace(name: n, lat: lat, lon: lon)
        }
        return nil
    }

    static func save(_ p: GeoPlace, _ prefs: Prefs) {
        prefs.set(p.name, "placeName"); prefs.set(p.lat, "placeLat"); prefs.set(p.lon, "placeLon")
    }

    /// Asks for a city, looks it up with Open-Meteo's geocoder, and lets you pick among matches.
    static func choose(_ prefs: Prefs, _ done: @escaping @MainActor (GeoPlace) -> Void) {
        guard let q = Ask.text("Choose City", "Type a city name.", placeholder: "e.g. Lahore"), !q.isEmpty,
              let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://geocoding-api.open-meteo.com/v1/search?count=8&language=en&name=\(enc)") else { return }
        Fetch.json(url) { j in
            let results = (j?["results"] as? [[String: Any]]) ?? []
            let found: [(String, GeoPlace)] = results.compactMap { r in
                guard let n = r["name"] as? String, let la = r["latitude"] as? Double, let lo = r["longitude"] as? Double else { return nil }
                let label = [n, r["admin1"] as? String, r["country"] as? String].compactMap { $0 }.joined(separator: ", ")
                return (label, GeoPlace(name: n, lat: la, lon: lo))
            }
            guard !found.isEmpty else {
                let a = NSAlert(); a.messageText = "No city called “\(q)” was found."; Focus.borrow(); _ = a.runModalReturningFocus()
                return
            }
            var pick = found[0]
            if found.count > 1 {
                guard let label = Ask.choice("Which One?", "", options: found.map(\.0), selected: found[0].0),
                      let p = found.first(where: { $0.0 == label }) else { return }
                pick = p
            }
            save(pick.1, prefs)
            done(pick.1)
        }
    }
}

/// A small line chart drawn once per data change.
struct Sparkline: View {
    let values: [Double]
    let color: Color
    var fill = true

    var body: some View {
        GeometryReader { g in
            let pts = points(g.size)
            if pts.count > 1 {
                ZStack {
                    if fill {
                        Path { p in
                            p.move(to: CGPoint(x: pts[0].x, y: g.size.height))
                            pts.forEach { p.addLine(to: $0) }
                            p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height))
                            p.closeSubpath()
                        }
                        .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    }
                    Path { p in p.addLines(pts) }
                        .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func points(_ s: CGSize) -> [CGPoint] {
        guard values.count > 1, let lo = values.min(), let hi = values.max() else { return [] }
        let span = max(hi - lo, abs(hi) * 0.0005, 1e-9)
        return values.enumerated().map { i, v in
            CGPoint(x: s.width * CGFloat(i) / CGFloat(values.count - 1),
                    y: s.height - 2 - (s.height - 4) * CGFloat((v - lo) / span))
        }
    }
}

private struct Placeholder: View {
    let symbol: String
    let text: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(inkSoft)
            Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkSoft).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private let up = Color(Palette.green.0)
private let down = Color(Palette.red.1)

// MARK: - Stocks & Crypto

struct Quote: Identifiable, Equatable {
    var id: String { symbol }
    let symbol: String
    let name: String
    let price: Double
    let previous: Double
    let currency: String
    let series: [Double]
    var change: Double { previous == 0 ? 0 : (price - previous) / previous }
}

@MainActor
final class StocksWidget: ObservableObject, PackWidget {
    let id = "stocks"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "stocks")
    private var timer: Timer?

    @Published var symbols: [String] = []
    @Published var quotes: [String: Quote] = [:]
    @Published var range = "1 Day"
    @Published var updated: Date?
    @Published var failed = false
    private var paused = false

    var controls: [HoverControl] {
        [HoverControl(symbol: "arrow.clockwise") { [weak self] in self?.refresh() }]
    }

    func start(_ host: HostState) {
        symbols = prefs.strings("symbols") ?? ["AAPL", "MSFT", "BTC-USD", "ETH-USD"]
        range = prefs.string("range", "1 Day")
        refresh()
        timer = everyInterval(300) { [weak self] in if self?.paused == false { self?.refresh() } }
    }

    func stop() { timer?.invalidate() }
    func setPaused(_ p: Bool) { paused = p }

    private var rangeQuery: String {
        switch range {
        case "5 Days": return "range=5d&interval=60m"
        case "1 Month": return "range=1mo&interval=1d"
        default: return "range=1d&interval=15m"
        }
    }

    func refresh() {
        failed = false
        for s in symbols {
            guard let enc = s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(enc)?\(rangeQuery)") else { continue }
            Fetch.json(url) { [weak self] j in
                guard let self else { return }
                guard let r = ((j?["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
                      let meta = r["meta"] as? [String: Any],
                      let price = meta["regularMarketPrice"] as? Double else {
                    if self.quotes[s] == nil { self.failed = true }
                    return
                }
                let closes = (((r["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any])?
                    .compactMap { $0 as? Double } ?? []
                let prev = self.range == "1 Day" ? (meta["chartPreviousClose"] as? Double ?? meta["previousClose"] as? Double ?? closes.first ?? price)
                    : (closes.first ?? price)
                let name = (meta["shortName"] as? String) ?? (meta["longName"] as? String) ?? s
                self.quotes[s] = Quote(symbol: s, name: name, price: price, previous: prev,
                                       currency: meta["currency"] as? String ?? "USD", series: closes + [price])
                self.updated = Date()
            }
        }
    }

    func doubleClick() {
        if let s = symbols.first, let url = URL(string: "https://finance.yahoo.com/quote/\(s)") { NSWorkspace.shared.open(url) }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "range": range = value; prefs.set(value, "range"); quotes = [:]; refresh()
        case "editSymbols":
            guard let t = Ask.text("Watchlist", "Ticker symbols separated by commas. Crypto uses a pair, like BTC-USD.",
                                   value: symbols.joined(separator: ", "), placeholder: "AAPL, TSLA, BTC-USD") else { return }
            let list = t.uppercased().split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty }
            guard !list.isEmpty else { return }
            symbols = Array(list.prefix(8)); prefs.set(symbols, "symbols"); quotes = [:]; refresh()
        case "refresh": refresh()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(StocksView(w: self, host: host)) }
}

private func money(_ v: Double, _ currency: String) -> String {
    let digits = v >= 1000 ? 0 : v >= 1 ? 2 : 4
    return v.formatted(.currency(code: currency).precision(.fractionLength(digits)))
}

private func pct(_ v: Double) -> String {
    (v >= 0 ? "+" : "−") + String(format: "%.2f%%", abs(v) * 100)
}

struct StocksView: View {
    @ObservedObject var w: StocksWidget
    @ObservedObject var host: HostState

    var body: some View {
        let shown = w.symbols.compactMap { w.quotes[$0] }
        Group {
            if shown.isEmpty {
                Placeholder(symbol: w.failed ? "wifi.exclamationmark" : "chart.line.uptrend.xyaxis",
                            text: w.failed ? "Couldn’t load prices.\nCheck the symbols or your connection." : "Loading prices…")
            } else if host.size == .small {
                small(shown[0])
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if host.size == .large {
                        WidgetHeader(symbol: "chart.line.uptrend.xyaxis", title: "Markets", trailing: w.range, tint: up)
                            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                            .frame(height: 18)
                    }
                    ForEach(shown.prefix(host.size == .large ? 6 : 3)) { row($0) }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(host.size.padding)
    }

    private func small(_ q: Quote) -> some View {
        let c = q.change >= 0 ? up : down
        return VStack(alignment: .leading, spacing: 2) {
            Text(q.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(inkStrong)
            Text(q.name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
            Sparkline(values: q.series, color: c).padding(.vertical, 6)
            Text(money(q.price, q.currency)).font(rounded(19, .bold)).monospacedDigit().foregroundStyle(inkStrong)
                .minimumScaleFactor(0.6).lineLimit(1)
            Text(pct(q.change)).font(rounded(12, .semibold)).foregroundStyle(c)
        }
    }

    private func row(_ q: Quote) -> some View {
        let c = q.change >= 0 ? up : down
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(q.symbol).font(.system(size: 12.5, weight: .bold)).foregroundStyle(inkStrong).lineLimit(1)
                Text(q.name).font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
            }
            .frame(width: host.size == .large ? 110 : 96, alignment: .leading)
            Sparkline(values: q.series, color: c, fill: false).frame(height: 22)
            VStack(alignment: .trailing, spacing: 1) {
                Text(money(q.price, q.currency)).font(rounded(12.5, .semibold)).monospacedDigit().foregroundStyle(inkStrong).lineLimit(1)
                Text(pct(q.change)).font(rounded(10, .bold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(c.opacity(0.75)))
            }
            .frame(width: 84, alignment: .trailing)
        }
        .frame(height: host.size == .large ? 42 : 38)
    }
}

// MARK: - News (RSS / Atom)

struct Headline: Identifiable, Equatable {
    var id: String { link + title }
    let title: String
    let link: String
    let source: String
    let date: Date?
}

/// Reads the titles, links and dates out of an RSS or Atom feed.
final class FeedParser: NSObject, XMLParserDelegate {
    private(set) var items: [Headline] = []
    private var channel = ""
    private var inItem = false
    private var text = ""
    private var title = "", link = "", date = ""
    private let fallbackSource: String

    init(source: String) { fallbackSource = source }

    static func parse(_ data: Data, source: String) -> [Headline] {
        let p = FeedParser(source: source)
        let x = XMLParser(data: data)
        x.delegate = p
        x.parse()
        return p.items
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        text = ""
        if name == "item" || name == "entry" { inItem = true; title = ""; link = ""; date = "" }
        if name == "link", inItem, let href = attributes["href"], link.isEmpty || attributes["rel"] == "alternate" { link = href }
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ parser: XMLParser, foundCDATA d: Data) { text += String(data: d, encoding: .utf8) ?? "" }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            switch name {
            case "title": title = t
            case "link": if !t.isEmpty { link = t }
            case "pubDate", "published", "updated", "dc:date": if date.isEmpty { date = t }
            case "item", "entry":
                inItem = false
                if !title.isEmpty {
                    items.append(Headline(title: title, link: link, source: channel.isEmpty ? fallbackSource : channel,
                                          date: FeedParser.date(date)))
                }
            default: break
            }
        } else if name == "title", channel.isEmpty {
            channel = t
        }
        text = ""
    }

    private static let rfc822: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    static func date(_ s: String) -> Date? {
        if s.isEmpty { return nil }
        if let d = rfc822.date(from: s) { return d }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: s)
    }
}

@MainActor
final class NewsWidget: ObservableObject, PackWidget {
    let id = "news"
    let sizes: [WidgetSize] = [.medium, .large, .extraLarge]
    let defaultSize = WidgetSize.large
    let prefs = Prefs(id: "news")
    private var timer: Timer?
    private var paused = false

    @Published var feeds: [String] = []
    @Published var headlines: [Headline] = []
    @Published var failed = false
    @Published var page = 0

    var controls: [HoverControl] {
        [HoverControl(symbol: "arrow.clockwise") { [weak self] in self?.refresh() },
         HoverControl(symbol: "chevron.down") { [weak self] in self?.page += 1 }]
    }

    static let defaultFeeds = ["https://feeds.bbci.co.uk/news/world/rss.xml", "https://hnrss.org/frontpage",
                               "https://www.theverge.com/rss/index.xml"]

    func start(_ host: HostState) {
        feeds = prefs.strings("feeds") ?? Self.defaultFeeds
        refresh()
        timer = everyInterval(1800) { [weak self] in if self?.paused == false { self?.refresh() } }
    }

    func stop() { timer?.invalidate() }
    func setPaused(_ p: Bool) { paused = p }

    func refresh() {
        var collected: [String: [Headline]] = [:]
        var pending = feeds.count
        failed = false
        for f in feeds {
            guard let url = URL(string: f) else { pending -= 1; continue }
            Fetch.data(url) { [weak self] d in
                guard let self else { return }
                if let d { collected[f] = Array(FeedParser.parse(d, source: url.host ?? "News").prefix(15)) }
                pending -= 1
                if pending == 0 {
                    // Newest first, mixing feeds; undated items keep their feed order after dated ones.
                    let all = collected.values.flatMap { $0 }
                    self.headlines = all.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                    self.failed = all.isEmpty
                    self.page = 0
                }
            }
        }
    }

    func open(_ h: Headline) {
        if let u = URL(string: h.link) { NSWorkspace.shared.open(u) }
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { p.y > size.padding + 22 }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "editFeeds":
            guard let t = Ask.text("News Feeds", "RSS or Atom feed addresses, separated by commas or new lines.",
                                   value: feeds.joined(separator: "\n"), multiline: true) else { return }
            let list = t.split(whereSeparator: { $0 == "," || $0.isNewline || $0 == " " }).map(String.init)
                .filter { $0.hasPrefix("http") }
            feeds = list.isEmpty ? Self.defaultFeeds : list
            prefs.set(feeds, "feeds"); refresh()
        case "refresh": refresh()
        case "reset": prefs.set(nil, "feeds"); feeds = Self.defaultFeeds; refresh()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(NewsView(w: self, host: host)) }
}

struct NewsView: View {
    @ObservedObject var w: NewsWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeader(symbol: "newspaper", title: "Headlines", trailing: nil, tint: Color(Palette.orange.0))
                    .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
                    .frame(height: 18)
                if w.headlines.isEmpty {
                    Placeholder(symbol: w.failed ? "wifi.exclamationmark" : "newspaper",
                                text: w.failed ? "Couldn’t load the feeds." : "Loading headlines…")
                } else {
                    let per = host.size == .medium ? 3 : 6
                    let cols = host.size == .extraLarge ? 2 : 1
                    let count = per * cols
                    let start = (w.page * count) % max(1, w.headlines.count)
                    let slice = Array((w.headlines + w.headlines).dropFirst(start).prefix(min(count, w.headlines.count)))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: cols),
                              alignment: .leading, spacing: 5) {
                        ForEach(slice) { item($0, ctx.date) }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(host.size.padding)
        }
    }

    private func item(_ h: Headline, _ now: Date) -> some View {
        Button { w.open(h) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(h.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
                    .lineLimit(host.size == .medium ? 1 : 2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text(h.source).lineLimit(1)
                    if let d = h.date { Text("· " + ClipboardView.ago(d, now)) }
                }
                .font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft)
            }
            .frame(height: host.size == .medium ? 30 : 42, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Currency

@MainActor
final class CurrencyWidget: ObservableObject, PackWidget {
    let id = "currency"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "currency")
    private var timer: Timer?

    @Published var base = "USD"
    @Published var targets: [String] = []
    @Published var amount: Double = 1
    @Published var rates: [String: Double] = [:]
    @Published var updated: Date?
    @Published var failed = false

    static let common = ["USD", "EUR", "GBP", "PKR", "INR", "AED", "SAR", "JPY", "CNY", "CAD", "AUD", "CHF", "TRY", "SGD", "HKD", "KRW", "BRL", "MXN", "ZAR", "NZD", "SEK", "NOK", "EGP", "BDT", "MYR", "THB", "IDR", "QAR", "KWD"]

    var controls: [HoverControl] {
        [HoverControl(symbol: "arrow.left.arrow.right") { [weak self] in self?.swap() },
         HoverControl(symbol: "number") { [weak self] in self?.hub("amount", "") }]
    }

    func start(_ host: HostState) {
        base = prefs.string("base", Locale.current.currency?.identifier ?? "USD")
        targets = prefs.strings("targets") ?? ["USD", "EUR", "GBP", "PKR"].filter { $0 != base }
        amount = prefs.double("amount", 1)
        refresh()
        timer = everyInterval(3600) { [weak self] in self?.refresh() }
    }

    func stop() { timer?.invalidate() }

    func refresh() {
        guard let url = URL(string: "https://open.er-api.com/v6/latest/\(base)") else { return }
        Fetch.json(url) { [weak self] j in
            guard let self else { return }
            if let r = j?["rates"] as? [String: Any] {
                self.rates = r.compactMapValues { ($0 as? NSNumber)?.doubleValue }
                self.updated = (j?["time_last_update_unix"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
                self.failed = false
            } else {
                self.failed = self.rates.isEmpty
            }
        }
    }

    func swap() {
        guard let first = targets.first else { return }
        targets[0] = base
        base = first
        prefs.set(base, "base"); prefs.set(targets, "targets")
        rates = [:]; refresh()
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "base":
            base = value; prefs.set(value, "base")
            targets.removeAll { $0 == value }; prefs.set(targets, "targets")
            rates = [:]; refresh()
        case "editTargets":
            guard let t = Ask.text("Convert To", "Currency codes separated by commas.", value: targets.joined(separator: ", "),
                                   placeholder: "EUR, GBP, PKR") else { return }
            let list = t.uppercased().split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
                .filter { $0.count == 3 && $0 != base }
            if !list.isEmpty { targets = Array(list.prefix(6)); prefs.set(targets, "targets") }
        case "amount":
            guard let t = Ask.text("Amount", "How much \(base) to convert.", value: String(format: "%g", amount)),
                  let v = Double(t.replacingOccurrences(of: ",", with: "")), v > 0 else { return }
            amount = v; prefs.set(v, "amount")
        case "refresh": refresh()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(CurrencyView(w: self, host: host)) }
}

private func flag(_ code: String) -> String {
    let region = code == "EUR" ? "EU" : String(code.prefix(2))
    return region.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
}

struct CurrencyView: View {
    @ObservedObject var w: CurrencyWidget
    @ObservedObject var host: HostState

    private func fmt(_ v: Double, _ code: String) -> String {
        let digits = v >= 1000 ? 0 : v >= 10 ? 2 : v >= 0.1 ? 3 : 5
        return v.formatted(.number.precision(.fractionLength(digits)))
    }

    /// The amount you typed, as you typed it: "1", "250", "12.5" (no padded decimals).
    private var amountText: String { w.amount.formatted(.number.precision(.fractionLength(0...2))) }

    var body: some View {
        Group {
            if w.rates.isEmpty {
                Placeholder(symbol: w.failed ? "wifi.exclamationmark" : "dollarsign.arrow.circlepath",
                            text: w.failed ? "Couldn’t load exchange rates." : "Loading rates…")
            } else if host.size == .small, let t = w.targets.first {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(flag(w.base)) \(amountText) \(w.base)").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkSoft)
                    Spacer()
                    Text(flag(t)).font(.system(size: 22))
                    Text(fmt(w.amount * (w.rates[t] ?? 0), t)).font(rounded(26, .bold)).monospacedDigit()
                        .foregroundStyle(inkStrong).minimumScaleFactor(0.5).lineLimit(1)
                    Text(t).font(.system(size: 12, weight: .bold)).foregroundStyle(inkSoft)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(flag(w.base)).font(.system(size: 15))
                        Text("\(amountText) \(w.base)").font(rounded(14, .bold)).foregroundStyle(inkStrong)
                        Spacer()
                        if let u = w.updated, !host.hovering {
                            Text(u.formatted(date: .omitted, time: .shortened)).font(.system(size: 10, weight: .medium)).foregroundStyle(inkFaint)
                        }
                    }
                    .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
                    .frame(height: 20)
                    let list = Array(w.targets.prefix(host.size == .large ? 6 : 3))
                    ForEach(list, id: \.self) { t in
                        HStack(spacing: 8) {
                            Text(flag(t)).font(.system(size: 16))
                            Text(t).font(.system(size: 12.5, weight: .bold)).foregroundStyle(inkSoft).frame(width: 36, alignment: .leading)
                            Spacer()
                            Text(fmt(w.amount * (w.rates[t] ?? 0), t)).font(rounded(16, .semibold)).monospacedDigit().foregroundStyle(inkStrong)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: host.size == .large ? 38 : 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(host.size.padding)
    }
}

// MARK: - Air Quality & UV

@MainActor
final class AirWidget: ObservableObject, PackWidget {
    let id = "air"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "air")
    private var timer: Timer?

    struct Reading: Equatable {
        var aqi: Double
        var pm25: Double
        var pm10: Double
        var ozone: Double
        var no2: Double
        var uv: Double
        var uvMax: Double
        var hourlyAQI: [Double]
    }

    @Published var place: GeoPlace?
    @Published var reading: Reading?
    @Published var failed = false

    var controls: [HoverControl] {
        [HoverControl(symbol: "mappin.and.ellipse") { [weak self] in self?.choose() }]
    }

    func start(_ host: HostState) {
        place = Places.load(prefs)
        refresh()
        timer = everyInterval(1800) { [weak self] in self?.refresh() }
    }

    func stop() { timer?.invalidate() }

    func choose() { Places.choose(prefs) { [weak self] p in self?.place = p; self?.reading = nil; self?.refresh() } }

    func refresh() {
        guard let p = place,
              let url = URL(string: "https://air-quality-api.open-meteo.com/v1/air-quality?latitude=\(p.lat)&longitude=\(p.lon)" +
                            "&current=us_aqi,pm2_5,pm10,ozone,nitrogen_dioxide,uv_index&hourly=us_aqi,uv_index&forecast_days=1&timezone=auto")
        else { return }
        Fetch.json(url) { [weak self] j in
            guard let self else { return }
            guard let c = j?["current"] as? [String: Any] else { self.failed = self.reading == nil; return }
            func n(_ k: String) -> Double { (c[k] as? NSNumber)?.doubleValue ?? 0 }
            let hourly = j?["hourly"] as? [String: Any]
            let aqiH = (hourly?["us_aqi"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
            let uvH = (hourly?["uv_index"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
            self.reading = Reading(aqi: n("us_aqi"), pm25: n("pm2_5"), pm10: n("pm10"), ozone: n("ozone"),
                                   no2: n("nitrogen_dioxide"), uv: n("uv_index"), uvMax: uvH.max() ?? n("uv_index"), hourlyAQI: aqiH)
            self.failed = false
        }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "chooseCity": choose()
        case "refresh": refresh()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(AirView(w: self, host: host)) }
}

private func aqiLevel(_ a: Double) -> (String, Color) {
    switch a {
    case ..<51: return ("Good", Color(hex: 0x5EE38A))
    case ..<101: return ("Moderate", Color(hex: 0xFFDD55))
    case ..<151: return ("Unhealthy for Some", Color(hex: 0xFFB340))
    case ..<201: return ("Unhealthy", Color(hex: 0xFF5E57))
    case ..<301: return ("Very Unhealthy", Color(hex: 0xC56CF0))
    default: return ("Hazardous", Color(hex: 0x9B2C3A))
    }
}

private func uvLevel(_ u: Double) -> (String, Color) {
    switch u {
    case ..<3: return ("Low", Color(hex: 0x5EE38A))
    case ..<6: return ("Moderate", Color(hex: 0xFFDD55))
    case ..<8: return ("High", Color(hex: 0xFFB340))
    case ..<11: return ("Very High", Color(hex: 0xFF5E57))
    default: return ("Extreme", Color(hex: 0xC56CF0))
    }
}

struct AirView: View {
    @ObservedObject var w: AirWidget
    @ObservedObject var host: HostState

    var body: some View {
        Group {
            if w.place == nil {
                Placeholder(symbol: "mappin.and.ellipse", text: "Choose a city in Settings,\nor with the pin button.")
            } else if let r = w.reading {
                switch host.size {
                case .small: small(r)
                case .medium: medium(r)
                default: large(r)
                }
            } else {
                Placeholder(symbol: w.failed ? "wifi.exclamationmark" : "aqi.medium",
                            text: w.failed ? "Couldn’t load air quality." : "Loading…")
            }
        }
        .padding(host.size.padding)
    }

    private func gauge(_ r: AirWidget.Reading, side: CGFloat) -> some View {
        let (label, color) = aqiLevel(r.aqi)
        return ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: side * 0.09, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * min(1, r.aqi / 300))
                .stroke(AngularGradient(colors: [Color(hex: 0x5EE38A), Color(hex: 0xFFDD55), Color(hex: 0xFF5E57), Color(hex: 0xC56CF0)],
                                        center: .center, startAngle: .degrees(0), endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: side * 0.09, lineCap: .round))
                .rotationEffect(.degrees(135))
            VStack(spacing: 0) {
                Text("\(Int(r.aqi))").font(rounded(side * 0.3, .bold)).foregroundStyle(inkStrong)
                Text(label).font(.system(size: max(9, side * 0.085), weight: .semibold)).foregroundStyle(color)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.horizontal, side * 0.12)
        }
        .frame(width: side, height: side)
    }

    private func small(_ r: AirWidget.Reading) -> some View {
        let uv = uvLevel(r.uv)
        return VStack(spacing: 4) {
            HStack {
                Text(w.place?.name ?? "").font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft).lineLimit(1)
                Spacer()
            }
            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            gauge(r, side: 92)
            HStack(spacing: 4) {
                Image(systemName: "sun.max.fill").font(.system(size: 10)).foregroundStyle(uv.1)
                Text("UV \(Int(r.uv.rounded())) · \(uv.0)").font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
            }
        }
    }

    private func stat(_ name: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(rounded(15, .semibold)).foregroundStyle(inkStrong)
                Text(unit).font(.system(size: 9, weight: .medium)).foregroundStyle(inkSoft)
            }
        }
    }

    private func medium(_ r: AirWidget.Reading) -> some View {
        let uv = uvLevel(r.uv)
        return HStack(spacing: 16) {
            gauge(r, side: 118)
            VStack(alignment: .leading, spacing: 8) {
                Text(w.place?.name ?? "").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
                    .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                HStack(spacing: 14) {
                    stat("PM2.5", "\(Int(r.pm25.rounded()))", "µg/m³")
                    stat("PM10", "\(Int(r.pm10.rounded()))", "µg/m³")
                }
                HStack(spacing: 6) {
                    Image(systemName: "sun.max.fill").foregroundStyle(uv.1)
                    Text("UV \(Int(r.uv.rounded()))").font(rounded(15, .semibold)).foregroundStyle(inkStrong)
                    Text("\(uv.0) · max \(Int(r.uvMax.rounded()))").font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func large(_ r: AirWidget.Reading) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WidgetHeader(symbol: "aqi.medium", title: w.place?.name ?? "Air", trailing: "US AQI", tint: aqiLevel(r.aqi).1)
                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            medium(r).frame(height: 124)
            HStack(spacing: 18) {
                stat("OZONE", "\(Int(r.ozone.rounded()))", "µg/m³")
                stat("NO₂", "\(Int(r.no2.rounded()))", "µg/m³")
            }
            if r.hourlyAQI.count > 2 {
                VStack(alignment: .leading, spacing: 3) {
                    Text("TODAY").font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint)
                    Sparkline(values: r.hourlyAQI, color: aqiLevel(r.aqi).1)
                }
            }
        }
    }
}
