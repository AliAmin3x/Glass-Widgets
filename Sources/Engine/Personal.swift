// The Widget Pack's personal widgets: Water & Mood, Word of the Day / On This Day, Ambient Sounds, Desk Scene.

import AppKit
import AVFoundation
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

private func dayKey(_ d: Date = Date()) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
}

// MARK: - Water & Mood

struct DayLog: Codable, Equatable {
    var water = 0
    var mood: Int?          // 0 (awful) … 4 (great)
}

@MainActor
final class WaterMoodWidget: ObservableObject, PackWidget {
    let id = "watermood"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "watermood")
    weak var host: HostState?

    @Published var log: [String: DayLog] = [:]
    @Published var goal = 8
    @Published var today = dayKey()

    static let moods = ["😣", "😕", "😐", "🙂", "😄"]
    static let moodNames = ["Awful", "Low", "Okay", "Good", "Great"]

    var controls: [HoverControl] {
        [HoverControl(symbol: "minus") { [weak self] in self?.addWater(-1) }]
    }

    var current: DayLog { log[today] ?? DayLog() }

    func start(_ host: HostState) {
        self.host = host
        goal = Int(prefs.string("goal", "8").split(separator: " ").first ?? "") ?? prefs.int("goal", 8)
        if let d = prefs.data("log"), let l = try? JSONDecoder().decode([String: DayLog].self, from: d) { log = l }
    }

    func stop() {}

    private func save() {
        // Keep the last 60 days.
        let cutoff = dayKey(Calendar.current.date(byAdding: .day, value: -60, to: Date())!)
        log = log.filter { $0.key >= cutoff }
        prefs.set(try? JSONEncoder().encode(log), "log")
    }

    func addWater(_ n: Int) {
        today = dayKey()
        var d = current
        d.water = max(0, d.water + n)
        withAnimation(.spring(duration: 0.4)) { log[today] = d }
        save()
        if n > 0, d.water == goal { host?.flash("Goal reached 💧") }
    }

    func setMood(_ m: Int) {
        today = dayKey()
        var d = current
        d.mood = d.mood == m ? nil : m
        withAnimation(.easeInOut(duration: 0.25)) { log[today] = d }
        save()
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { p.y > size.padding + 18 }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "goal": goal = Int(value.split(separator: " ").first ?? "") ?? 8; prefs.set(value, "goal")
        case "add": addWater(1)
        case "undo": addWater(-1)
        case "resetToday": log[dayKey()] = nil; save()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(WaterMoodView(w: self, host: host)) }
}

