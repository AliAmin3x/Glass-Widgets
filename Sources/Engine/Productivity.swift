// The Widget Pack's productivity widgets: Focus Timer, To-dos, Habits, Countdown, Quick Notes.

import AppKit
import EventKit
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

// MARK: - Focus Timer

@MainActor
final class FocusWidget: ObservableObject, PackWidget {
    enum Phase: String { case focus = "Focus", short = "Short Break", long = "Long Break" }

    let id = "focus"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "focus")

    @Published var phase = Phase.focus
    @Published var running = false
    @Published var endDate: Date?
    @Published var remaining: Double = 25 * 60
    @Published var now = Date()
    @Published var sessions = 0
    private(set) var runToken = 0.0
    private var finishTimer: Timer?
    private var tick: Timer?
    private var visible = true
    weak var host: HostState?

    func minutes(_ p: Phase) -> Double {
        switch p {
        case .focus: return Double(prefs.int("minutes", 25))
        case .short: return Double(prefs.int("breakMinutes", 5))
        case .long: return Double(prefs.int("longMinutes", 15))
        }
    }
    func duration(_ p: Phase) -> Double { minutes(p) * 60 }
    var left: Double { running ? max(0, (endDate ?? now).timeIntervalSince(now)) : remaining }
    var colors: (NSColor, NSColor) { phase == .focus ? Palette.red : Palette.teal }

    var controls: [HoverControl] {
        [HoverControl(symbol: running ? "pause.fill" : "play.fill") { [weak self] in self?.toggle() },
         HoverControl(symbol: "forward.end.fill") { [weak self] in self?.advance(counted: false) },
         HoverControl(symbol: "arrow.counterclockwise") { [weak self] in self?.reset() }]
    }

    func start(_ host: HostState) {
        self.host = host
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        if prefs.double("sessionsDay", 0) == today { sessions = prefs.int("sessions", 0) } else { sessions = 0 }
        remaining = duration(.focus)
    }

    func stop() {
        finishTimer?.invalidate(); tick?.invalidate()
    }

    func setPaused(_ paused: Bool) {
        visible = !paused
        updateTick()
    }

    func doubleClick() { toggle() }

    private func updateTick() {
        tick?.invalidate()
        tick = nil
        guard running, visible else { return }
        now = Date()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.now = Date() }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    func toggle() {
        now = Date()
        if running {
            remaining = left
            running = false
            endDate = nil
            finishTimer?.invalidate()
            if phase == .focus { runShortcut("shortcutOff") }
        } else {
            if remaining <= 0 { remaining = duration(phase) }
            endDate = now.addingTimeInterval(remaining)
            running = true
            runToken = now.timeIntervalSince1970
            let t = Timer(fire: endDate!, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.advance(counted: true) }
            }
            RunLoop.main.add(t, forMode: .common)
            finishTimer = t
            if phase == .focus { runShortcut("shortcutOn") }
        }
        updateTick()
        host?.objectWillChange.send()
    }

    /// Finished (or skipped): on to the next phase.
    func advance(counted: Bool) {
        let wasRunning = running
        finishTimer?.invalidate()
        if counted {
            if prefs.bool("chime", true) { NSSound(named: phase == .focus ? "Glass" : "Hero")?.play() }
            if phase == .focus {
                sessions += 1
                prefs.set(sessions, "sessions")
                prefs.set(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970, "sessionsDay")
            }
        }
        if phase == .focus { runShortcut("shortcutOff") }
        phase = phase == .focus ? (sessions > 0 && sessions % 4 == 0 && counted ? .long : .short) : .focus
        remaining = duration(phase)
        running = false
        endDate = nil
        if counted && wasRunning && prefs.bool("autoStart", false) { toggle() } else { updateTick() }
        host?.flash(counted ? (phase == .focus ? "Break over" : "Nice work — take a break") : phase.rawValue)
        host?.objectWillChange.send()
    }

    func reset() {
        finishTimer?.invalidate()
        if running && phase == .focus { runShortcut("shortcutOff") }
        running = false
        endDate = nil
        phase = .focus
        remaining = duration(.focus)
        updateTick()
        host?.objectWillChange.send()
    }

    /// Optional: a Shortcut of yours that turns a Focus mode on or off (macOS has no public switch for it).
    private func runShortcut(_ key: String) {
        guard let name = prefs.string(key), !name.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { _ = Shell.run("/usr/bin/shortcuts", ["run", name]) }
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "minutes", "breakMinutes", "longMinutes":
            prefs.set(Int(value.split(separator: " ").first ?? "") ?? 25, key)
            if !running { remaining = duration(phase) }
        case "autoStart", "chime": prefs.set(value == "1", key)
        case "start": toggle()
        case "skip": advance(counted: false)
        case "reset": reset()
        case "setShortcuts":
            if let on = Ask.text("Focus Shortcuts", "Optional. Name a Shortcut that turns your Focus mode on when a focus session starts. Leave empty for none.",
                                 value: prefs.string("shortcutOn", ""), placeholder: "e.g. Focus On") {
                prefs.set(on, "shortcutOn")
                let off = Ask.text("Focus Shortcuts", "And one that turns it off when the session ends.",
                                   value: prefs.string("shortcutOff", ""), placeholder: "e.g. Focus Off") ?? ""
                prefs.set(off, "shortcutOff")
            }
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(FocusView(w: self, host: host)) }
}