struct WaterMoodView: View {
    @ObservedObject var w: WaterMoodWidget
    @ObservedObject var host: HostState
    private let water = Color(hex: 0x64D2FF)

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let _ = ctx.date
            Group {
                switch host.size {
                case .small: small
                case .medium: HStack(spacing: 14) { waterPanel; Divider().overlay(Color.white.opacity(0.1)); moodPanel }
                default:
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) { waterPanel; Divider().overlay(Color.white.opacity(0.1)); moodPanel }
                            .frame(height: 130)
                        week
                    }
                }
            }
            .padding(host.size.padding)
            .onAppear { w.today = dayKey() }
        }
    }

    private var glass: some View {
        let f = min(1, Double(w.current.water) / Double(max(1, w.goal)))
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [water.opacity(0.9), Color(hex: 0x3A8BFF)], startPoint: .top, endPoint: .bottom))
                .frame(height: nil)
                .scaleEffect(x: 1, y: max(0.02, f), anchor: .bottom)
            RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1)
        }
    }

    private var small: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "drop.fill").font(.system(size: 11)).foregroundStyle(water)
                Text("Water").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
                Spacer()
            }
            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            HStack(spacing: 10) {
                glass.frame(width: 36)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(w.current.water)").font(rounded(32, .bold)).foregroundStyle(inkStrong).contentTransition(.numericText())
                    Text("of \(w.goal) glasses").font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft)
                }
                Spacer(minLength: 0)
            }
            addButton
        }
    }

    private var addButton: some View {
        Button { w.addWater(1) } label: {
            Label("Glass", systemImage: "plus").font(.system(size: 12, weight: .bold)).foregroundStyle(inkStrong)
                .frame(maxWidth: .infinity).frame(height: 26)
                .background(Capsule().fill(water.opacity(0.25)))
        }
        .buttonStyle(LauncherButtonStyle())
    }

    private var waterPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "drop.fill").font(.system(size: 11)).foregroundStyle(water)
                Text("Water").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
            }
            HStack(alignment: .bottom, spacing: 8) {
                glass.frame(width: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(w.current.water)/\(w.goal)").font(rounded(24, .bold)).foregroundStyle(inkStrong).contentTransition(.numericText())
                    Text("glasses").font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft)
                }
            }
            .frame(maxHeight: .infinity)
            addButton
        }
        .frame(maxWidth: .infinity)
    }

    private var moodPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "face.smiling").font(.system(size: 11)).foregroundStyle(Color(Palette.orange.0))
                Text("Mood").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong)
                Spacer()
            }
            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            Spacer(minLength: 0)
            Text(w.current.mood.map { WaterMoodWidget.moodNames[$0] } ?? "How are you?")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(inkSoft)
            HStack(spacing: 2) {
                ForEach(0..<5) { m in
                    Button { w.setMood(m) } label: {
                        Text(WaterMoodWidget.moods[m]).font(.system(size: 20))
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .background(Circle().fill(Color.white.opacity(w.current.mood == m ? 0.18 : 0)))
                            .opacity(w.current.mood == nil || w.current.mood == m ? 1 : 0.4)
                    }
                    .buttonStyle(LauncherButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var week: some View {
        let cal = Calendar.current
        let days = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: Date()) }
        return VStack(alignment: .leading, spacing: 6) {
            Text("THIS WEEK").font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(days, id: \.self) { d in
                    let l = w.log[dayKey(d)] ?? DayLog()
                    VStack(spacing: 4) {
                        Text(l.mood.map { WaterMoodWidget.moods[$0] } ?? "·").font(.system(size: 14)).foregroundStyle(inkFaint)
                        GeometryReader { g in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 4).fill(l.water >= w.goal ? water : water.opacity(0.45))
                                    .frame(height: max(3, g.size.height * min(1, CGFloat(l.water) / CGFloat(max(1, w.goal)))))
                            }
                        }
                        Text(d.formatted(.dateTime.weekday(.narrow))).font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(cal.isDateInToday(d) ? inkStrong : inkFaint)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

// MARK: - Word of the Day / On This Day

@MainActor
final class DailyWidget: ObservableObject, PackWidget {
    struct Event: Equatable { let year: Int; let text: String; let link: String? }

    let id = "daily"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "daily")
    private var timer: Timer?

    @Published var mode = "Word of the Day"
    @Published var events: [Event] = []
    @Published var day = dayKey()
    @Published var shuffle = 0
    @Published var failed = false

    var controls: [HoverControl] {
        [HoverControl(symbol: mode == "Word of the Day" ? "clock.arrow.circlepath" : "character.book.closed") { [weak self] in
            guard let self else { return }
            self.hub("mode", self.mode == "Word of the Day" ? "On This Day" : "Word of the Day")
        }]
    }

    /// A word, how it's said, what kind of word it is, what it means and an example. Written for this app.
    static let words: [(String, String, String, String, String)] = [
        ("Serendipity", "ser·en·dip·i·ty", "noun", "Finding something good without looking for it.", "Meeting her at the station was pure serendipity."),
        ("Ephemeral", "e·phem·er·al", "adjective", "Lasting for a very short time.", "The ephemeral glow of the sunset faded in minutes."),
        ("Mellifluous", "mel·lif·lu·ous", "adjective", "Sweet and smooth to listen to.", "Her mellifluous voice filled the hall."),
        ("Sonder", "son·der", "noun", "The sudden sense that every passer-by has a life as full as your own.", "Sonder hit him in the crowded train."),
        ("Petrichor", "pet·ri·chor", "noun", "The earthy smell after rain falls on dry ground.", "We stepped outside into the petrichor."),
        ("Halcyon", "hal·cy·on", "adjective", "Calm, peaceful and happy, often about the past.", "Those halcyon summers by the lake."),
        ("Ineffable", "in·ef·fa·ble", "adjective", "Too great or extreme to be put into words.", "The view from the summit was ineffable."),
        ("Luminous", "lu·mi·nous", "adjective", "Giving off light; bright or shining.", "A luminous moon rose over the hills."),
        ("Resilient", "re·sil·ient", "adjective", "Able to recover quickly from difficulty.", "Kids are remarkably resilient."),
        ("Quintessential", "quin·tes·sen·tial", "adjective", "The most perfect example of something.", "It was the quintessential rainy Sunday."),
        ("Ubiquitous", "u·biq·ui·tous", "adjective", "Present, or seeming to be, everywhere.", "Phones have become ubiquitous."),
        ("Eloquent", "el·o·quent", "adjective", "Fluent and persuasive in speaking or writing.", "She gave an eloquent toast."),
        ("Wanderlust", "wan·der·lust", "noun", "A strong wish to travel and explore.", "Every spring his wanderlust returned."),
        ("Equanimity", "e·qua·nim·i·ty", "noun", "Calmness, especially in a hard situation.", "He took the news with equanimity."),
        ("Nostalgia", "nos·tal·gia", "noun", "A wistful longing for the past.", "The old song brought a wave of nostalgia."),
        ("Ethereal", "e·the·re·al", "adjective", "Extremely delicate and light; seeming too perfect for this world.", "The fog gave the forest an ethereal look."),
        ("Candor", "can·dor", "noun", "Being open and honest.", "I appreciated his candor."),
        ("Tenacious", "te·na·cious", "adjective", "Holding firmly to something; persistent.", "A tenacious climber, she never gave up."),
        ("Lucid", "lu·cid", "adjective", "Clear and easy to understand.", "A lucid explanation of a hard idea."),
        ("Benevolent", "be·nev·o·lent", "adjective", "Kind and meaning well.", "A benevolent neighbour fed the cats."),
        ("Cogent", "co·gent", "adjective", "Clear, logical and convincing.", "She made a cogent case for the plan."),
        ("Diligent", "dil·i·gent", "adjective", "Showing care and effort in work.", "A diligent student who never missed a class."),
        ("Ebullient", "e·bul·lient", "adjective", "Cheerful and full of energy.", "The ebullient host greeted everyone."),
        ("Fortitude", "for·ti·tude", "noun", "Courage in pain or adversity.", "She faced the surgery with fortitude."),
        ("Gregarious", "gre·gar·i·ous", "adjective", "Fond of company; sociable.", "Our gregarious dog loves visitors."),
        ("Hiraeth", "hi·raeth", "noun", "A homesickness for a home you can’t return to.", "Old photos filled him with hiraeth."),
        ("Idyllic", "i·dyl·lic", "adjective", "Extremely happy, peaceful or picturesque.", "An idyllic village in the valley."),
        ("Jubilant", "ju·bi·lant", "adjective", "Feeling or showing great joy.", "Jubilant fans poured onto the field."),
        ("Kaleidoscope", "ka·lei·do·scope", "noun", "A constantly changing pattern or sequence.", "A kaleidoscope of autumn colours."),
        ("Labyrinth", "lab·y·rinth", "noun", "A complicated network of paths; a maze.", "The old town is a labyrinth of alleys."),
        ("Meticulous", "me·tic·u·lous", "adjective", "Showing great attention to detail.", "Meticulous notes made the exam easy."),
        ("Nebulous", "neb·u·lous", "adjective", "Unclear, vague or ill-defined.", "The plan was still nebulous."),
        ("Opulent", "op·u·lent", "adjective", "Rich and luxurious.", "An opulent hotel lobby."),
        ("Panacea", "pan·a·ce·a", "noun", "A solution for all problems.", "Technology is no panacea."),
        ("Quixotic", "quix·ot·ic", "adjective", "Idealistic in an unrealistic way.", "A quixotic quest to read every book."),
        ("Reverie", "rev·er·ie", "noun", "A state of pleasant daydreaming.", "The bell broke her reverie."),
        ("Solace", "sol·ace", "noun", "Comfort in a time of sadness.", "She found solace in music."),
        ("Tranquil", "tran·quil", "adjective", "Free from disturbance; calm.", "A tranquil morning by the sea."),
        ("Umbra", "um·bra", "noun", "The darkest part of a shadow.", "The moon slid into Earth’s umbra."),
        ("Verdant", "ver·dant", "adjective", "Green with grass or rich plant life.", "Verdant hills after the monsoon."),
        ("Whimsical", "whim·si·cal", "adjective", "Playfully quaint or fanciful.", "A whimsical little café."),
        ("Zenith", "ze·nith", "noun", "The highest point; the peak.", "The sun reached its zenith at noon."),
        ("Alacrity", "a·lac·ri·ty", "noun", "Brisk and cheerful readiness.", "He accepted the offer with alacrity."),
        ("Bucolic", "bu·col·ic", "adjective", "Relating to pleasant country life.", "A bucolic scene of grazing sheep."),
        ("Clandestine", "clan·des·tine", "adjective", "Kept secret or done secretly.", "A clandestine meeting at midnight."),
        ("Demure", "de·mure", "adjective", "Reserved, modest and shy.", "A demure smile."),
        ("Effervescent", "ef·fer·ves·cent", "adjective", "Bubbly; vivacious and enthusiastic.", "Her effervescent laugh."),
        ("Felicity", "fe·lic·i·ty", "noun", "Intense happiness; or a fitting way of expressing something.", "He wrote with great felicity."),
        ("Gossamer", "gos·sa·mer", "noun", "Something very light, thin and delicate.", "Wings as fine as gossamer."),
        ("Incandescent", "in·can·des·cent", "adjective", "Glowing with heat; or full of strong emotion.", "An incandescent performance."),
        ("Juxtapose", "jux·ta·pose", "verb", "To place side by side for contrast.", "The film juxtaposes city and desert."),
        ("Liminal", "lim·i·nal", "adjective", "At a boundary or threshold between two states.", "Airports feel like liminal spaces."),
        ("Magnanimous", "mag·nan·i·mous", "adjective", "Generous or forgiving, especially to a rival.", "She was magnanimous in victory."),
        ("Nonchalant", "non·cha·lant", "adjective", "Calm and relaxed; seemingly unconcerned.", "A nonchalant shrug."),
        ("Pensive", "pen·sive", "adjective", "Engaged in deep or serious thought.", "A pensive look out the window."),
        ("Rhapsody", "rhap·so·dy", "noun", "An effusively enthusiastic expression of feeling.", "A rhapsody about her trip to Japan."),
        ("Sanguine", "san·guine", "adjective", "Optimistic, especially in a difficult situation.", "He remained sanguine about the result."),
        ("Talisman", "tal·is·man", "noun", "An object thought to bring good luck.", "The old coin was his talisman."),
        ("Vivacious", "vi·va·cious", "adjective", "Attractively lively and animated.", "A vivacious storyteller."),
        ("Zeal", "zeal", "noun", "Great energy or enthusiasm for a cause.", "She tackled the project with zeal."),
    ]

    var word: (String, String, String, String, String) {
        let cal = Calendar.current
        let n = (cal.ordinality(of: .day, in: .year, for: Date()) ?? 1) + cal.component(.year, from: Date()) * 7 + shuffle
        return Self.words[((n % Self.words.count) + Self.words.count) % Self.words.count]
    }

    func start(_ host: HostState) {
        mode = prefs.string("mode", "Word of the Day")
        fetchEvents()
        timer = everyInterval(1800) { [weak self] in
            guard let self else { return }
            if self.day != dayKey() { self.day = dayKey(); self.shuffle = 0; self.fetchEvents() }
        }
    }

    func stop() { timer?.invalidate() }

    func fetchEvents() {
        let c = Calendar.current.dateComponents([.month, .day], from: Date())
        guard let url = URL(string: String(format: "https://en.wikipedia.org/api/rest_v1/feed/onthisday/selected/%02d/%02d", c.month!, c.day!)) else { return }
        Fetch.json(url) { [weak self] j in
            guard let self else { return }
            let list = (j?["selected"] as? [[String: Any]]) ?? []
            self.events = list.compactMap { e in
                guard let text = e["text"] as? String, let year = e["year"] as? Int else { return nil }
                let link = ((e["pages"] as? [[String: Any]])?.first?["content_urls"] as? [String: Any])
                    .flatMap { ($0["desktop"] as? [String: Any])?["page"] as? String }
                return Event(year: year, text: text, link: link)
            }
            .sorted { $0.year > $1.year }
            self.failed = self.events.isEmpty
        }
    }

    func doubleClick() {
        if mode == "On This Day" {
            let e = events.isEmpty ? nil : events[shuffle % events.count]
            if let l = e?.link, let u = URL(string: l) { NSWorkspace.shared.open(u) }
        } else if let u = URL(string: "dict://\(word.0.lowercased())") {
            NSWorkspace.shared.open(u)
        }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "mode": withAnimation(.easeInOut(duration: 0.35)) { mode = value }; prefs.set(value, "mode")
        case "another": withAnimation(.easeInOut(duration: 0.35)) { shuffle += 1 }
        case "open": doubleClick()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(DailyView(w: self, host: host)) }
}

struct DailyView: View {
    @ObservedObject var w: DailyWidget
    @ObservedObject var host: HostState

    var body: some View {
        Group {
            if w.mode == "On This Day" { onThisDay } else { wordView }
        }
        .padding(host.size.padding)
        .id(w.mode + "\(w.shuffle)")
        .transition(.opacity)
    }

    private var wordView: some View {
        let x = w.word
        return VStack(alignment: .leading, spacing: host.size == .small ? 2 : 4) {
            HStack {
                Text("WORD OF THE DAY").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color(Palette.purple.0))
                Spacer()
            }
            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            Spacer(minLength: 0)
            Text(x.0).font(.system(size: host.size == .small ? 22 : 28, weight: .bold, design: .serif)).foregroundStyle(inkStrong)
                .minimumScaleFactor(0.5).lineLimit(1)
            Text("\(x.1) · \(x.2)").font(.system(size: 11, weight: .medium, design: .serif)).italic().foregroundStyle(inkSoft).lineLimit(1)
            Text(x.3).font(.system(size: host.size == .small ? 11 : 12.5, weight: .medium)).foregroundStyle(inkStrong.opacity(0.85))
                .lineLimit(host.size == .small ? 3 : 2).padding(.top, 2)
            if host.size == .large {
                Text("“\(x.4)”").font(.system(size: 13, weight: .regular, design: .serif)).italic().foregroundStyle(inkSoft).padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
    }

    private var onThisDay: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ON THIS DAY").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color(Palette.orange.0))
                Text(Date().formatted(.dateTime.month(.wide).day())).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(inkSoft)
                Spacer()
            }
            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            if w.events.isEmpty {
                Spacer()
                Text(w.failed ? "Couldn’t load today’s history." : "Loading…").font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                let n = host.size == .large ? 4 : 1
                let start = w.shuffle % w.events.count
                let shown = Array((w.events + w.events).dropFirst(start).prefix(min(n, w.events.count)))
                ForEach(Array(shown.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 8) {
                        Text(String(e.year)).font(rounded(host.size == .small ? 18 : 20, .bold)).foregroundStyle(Color(Palette.orange.0))
                            .frame(minWidth: 44, alignment: .leading)
                        Text(e.text).font(.system(size: host.size == .small ? 11 : 12, weight: .medium)).foregroundStyle(inkStrong)
                            .lineLimit(host.size == .large ? 3 : host.size == .small ? 5 : 4)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Ambient Sounds

/// Noise made on the fly, so there are no sound files: white, pink and brown noise, plus rain,
/// ocean waves and a crackling fire shaped out of them. Runs only while playing.
final class NoiseSynth: @unchecked Sendable {
    enum Kind: String, CaseIterable { case rain = "Rain", ocean = "Ocean", fire = "Fire", brown = "Brown Noise", pink = "Pink Noise", white = "White Noise" }

    var kind = Kind.rain
    private var rng: UInt64 = 0x9E3779B97F4A7C15
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
    private var brown = 0.0
    private var lp = 0.0, lp2 = 0.0
    private var t = 0.0
    private var drop = 0.0, dropDecay = 0.0, dropTone = 0.0, dropPhase = 0.0
    private var crackle = 0.0
    private let rate: Double

    init(rate: Double) { self.rate = rate }

    @inline(__always) private func white() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng % 2_000_001) / 1_000_000 - 1
    }

    @inline(__always) private func pink(_ w: Double) -> Double {
        b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759
        b2 = 0.96900 * b2 + w * 0.1538520; b3 = 0.86650 * b3 + w * 0.3104856
        b4 = 0.55000 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.0168980
        let p = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
        b6 = w * 0.115926
        return p * 0.11
    }

    @inline(__always) private func brownStep(_ w: Double) -> Double {
        brown = (brown + 0.02 * w) / 1.02
        return brown * 3.5
    }

    func next() -> Float {
        let w = white()
        t += 1 / rate
        var s: Double
        switch kind {
        case .white: s = w * 0.25
        case .pink: s = pink(w)
        case .brown: s = brownStep(w)
        case .rain:
            // A soft hiss of pink noise, plus small "drops": short decaying pings at random moments.
            lp += 0.35 * (pink(w) - lp)
            s = lp * 0.9
            if white() > 0.99935 { drop = 0.08 + 0.12 * abs(white()); dropDecay = 0.9985; dropTone = 2000 + 2500 * abs(white()) }
            if drop > 0.0005 {
                dropPhase += dropTone / rate
                s += drop * sin(dropPhase * 2 * .pi) * w
                drop *= dropDecay
            }
        case .ocean:
            // Brown noise swelling and falling like waves, about every 9 seconds.
            let swell = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(t * 2 * .pi / 9.0), 2)
            lp2 += (0.04 + 0.2 * swell) * (pink(w) - lp2)
            s = (brownStep(w) * 0.7 + lp2 * 1.2) * swell
        case .fire:
            // A low rumble with sharp crackles.
            s = brownStep(w) * 0.6
            if white() > 0.9993 { crackle = 0.5 * abs(white()) }
            if crackle > 0.001 { s += crackle * w; crackle *= 0.985 }
        }
        return Float(max(-1, min(1, s)))
    }
}

@MainActor
final class SoundsWidget: ObservableObject, PackWidget {
    let id = "sounds"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "sounds")
    private var engine: AVAudioEngine?
    private var synth: NoiseSynth?
    private var sleepTimer: Timer?

    @Published var playing = false
    @Published var kind = NoiseSynth.Kind.rain
    @Published var volume: Double = 0.5
    @Published var sleepAt: Date?

    var controls: [HoverControl] {
        [HoverControl(symbol: "speaker.wave.1") { [weak self] in self?.nudge(-0.1) },
         HoverControl(symbol: "speaker.wave.3") { [weak self] in self?.nudge(0.1) }]
    }

    func start(_ host: HostState) {
        kind = NoiseSynth.Kind(rawValue: prefs.string("kind", "Rain")) ?? .rain
        volume = (Double(prefs.string("volume", "50%").replacingOccurrences(of: "%", with: "")) ?? 50) / 100
    }

    func stop() { setPlaying(false) }

    func setPlaying(_ on: Bool) {
        if on, engine == nil {
            let e = AVAudioEngine()
            let format = e.outputNode.inputFormat(forBus: 0)
            let rate = format.sampleRate > 0 ? format.sampleRate : 48000
            let s = NoiseSynth(rate: rate)
            s.kind = kind
            let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let node = Self.sourceNode(s, format: mono)
            e.attach(node)
            e.connect(node, to: e.mainMixerNode, format: mono)
            e.mainMixerNode.outputVolume = Float(volume)
            do { try e.start() } catch { return }
            engine = e; synth = s
        } else if !on, let e = engine {
            e.stop()
            engine = nil; synth = nil
            sleepTimer?.invalidate(); sleepAt = nil
        }
        playing = engine != nil
    }

    /// Built outside the main actor: the render block runs on the real-time audio thread.
    nonisolated private static func sourceNode(_ s: NoiseSynth, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, list -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for f in 0..<Int(frames) {
                let v = s.next()
                for b in buffers { b.mData?.assumingMemoryBound(to: Float.self)[f] = v }
            }
            return noErr
        }
    }

    func choose(_ k: NoiseSynth.Kind) {
        kind = k
        synth?.kind = k
        prefs.set(k.rawValue, "kind")
        if !playing { setPlaying(true) }
    }

    func nudge(_ d: Double) {
        volume = min(1, max(0.02, volume + d))
        engine?.mainMixerNode.outputVolume = Float(volume)
        prefs.set("\(Int((volume * 100).rounded()))%", "volume")
    }

    func setSleep(_ minutes: Int) {
        sleepTimer?.invalidate()
        guard minutes > 0 else { sleepAt = nil; return }
        if !playing { setPlaying(true) }
        sleepAt = Date().addingTimeInterval(Double(minutes) * 60)
        let t = Timer(timeInterval: Double(minutes) * 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.setPlaying(false) }
        }
        RunLoop.main.add(t, forMode: .common)
        sleepTimer = t
    }

    func doubleClick() { setPlaying(!playing) }
    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { true }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "kind": if let k = NoiseSynth.Kind(rawValue: value) { choose(k) }
        case "playPause": setPlaying(!playing)
        case "sleep": setSleep(Int(value.split(separator: " ").first ?? "") ?? 0)
        case "volume": volume = (Double(value.replacingOccurrences(of: "%", with: "")) ?? 50) / 100; nudge(0)
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(SoundsView(w: self, host: host)) }
}

private func soundSymbol(_ k: NoiseSynth.Kind) -> String {
    switch k {
    case .rain: return "cloud.rain.fill"
    case .ocean: return "water.waves"
    case .fire: return "flame.fill"
    case .brown: return "waveform.path"
    case .pink: return "waveform"
    case .white: return "aqi.low"
    }
}

private func soundTint(_ k: NoiseSynth.Kind) -> Color {
    switch k {
    case .rain: return Color(hex: 0x64D2FF)
    case .ocean: return Color(hex: 0x4FA8FF)
    case .fire: return Color(hex: 0xFFB340)
    case .brown: return Color(hex: 0xC69C6D)
    case .pink: return Color(hex: 0xFF8FC7)
    case .white: return Color(hex: 0xD6DCE4)
    }
}

struct SoundsView: View {
    @ObservedObject var w: SoundsWidget
    @ObservedObject var host: HostState

    var body: some View {
        Group {
            if host.size == .small { small } else { grid }
        }
        .padding(host.size.padding)
    }

    private var playButton: some View {
        Button { w.setPlaying(!w.playing) } label: {
            Image(systemName: w.playing ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .bold)).foregroundStyle(inkStrong)
                .frame(width: 38, height: 38)
                .background(Circle().fill(soundTint(w.kind).opacity(w.playing ? 0.45 : 0.18)))
        }
        .buttonStyle(LauncherButtonStyle())
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sounds").font(.system(size: 12, weight: .semibold)).foregroundStyle(inkSoft)
                .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
            Spacer(minLength: 0)
            Menu {
                ForEach(NoiseSynth.Kind.allCases, id: \.self) { k in Button(k.rawValue) { w.choose(k) } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: soundSymbol(w.kind)).font(.system(size: 22)).foregroundStyle(soundTint(w.kind))
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: w.playing && w.kind == .rain)
                        .symbolEffect(.pulse, options: .repeating, isActive: w.playing && w.kind != .rain)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(inkFaint)
                }
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize()
            Text(w.kind.rawValue).font(.system(size: 14, weight: .bold)).foregroundStyle(inkStrong)
            HStack {
                volumeBar
                playButton
            }
        }
    }

    private var volumeBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(w.sleepAt.map { "Stops " + $0.formatted(date: .omitted, time: .shortened) } ?? "Volume \(Int(w.volume * 100))%")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(soundTint(w.kind)).frame(width: max(4, g.size.width * w.volume))
                }
            }
            .frame(height: 4)
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(symbol: "headphones", title: "Ambient Sounds", trailing: nil, tint: soundTint(w.kind))
                .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
            let cols = host.size == .large ? 3 : 6
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
                ForEach(NoiseSynth.Kind.allCases, id: \.self) { k in
                    let on = w.playing && w.kind == k
                    Button { if on { w.setPlaying(false) } else { w.choose(k) } } label: {
                        VStack(spacing: 4) {
                            Image(systemName: soundSymbol(k)).font(.system(size: host.size == .large ? 22 : 17))
                                .foregroundStyle(on ? Color.white : soundTint(k))
                                .symbolEffect(.pulse, options: .repeating, isActive: on)
                            if host.size == .large {
                                Text(k.rawValue).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(on ? inkStrong : inkSoft).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: host.size == .large ? 70 : 44)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(on ? soundTint(k).opacity(0.4) : Color.white.opacity(0.06)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(LauncherButtonStyle())
                    .help(k.rawValue)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                volumeBar
                if host.size == .large {
                    Menu {
                        ForEach([0, 15, 30, 60, 90], id: \.self) { m in Button(m == 0 ? "No Timer" : "\(m) minutes") { w.setSleep(m) } }
                    } label: {
                        Image(systemName: w.sleepAt == nil ? "moon.zzz" : "moon.zzz.fill").font(.system(size: 14)).foregroundStyle(inkSoft)
                    }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                }
                playButton
            }
        }
    }
}