private func clockText(_ s: Double) -> String {
    let t = Int(s.rounded(.up))
    return String(format: "%d:%02d", t / 60, t % 60)
}

struct FocusView: View {
    @ObservedObject var w: FocusWidget
    @ObservedObject var host: HostState

    var body: some View {
        let total = w.duration(w.phase)
        let left = w.left
        let drain: (Double, Double, Double)? = w.running ? (left / total, left, w.runToken) : nil
        let ring = Ring(value: left / total, colors: w.colors, lineWidth: 9,
                        drain: drain.map { (from: $0.0, seconds: $0.1, token: $0.2) })
        switch host.size {
        case .small:
            ZStack {
                ring.frame(width: 120, height: 120)
                VStack(spacing: 1) {
                    Text(clockText(left)).font(rounded(26)).monospacedDigit().foregroundStyle(inkStrong)
                    Text(w.phase.rawValue.uppercased()).font(rounded(9, .bold)).kerning(0.5).foregroundStyle(inkSoft)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .medium:
            HStack(spacing: 18) {
                ZStack {
                    ring.frame(width: 122, height: 122)
                    Text(clockText(left)).font(rounded(27)).monospacedDigit().foregroundStyle(inkStrong)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(w.phase.rawValue).font(.system(size: 17, weight: .semibold)).foregroundStyle(inkStrong)
                    Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                    dots.padding(.top, 4)
                    Text("\(w.sessions) session\(w.sessions == 1 ? "" : "s") today")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, host.size.padding)
            .frame(maxHeight: .infinity)
        default:
            VStack(spacing: 14) {
                WidgetHeader(symbol: "timer", title: "Focus", trailing: "\(w.sessions) today")
                ZStack {
                    ring.frame(width: 190, height: 190)
                    VStack(spacing: 2) {
                        Text(clockText(left)).font(rounded(42)).monospacedDigit().foregroundStyle(inkStrong)
                        Text(w.phase.rawValue.uppercased()).font(rounded(11, .bold)).kerning(0.6).foregroundStyle(inkSoft)
                    }
                }
                dots
                Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
            }
            .padding(host.size.padding)
        }
    }

    private var status: String {
        if w.running, let end = w.endDate {
            return "Ends at \(end.formatted(date: .omitted, time: .shortened))"
        }
        return w.left < w.duration(w.phase) ? "Paused" : "Ready · \(Int(w.minutes(w.phase))) min"
    }

    private var dots: some View {
        let done = w.sessions % 4 == 0 && w.sessions > 0 && w.phase != .focus ? 4 : w.sessions % 4
        return HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { i in
                Circle()
                    .fill(i < done ? Color(Palette.red.0) : Color.white.opacity(0.12))
                    .frame(width: 8, height: 8)
            }
        }
    }
}

// MARK: - To-dos (Reminders)

@MainActor
final class TodosWidget: ObservableObject, PackWidget {
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let due: Date?
        let color: NSColor
        var done = false
    }
    enum Access { case unknown, granted, denied }

    let id = "todos"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "todos")
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var refetch: DispatchWorkItem?
    weak var host: HostState?

    @Published var items: [Item] = []
    @Published var access = Access.unknown
    var listName: String { prefs.string("list", "All Lists") }

    var controls: [HoverControl] {
        [HoverControl(symbol: "plus") { [weak self] in self?.add() },
         HoverControl(symbol: "checklist") { [weak self] in self?.doubleClick() }]
    }