// MARK: - Desk Scene

/// A small living landscape: the sky follows the time of day, the sun and moon cross it, clouds
/// drift, it rains or snows when it does outside, and a cat keeps you company (asleep at night).
@MainActor
final class SceneWidget: ObservableObject, PackWidget {
    let id = "scene"
    let sizes: [WidgetSize] = [.small, .medium, .large, .extraLarge]
    let defaultSize = WidgetSize.medium
    let ownsBackground = true
    let prefs = Prefs(id: "scene")
    private var timer: Timer?

    enum Weather: String { case clear, cloudy, rain, snow, storm, fog }

    @Published var place: GeoPlace?
    @Published var weather = Weather.clear
    @Published var temperature: Double?
    @Published var paused = false
    @Published var showCat = true

    var controls: [HoverControl] {
        [HoverControl(symbol: showCat ? "cat.fill" : "cat") { [weak self] in self?.hub("cat", self?.showCat == true ? "0" : "1") }]
    }

    func start(_ host: HostState) {
        place = Places.load(prefs)
        showCat = prefs.bool("cat", true)
        refresh()
        timer = everyInterval(1800) { [weak self] in self?.refresh() }
    }

    func stop() { timer?.invalidate() }
    func setPaused(_ p: Bool) { paused = p }

    func refresh() {
        guard let p = place,
              let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(p.lat)&longitude=\(p.lon)&current=weather_code,temperature_2m")
        else { return }
        Fetch.json(url) { [weak self] j in
            guard let self, let c = j?["current"] as? [String: Any] else { return }
            let code = (c["weather_code"] as? NSNumber)?.intValue ?? 0
            self.temperature = (c["temperature_2m"] as? NSNumber)?.doubleValue
            switch code {
            case 0, 1: self.weather = .clear
            case 2, 3: self.weather = .cloudy
            case 45, 48: self.weather = .fog
            case 51...67, 80...82: self.weather = .rain
            case 71...77, 85, 86: self.weather = .snow
            case 95...99: self.weather = .storm
            default: self.weather = .cloudy
            }
        }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "chooseCity": Places.choose(prefs) { [weak self] p in self?.place = p; self?.refresh() }
        case "cat": showCat = value == "1"; prefs.set(showCat, "cat")
        case "weather": if let wx = Weather(rawValue: value.lowercased()) { weather = wx }
        case "refresh": refresh()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(SceneView(w: self, host: host)) }
}