    func start(_ host: HostState) {
        self.host = host
        store.requestFullAccessToReminders { [weak self] ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.access = ok ? .granted : .denied
                    if ok { self.fetch() }
                }
            }
        }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleFetch() }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func scheduleFetch() {
        refetch?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fetch() } }
        refetch = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func fetch() {
        guard access == .granted else { return }
        let lists = store.calendars(for: .reminder)
        let chosen = listName == "All Lists" ? nil : lists.filter { $0.title == listName }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil,
                                                              calendars: chosen?.isEmpty == false ? chosen : nil)
        store.fetchReminders(matching: predicate) { [weak self] reminders in
            let found: [Item] = (reminders ?? []).map {
                Item(id: $0.calendarItemIdentifier, title: $0.title ?? "",
                     due: $0.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                     color: $0.calendar.map { NSColor(cgColor: $0.cgColor) ?? .systemBlue } ?? .systemBlue)
            }
            .sorted { a, b in
                switch (a.due, b.due) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let doneIDs = Set(self.items.filter(\.done).map(\.id))
                    self.items = found.map { var i = $0; i.done = doneIDs.contains(i.id); return i }
                }
            }
        }
    }

    func complete(_ item: Item) {
        guard let i = items.firstIndex(of: item) else { return }
        withAnimation(.easeInOut(duration: 0.35)) { items[i].done = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, let r = self.store.calendarItem(withIdentifier: item.id) as? EKReminder else { return }
            r.isCompleted = true
            try? self.store.save(r, commit: true)
            withAnimation(.easeInOut(duration: 0.35)) { self.items.removeAll { $0.id == item.id } }
        }
    }

    func add() {
        guard access == .granted,
              let title = Ask.text("New Reminder", "Added to \(listName == "All Lists" ? "your default list" : listName).",
                                   placeholder: "Reminder"), !title.isEmpty else { return }
        let r = EKReminder(eventStore: store)
        r.title = title
        r.calendar = store.calendars(for: .reminder).first { $0.title == listName }
            ?? store.defaultCalendarForNewReminders()
        try? store.save(r, commit: true)
        fetch()
    }

    func doubleClick() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool {
        guard size != .small else { return false }
        let pad = size.padding
        return p.x >= pad - 4 && p.x <= pad + 24 && p.y >= pad + 24     // the tick circles
    }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "add": add()
        case "chooseList":
            let names = ["All Lists"] + store.calendars(for: .reminder).map(\.title)
            if let pick = Ask.choice("Show Which List?", "", options: names, selected: listName) {
                prefs.set(pick, "list")
                objectWillChange.send()
                fetch()
            }
        case "open": doubleClick()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(TodosView(w: self, host: host)) }
}

private func dueText(_ d: Date?) -> String? {
    guard let d else { return nil }
    let cal = Calendar.current
    let hasTime = cal.component(.hour, from: d) != 0 || cal.component(.minute, from: d) != 0
    let time = hasTime ? " " + d.formatted(date: .omitted, time: .shortened) : ""
    if d < Date() && !cal.isDateInToday(d) { return "Overdue" }
    if cal.isDateInToday(d) { return "Today" + time }
    if cal.isDateInTomorrow(d) { return "Tomorrow" + time }
    return d.formatted(.dateTime.month(.abbreviated).day()) + time
}

struct TodosView: View {
    @ObservedObject var w: TodosWidget
    @ObservedObject var host: HostState

    var body: some View {
        let pad = host.size.padding
        let open = w.items.filter { !$0.done }.count
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(symbol: "checklist", title: w.listName == "All Lists" ? "Reminders" : w.listName,
                         trailing: w.access == .granted ? "\(open)" : nil, tint: Color(Palette.orange.0))
                .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
                .frame(height: 20)
            Spacer().frame(height: 6)
            switch w.access {
            case .denied:
                message("Allow Reminders in System Settings › Privacy & Security › Reminders.")
            case .unknown:
                message("Asking for access to Reminders…")
            case .granted:
                if w.items.isEmpty {
                    message("All done. Nothing left to do.")
                } else if host.size == .small {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(w.items.prefix(4)) { i in
                            HStack(spacing: 6) {
                                Circle().stroke(Color(i.color), lineWidth: 1.4).frame(width: 9, height: 9)
                                Text(i.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(w.items.prefix(host.size == .medium ? 4 : 11)) { i in row(i) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(pad)
    }

    private func message(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ i: TodosWidget.Item) -> some View {
        HStack(spacing: 8) {
            Button { w.complete(i) } label: {
                ZStack {
                    Circle().stroke(Color(i.color), lineWidth: 1.6).frame(width: 15, height: 15)
                    if i.done {
                        Circle().fill(Color(i.color)).frame(width: 15, height: 15)
                        Image(systemName: "checkmark").font(.system(size: 8, weight: .black)).foregroundStyle(.white)
                    }
                }
                .frame(width: 22, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(i.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(i.done ? inkFaint : inkStrong)
                .strikethrough(i.done, color: inkSoft)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let d = dueText(i.due) {
                Text(d).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(d == "Overdue" ? Color(Palette.red.1) : inkSoft).lineLimit(1)
            }
        }
        .frame(height: 26)
        .opacity(i.done ? 0.6 : 1)
    }
}

// MARK: - Habits

@MainActor
final class HabitsWidget: ObservableObject, PackWidget {
    let id = "habits"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "habits")
    private var midnight: Timer?

    @Published var habits: [String] = []
    @Published var log: [String: Set<String>] = [:]
    @Published var today = Calendar.current.startOfDay(for: Date())

    var controls: [HoverControl] {
        [HoverControl(symbol: "square.and.pencil") { [weak self] in self?.hub("editHabits", "") }]
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    func key(_ d: Date) -> String { HabitsWidget.fmt.string(from: d) }
    func day(_ back: Int) -> Date { Calendar.current.date(byAdding: .day, value: -back, to: today)! }
    func done(_ h: String, _ d: Date) -> Bool { log[h]?.contains(key(d)) ?? false }

    func start(_ host: HostState) {
        habits = prefs.strings("names") ?? ["Water", "Read", "Exercise", "Meditate"]
        if let raw = UserDefaults.standard.dictionary(forKey: prefs.key("log")) as? [String: [String]] {
            log = raw.mapValues(Set.init)
        }
        scheduleMidnight()
    }

    func stop() { midnight?.invalidate() }

    private func scheduleMidnight() {
        midnight?.invalidate()
        let next = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        let t = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.today = Calendar.current.startOfDay(for: Date())
                self?.scheduleMidnight()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        midnight = t
    }

    func toggle(_ h: String, _ d: Date) {
        var set = log[h] ?? []
        let k = key(d)
        if set.contains(k) { set.remove(k) } else { set.insert(k) }
        withAnimation(.spring(duration: 0.3)) { log[h] = set }
        let cutoff = key(day(90))
        let trimmed = log.mapValues { Array($0.filter { $0 >= cutoff }) }
        UserDefaults.standard.set(trimmed, forKey: prefs.key("log"))
    }

    func streak(_ h: String) -> Int {
        var n = 0
        var back = done(h, today) ? 0 : 1
        while done(h, day(back)) { n += 1; back += 1 }
        return n
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool {
        p.y > size.padding + 22                     // everything below the header
    }

    func hub(_ key: String, _ value: String) {
        guard key == "editHabits" else { return }
        if let text = Ask.text("Your Habits", "Up to 6, separated by commas.", value: habits.joined(separator: ", ")) {
            let list = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !list.isEmpty {
                habits = Array(list.prefix(6))
                prefs.set(habits, "names")
            }
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(HabitsView(w: self, host: host)) }
}

struct HabitsView: View {
    @ObservedObject var w: HabitsWidget
    @ObservedObject var host: HostState
    private let tints: [NSColor] = [Palette.blue.0, Palette.green.0, Palette.orange.0, Palette.purple.0,
                                    Palette.teal.0, Palette.red.1]

    var body: some View {
        let doneToday = w.habits.filter { w.done($0, w.today) }.count
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(symbol: "circle.grid.3x3.fill", title: host.size == .small ? "Today" : "Habits",
                         trailing: "\(doneToday)/\(w.habits.count)", tint: Color(Palette.green.0))
                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                .frame(height: 18)
            if host.size == .small { small; Spacer(minLength: 0) }
            else if host.size == .large { large }
            else { grid(days: 7); Spacer(minLength: 0) }
        }
        .padding(host.size.padding)
    }

    private var small: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(Array(w.habits.prefix(4).enumerated()), id: \.offset) { i, h in
                let on = w.done(h, w.today)
                Button { w.toggle(h, w.today) } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            Circle().stroke(Color(tints[i]).opacity(0.5), lineWidth: 2).frame(width: 30, height: 30)
                            if on {
                                Circle().fill(Color(tints[i])).frame(width: 30, height: 30)
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.black.opacity(0.6))
                            }
                        }
                        Text(h).font(.system(size: 10, weight: .semibold)).foregroundStyle(inkSoft).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Two weeks per habit, a row of weekday letters on top, rows spread over the card.
    private var large: some View {
        let days = 14
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Spacer().frame(width: 66)
                HStack(spacing: 2.5) {
                    ForEach((0..<days).reversed(), id: \.self) { back in
                        Text(w.day(back).formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(back == 0 ? inkStrong : inkFaint)
                            .frame(width: 12)
                    }
                }
            }
            .padding(.bottom, 6)
            grid(days: days)
            Spacer(minLength: 8)
            let best = w.habits.map { (h: $0, s: w.streak($0)) }.max { $0.s < $1.s }
            let week = w.habits.reduce(0) { n, h in n + (0..<7).filter { w.done(h, w.day($0)) }.count }
            HStack(spacing: 14) {
                stat("\(week)/\(w.habits.count * 7)", "this week")
                if let best, best.s > 0 { stat("\(best.s) days", "best: \(best.h)") }
                Spacer()
            }
        }
    }

    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(big).font(rounded(15, .bold)).foregroundStyle(inkStrong)
            Text(small).font(.system(size: 10, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
        }
    }

    private func grid(days: Int) -> some View {
        let dot: CGFloat = days > 7 ? 12 : 15
        let gap: CGFloat = days > 7 ? 2.5 : 6
        let rows = host.size == .large ? 6 : 4
        return VStack(alignment: .leading, spacing: host.size == .large ? 26 : 7) {
            ForEach(Array(w.habits.prefix(rows).enumerated()), id: \.offset) { i, h in
                HStack(spacing: 8) {
                    Text(h).font(.system(size: 12, weight: .medium)).foregroundStyle(inkStrong)
                        .lineLimit(1).frame(width: 66, alignment: .leading)
                    HStack(spacing: gap) {
                        ForEach((0..<days).reversed(), id: \.self) { back in
                            let d = w.day(back)
                            let on = w.done(h, d)
                            Button { w.toggle(h, d) } label: {
                                RoundedRectangle(cornerRadius: dot * 0.32, style: .continuous)
                                    .fill(on ? Color(tints[i]) : Color.white.opacity(back == 0 ? 0.16 : 0.08))
                                    .overlay(RoundedRectangle(cornerRadius: dot * 0.32, style: .continuous)
                                        .stroke(back == 0 ? Color(tints[i]).opacity(0.8) : .clear, lineWidth: 1.2))
                                    .frame(width: dot, height: dot)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer(minLength: 2)
                    let s = w.streak(h)
                    HStack(spacing: 2) {
                        Image(systemName: "flame.fill").font(.system(size: 9))
                        Text("\(s)").font(rounded(11)).monospacedDigit()
                    }
                    .foregroundStyle(s > 0 ? Color(Palette.orange.0) : inkFaint)
                    .frame(width: 30, alignment: .trailing)
                }
            }
        }
    }
}

// MARK: - Countdown

struct CountEvent: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var date: Date
    var created: Date
}

@MainActor
final class CountdownWidget: ObservableObject, PackWidget {
    let id = "countdown"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.small
    let prefs = Prefs(id: "countdown")

    @Published var events: [CountEvent] = []
    @Published var index = 0

    var controls: [HoverControl] {
        var c = [HoverControl(symbol: "plus") { [weak self] in self?.add() }]
        if upcoming.count > 1 { c.append(HoverControl(symbol: "chevron.right") { [weak self] in self?.next() }) }
        return c
    }

    var upcoming: [CountEvent] {
        events.filter { $0.date > Date().addingTimeInterval(-86400) }.sorted { $0.date < $1.date }
    }
    var current: CountEvent? {
        let u = upcoming
        return u.isEmpty ? nil : u[index % u.count]
    }

    func start(_ host: HostState) {
        if let d = prefs.data("events"), let e = try? JSONDecoder().decode([CountEvent].self, from: d) {
            events = e
        } else {
            let cal = Calendar.current
            let year = cal.component(.year, from: Date())
            let next = cal.date(from: DateComponents(year: year + 1, month: 1, day: 1))!
            let start = cal.date(from: DateComponents(year: year, month: 1, day: 1))!
            events = [CountEvent(title: "New Year", date: next, created: start)]
        }
    }

    func stop() {}

    private func save() {
        prefs.set(try? JSONEncoder().encode(events), "events")
    }

    func add() {
        let suggested = Calendar.current.date(byAdding: .day, value: 14, to: Date())!
        guard let (title, date) = Ask.event("New Countdown", date: suggested) else { return }
        events.append(CountEvent(title: title, date: date, created: Date()))
        save()
        index = upcoming.firstIndex { $0.title == title && $0.date == date } ?? 0
    }

    func next() { index += 1 }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "add": add()
        case "next": next()
        case "removeCurrent":
            if let c = current { events.removeAll { $0.id == c.id }; save(); index = 0 }
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(CountdownView(w: self, host: host)) }
}

private let handDigits = "Noteworthy-Bold"
private let handCaps = "MarkerFelt-Wide"

struct CountdownView: View {
    @ObservedObject var w: CountdownWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            content(ctx.date)
        }
    }

    private func parts(_ e: CountEvent, _ now: Date) -> (big: String, unit: String, progress: Double) {
        let s = e.date.timeIntervalSince(now)
        let total = max(1, e.date.timeIntervalSince(e.created))
        let progress = min(1, max(0, 1 - s / total))
        if s <= 0 { return ("0", "TODAY!", 1) }
        let days = Int(ceil(s / 86400))
        if s < 86400 {
            let h = Int(s / 3600), m = Int(s.truncatingRemainder(dividingBy: 3600) / 60)
            return (h > 0 ? "\(h)h" : "\(m)m", h > 0 ? "\(m) MIN" : "MINUTES", progress)
        }
        return ("\(days)", days == 1 ? "DAY" : "DAYS", progress)
    }

    @ViewBuilder private func content(_ now: Date) -> some View {
        if let e = w.current {
            let p = parts(e, now)
            switch host.size {
            case .small:
                VStack(spacing: 4) {
                    ZStack {
                        Ring(value: p.progress, colors: Palette.purple, lineWidth: 6).frame(width: 96, height: 96)
                        VStack(spacing: -4) {
                            Text(p.big).font(.custom(handDigits, size: p.big.count > 3 ? 26 : 34)).foregroundStyle(inkStrong)
                            Text(p.unit).font(.custom(handCaps, size: 10)).foregroundStyle(inkSoft)
                        }
                    }
                    Text(e.title).font(.custom(handCaps, size: 14)).foregroundStyle(inkStrong).lineLimit(1)
                }
                .padding(host.size.padding)
            case .medium:
                HStack(spacing: 18) {
                    ZStack {
                        Ring(value: p.progress, colors: Palette.purple, lineWidth: 7).frame(width: 118, height: 118)
                        VStack(spacing: -4) {
                            Text(p.big).font(.custom(handDigits, size: 40)).foregroundStyle(inkStrong)
                            Text(p.unit).font(.custom(handCaps, size: 11)).foregroundStyle(inkSoft)
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("COUNTING DOWN TO").font(.custom(handCaps, size: 10)).foregroundStyle(inkSoft)
                        Text(e.title).font(.custom(handCaps, size: 21)).foregroundStyle(inkStrong).lineLimit(2)
                        Text(e.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                        Text("\(Int((p.progress * 100).rounded()))% of the wait done")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(inkFaint).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, host.size.padding)
            default:
                VStack(alignment: .leading, spacing: 12) {
                    WidgetHeader(symbol: "hourglass", title: "Countdowns", tint: Color(Palette.purple.0))
                        .padding(.trailing, host.hovering ? Config.controlsWidth(2) + 4 : 0)
                    HStack(spacing: 16) {
                        ZStack {
                            Ring(value: p.progress, colors: Palette.purple, lineWidth: 8).frame(width: 128, height: 128)
                            VStack(spacing: -5) {
                                Text(p.big).font(.custom(handDigits, size: 44)).foregroundStyle(inkStrong)
                                Text(p.unit).font(.custom(handCaps, size: 12)).foregroundStyle(inkSoft)
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.title).font(.custom(handCaps, size: 22)).foregroundStyle(inkStrong).lineLimit(2)
                            Text(e.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()))
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                        }
                    }
                    let rest = w.upcoming.filter { $0.id != e.id }.prefix(3)
                    if !rest.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(Array(rest)) { r in
                                let rp = parts(r, now)
                                VStack(spacing: 3) {
                                    HStack {
                                        Text(r.title).font(.system(size: 12, weight: .medium)).foregroundStyle(inkStrong).lineLimit(1)
                                        Spacer()
                                        Text("\(rp.big) \(rp.unit.lowercased())").font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
                                    }
                                    GeometryReader { g in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.white.opacity(0.08))
                                            Capsule().fill(Color(Palette.purple.0)).frame(width: max(3, g.size.width * rp.progress))
                                        }
                                    }
                                    .frame(height: 3)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(host.size.padding)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "hourglass").font(.system(size: 24)).foregroundStyle(inkSoft)
                Text("Add a countdown with the + button").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(inkSoft).multilineTextAlignment(.center)
            }
            .padding()
        }
    }
}

// MARK: - Quick Notes

@MainActor
final class NotesWidget: ObservableObject, PackWidget {
    enum Paper: String, CaseIterable { case glass = "Glass", yellow = "Yellow", pink = "Pink", blue = "Blue", green = "Green" }

    let id = "notes"
    let sizes: [WidgetSize] = [.small, .medium, .large, .extraLarge]
    let defaultSize = WidgetSize.medium
    let wantsKeyboard = true
    let prefs = Prefs(id: "notes")
    private var saveWork: DispatchWorkItem?

    @Published var text = "" {
        didSet {
            saveWork?.cancel()
            let w = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { guard let self else { return }; self.prefs.set(self.text, "text") }
            }
            saveWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        }
    }
    @Published var paper = Paper.glass
    @Published var hand = true

    var controls: [HoverControl] {
        [HoverControl(symbol: "paintpalette") { [weak self] in self?.cyclePaper() },
         HoverControl(symbol: "textformat") { [weak self] in self?.toggleFont() }]
    }

    func start(_ host: HostState) {
        text = prefs.string("text", "")
        paper = Paper(rawValue: prefs.string("paper", "")) ?? .glass
        hand = prefs.bool("hand", true)
    }

    func stop() {
        saveWork?.perform()
    }

    func cyclePaper() {
        let all = Paper.allCases
        paper = all[(all.firstIndex(of: paper)! + 1) % all.count]
        prefs.set(paper.rawValue, "paper")
    }

    func toggleFont() {
        hand.toggle()
        prefs.set(hand, "hand")
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { p.y > size.padding + 18 }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "paper": if let p = Paper(rawValue: value) { paper = p; prefs.set(value, "paper") }
        case "hand": hand = value == "1"; prefs.set(hand, "hand")
        case "clear": text = ""
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(NotesView(w: self, host: host)) }
}

struct NotesView: View {
    @ObservedObject var w: NotesWidget
    @ObservedObject var host: HostState

    private var paperColor: Color? {
        switch w.paper {
        case .glass: return nil
        case .yellow: return Color(red: 1.0, green: 0.90, blue: 0.55)
        case .pink: return Color(red: 1.0, green: 0.78, blue: 0.84)
        case .blue: return Color(red: 0.74, green: 0.87, blue: 1.0)
        case .green: return Color(red: 0.78, green: 0.93, blue: 0.74)
        }
    }

    var body: some View {
        let ink: Color = paperColor == nil ? inkStrong : Color(red: 0.18, green: 0.17, blue: 0.16).opacity(0.88)
        let size: CGFloat = host.size == .small ? 14 : 16
        ZStack {
            if let paperColor {
                LinearGradient(colors: [paperColor, paperColor.opacity(0.88)], startPoint: .top, endPoint: .bottom)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "pin.fill").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(40))
                    Text("Note").font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if !w.text.isEmpty && !host.hovering {
                        Text("\(w.text.count)").font(.system(size: 10, weight: .medium)).opacity(0.6)
                    }
                }
                .foregroundStyle(ink.opacity(0.7))
                .frame(height: 14)
                ZStack(alignment: .topLeading) {
                    if w.text.isEmpty {
                        Text("Click to write…")
                            .font(w.hand ? .custom("Noteworthy-Light", size: size) : .system(size: size - 1))
                            .foregroundStyle(ink.opacity(0.4))
                            .padding(.top, 1).padding(.leading, 5)
                    }
                    TextEditor(text: $w.text)
                        .font(w.hand ? .custom("Noteworthy-Light", size: size) : .system(size: size - 1))
                        .foregroundStyle(ink)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                }
            }
            .padding(host.size.padding)
        }
    }
}