struct SceneView: View {
    @ObservedObject var w: SceneWidget
    @ObservedObject var host: HostState

    var body: some View {
        // 12 frames a second is plenty for drifting clouds and falling rain; it stops when hidden.
        TimelineView(.animation(minimumInterval: 1 / 12, paused: w.paused || host.paused)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let cal = Calendar.current
            let hour = Double(cal.component(.hour, from: ctx.date)) + Double(cal.component(.minute, from: ctx.date)) / 60
            Canvas { g, size in draw(&g, size, t: t, hour: hour) }
                .overlay(alignment: .bottomLeading) { caption(ctx.date) }
        }
    }

    private func caption(_ now: Date) -> some View {
        HStack(spacing: 5) {
            Text(now.formatted(date: .omitted, time: .shortened)).font(rounded(host.size == .small ? 14 : 16, .bold))
            if let t = w.temperature { Text("\(Int(t.rounded()))°").font(rounded(host.size == .small ? 12 : 13, .semibold)).opacity(0.8) }
            if host.size != .small, let p = w.place { Text(p.name).font(.system(size: 11, weight: .medium)).opacity(0.7).lineLimit(1) }
        }
        .foregroundStyle(.white.opacity(0.9))
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .padding(host.size.padding * 0.8)
    }

    /// Sky colours (top, bottom) for the hour, blended between key moments of the day.
    private func sky(_ h: Double) -> (Color, Color) {
        let keys: [(Double, UInt32, UInt32)] = [
            (0, 0x0B1026, 0x1B2346), (5, 0x141A3A, 0x3A2F5C), (6.5, 0x5B6FB5, 0xF4A582), (8, 0x5FA8E8, 0xBFE0F7),
            (12, 0x3B8FE0, 0xA9D6F5), (16.5, 0x4A8CD6, 0xC7DDF0), (18.5, 0x5A4C9A, 0xF59E6B), (20, 0x1E2152, 0x4B3A6E), (24, 0x0B1026, 0x1B2346),
        ]
        var i = 0
        while i < keys.count - 2 && h >= keys[i + 1].0 { i += 1 }
        let a = keys[i], b = keys[i + 1]
        let f = (h - a.0) / max(0.01, b.0 - a.0)
        func mix(_ x: UInt32, _ y: UInt32) -> Color {
            func c(_ v: UInt32, _ s: Int) -> Double { Double((v >> s) & 0xFF) / 255 }
            return Color(red: c(x, 16) + (c(y, 16) - c(x, 16)) * f, green: c(x, 8) + (c(y, 8) - c(x, 8)) * f,
                         blue: c(x, 0) + (c(y, 0) - c(x, 0)) * f)
        }
        return (mix(a.1, b.1), mix(a.2, b.2))
    }

    private func draw(_ g: inout GraphicsContext, _ s: CGSize, t: Double, hour: Double) {
        let night = hour < 5.5 || hour > 19.5
        let gloomy = [.rain, .storm, .fog, .snow].contains(w.weather)
        var (top, bottom) = sky(hour)
        if gloomy { top = top.opacity(0.75); bottom = bottom.opacity(0.75) }
        g.fill(Path(CGRect(origin: .zero, size: s)), with: .linearGradient(Gradient(colors: [top, bottom]),
                                                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: s.height)))
        if gloomy { g.fill(Path(CGRect(origin: .zero, size: s)), with: .color(Color(white: 0.4).opacity(0.25))) }

        // Stars
        if night && !gloomy {
            for i in 0..<40 {
                let x = Double((i * 7919) % 1000) / 1000 * s.width
                let y = Double((i * 104_729) % 1000) / 1000 * s.height * 0.6
                let tw = 0.5 + 0.5 * sin(t * 1.3 + Double(i))
                g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.35 + 0.5 * tw)))
            }
        }

        // Sun (6–19h) or moon, on an arc.
        let isDay = hour >= 6 && hour <= 19
        let p = isDay ? (hour - 6) / 13 : ((hour < 6 ? hour + 24 : hour) - 19) / 11
        let cx = s.width * (0.08 + 0.84 * p)
        let cy = s.height * (0.62 - 0.5 * sin(p * .pi))
        let r = min(s.width, s.height) * 0.09
        if isDay {
            g.fill(Path(ellipseIn: CGRect(x: cx - r * 2.2, y: cy - r * 2.2, width: r * 4.4, height: r * 4.4)),
                   with: .radialGradient(Gradient(colors: [Color(hex: 0xFFE7A0).opacity(gloomy ? 0.15 : 0.5), .clear]),
                                         center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: r * 2.2))
            g.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(Color(hex: 0xFFE08A).opacity(gloomy ? 0.5 : 1)))
        } else {
            g.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)), with: .color(Color(hex: 0xF2F0E6).opacity(gloomy ? 0.4 : 0.95)))
            g.fill(Path(ellipseIn: CGRect(x: cx - r * 0.55, y: cy - r * 1.1, width: 2 * r, height: 2 * r)), with: .color(top))
        }

        // Clouds
        let cloudCount = w.weather == .clear ? 2 : gloomy ? 6 : 4
        for i in 0..<cloudCount {
            let speed = 6.0 + Double(i) * 2.5
            let span = s.width + 160
            let x = (t * speed + Double(i) * 211).truncatingRemainder(dividingBy: span) - 80
            let y = s.height * (0.12 + 0.08 * Double(i % 3))
            let k = 0.7 + 0.15 * Double(i % 3)
            let col = (gloomy ? Color(white: 0.62) : .white).opacity(night ? 0.18 : 0.75)
            for (dx, dy, rr) in [(0.0, 0.0, 16.0), (18, -8, 20), (40, 0, 15), (22, 5, 17)] {
                g.fill(Path(ellipseIn: CGRect(x: x + dx * k - rr * k, y: y + dy * k - rr * k, width: 2 * rr * k, height: 2 * rr * k)), with: .color(col))
            }
        }

        // Hills: three layers.
        let hillColors: [Color] = night ? [Color(hex: 0x1B2A3A), Color(hex: 0x14202E), Color(hex: 0x0D1620)]
            : [Color(hex: 0x6FAF7A), Color(hex: 0x4E9563), Color(hex: 0x37774B)]
        for (li, c) in hillColors.enumerated() {
            var path = Path()
            let base = s.height * (0.68 + 0.1 * Double(li))
            path.move(to: CGPoint(x: 0, y: s.height))
            for xi in stride(from: 0.0, through: s.width, by: 4) {
                let y = base - sin(xi / s.width * .pi * (1.6 + Double(li) * 0.7) + Double(li) * 1.7) * s.height * 0.07
                path.addLine(to: CGPoint(x: xi, y: y))
            }
            path.addLine(to: CGPoint(x: s.width, y: s.height))
            g.fill(path, with: .color(gloomy ? c.opacity(0.85) : c))
        }

        // A little house with a lit window after dark.
        let hx = s.width * 0.72, hy = s.height * 0.83
        let hw = min(s.width, s.height) * 0.16
        g.fill(Path(CGRect(x: hx, y: hy - hw * 0.7, width: hw, height: hw * 0.7)), with: .color(night ? Color(hex: 0x2A2F3A) : Color(hex: 0xE8D8C3)))
        var roof = Path()
        roof.move(to: CGPoint(x: hx - hw * 0.12, y: hy - hw * 0.68))
        roof.addLine(to: CGPoint(x: hx + hw / 2, y: hy - hw * 1.15))
        roof.addLine(to: CGPoint(x: hx + hw * 1.12, y: hy - hw * 0.68))
        roof.closeSubpath()
        g.fill(roof, with: .color(night ? Color(hex: 0x3A2630) : Color(hex: 0xB5534A)))
        let lit = night || hour > 18 || gloomy
        g.fill(Path(CGRect(x: hx + hw * 0.18, y: hy - hw * 0.5, width: hw * 0.26, height: hw * 0.24)),
               with: .color(lit ? Color(hex: 0xFFD27A) : Color(hex: 0x7FA9C9)))
        if lit {
            g.fill(Path(ellipseIn: CGRect(x: hx + hw * 0.0, y: hy - hw * 0.72, width: hw * 0.62, height: hw * 0.62)),
                   with: .radialGradient(Gradient(colors: [Color(hex: 0xFFD27A).opacity(0.35), .clear]),
                                         center: CGPoint(x: hx + hw * 0.31, y: hy - hw * 0.38), startRadius: 0, endRadius: hw * 0.32))
        }

        if w.showCat { cat(&g, s, t: t, asleep: night) }

        // Rain or snow.
        if w.weather == .rain || w.weather == .storm {
            for i in 0..<70 {
                let x = Double((i * 7919) % 997) / 997 * (s.width + 40) - 20
                let speed = 220.0 + Double(i % 7) * 30
                let y = (t * speed + Double(i * 37)).truncatingRemainder(dividingBy: s.height + 20) - 10
                var d = Path()
                d.move(to: CGPoint(x: x, y: y)); d.addLine(to: CGPoint(x: x - 2, y: y + 8))
                g.stroke(d, with: .color(.white.opacity(0.4)), lineWidth: 1)
            }
            if w.weather == .storm, sin(t * 0.7) > 0.995 {
                g.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white.opacity(0.35)))
            }
        } else if w.weather == .snow {
            for i in 0..<45 {
                let baseX = Double((i * 7919) % 997) / 997 * s.width
                let y = (t * (18 + Double(i % 5) * 6) + Double(i * 53)).truncatingRemainder(dividingBy: s.height + 10) - 5
                let x = baseX + sin(t + Double(i)) * 6
                let rr = 1.2 + Double(i % 3) * 0.6
                g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: rr * 2, height: rr * 2)), with: .color(.white.opacity(0.8)))
            }
        } else if w.weather == .fog {
            for i in 0..<3 {
                let y = s.height * (0.55 + 0.12 * Double(i))
                let x = sin(t * 0.1 + Double(i)) * 30
                g.fill(Path(roundedRect: CGRect(x: x - 40, y: y, width: s.width + 80, height: s.height * 0.08), cornerRadius: 20),
                       with: .color(.white.opacity(0.18)))
            }
        }
    }

    /// A cat silhouette on the near hill. By day it sits and swishes its tail; at night it curls up.
    private func cat(_ g: inout GraphicsContext, _ s: CGSize, t: Double, asleep: Bool) {
        let u = min(s.width, s.height) * 0.06
        let x = s.width * 0.24, y = s.height * 0.9
        let fill = GraphicsContext.Shading.color(Color(hex: 0x111418))
        if asleep {
            g.fill(Path(ellipseIn: CGRect(x: x - 2.2 * u, y: y - 1.3 * u, width: 4.4 * u, height: 1.8 * u)), with: fill)
            g.fill(Path(ellipseIn: CGRect(x: x + 1.2 * u, y: y - 1.6 * u, width: 1.5 * u, height: 1.3 * u)), with: fill)
            // "z"s rising.
            for i in 0..<3 {
                let ph = (t * 0.4 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                var z = g
                z.opacity = 1 - ph
                z.draw(Text("z").font(.system(size: u * (0.8 + Double(i) * 0.25), weight: .bold, design: .rounded)).foregroundColor(.white.opacity(0.8)),
                       at: CGPoint(x: x + 2.4 * u + ph * u, y: y - 2 * u - ph * 2.5 * u))
            }
            return
        }
        // Body and head
        g.fill(Path(ellipseIn: CGRect(x: x - u, y: y - 2.6 * u, width: 2 * u, height: 2.7 * u)), with: fill)
        g.fill(Path(ellipseIn: CGRect(x: x - 0.8 * u, y: y - 3.9 * u, width: 1.6 * u, height: 1.5 * u)), with: fill)
        // Ears
        for side in [-1.0, 1.0] {
            var ear = Path()
            ear.move(to: CGPoint(x: x + side * 0.7 * u, y: y - 3.3 * u))
            ear.addLine(to: CGPoint(x: x + side * 0.65 * u, y: y - 4.4 * u))
            ear.addLine(to: CGPoint(x: x + side * 0.15 * u, y: y - 3.8 * u))
            ear.closeSubpath()
            g.fill(ear, with: fill)
        }
        // Blinking eyes
        let blink = sin(t * 0.9) > 0.97
        for side in [-1.0, 1.0] {
            let eye = CGRect(x: x + side * 0.35 * u - 0.12 * u, y: y - 3.3 * u, width: 0.24 * u, height: blink ? 0.04 * u : 0.24 * u)
            g.fill(Path(ellipseIn: eye), with: .color(Color(hex: 0xC9E86A)))
        }
        // Tail
        let swish = sin(t * 1.6) * 0.8
        var tail = Path()
        tail.move(to: CGPoint(x: x + 0.8 * u, y: y - 0.3 * u))
        tail.addQuadCurve(to: CGPoint(x: x + (2.2 + swish * 0.4) * u, y: y - (1.8 + swish) * u),
                          control: CGPoint(x: x + 2.4 * u, y: y - 0.1 * u))
        g.stroke(tail, with: fill, style: StrokeStyle(lineWidth: 0.45 * u, lineCap: .round))
    }
}
