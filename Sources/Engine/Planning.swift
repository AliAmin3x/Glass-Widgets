// The Widget Pack's planning widgets: Calendar (month view), Agenda, Time Tracker.

import AppKit
import EventKit
import SwiftUI

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

// MARK: - Shared calendar access

/// One event store for the Calendar and Agenda widgets. Asks for access once, refetches when the
/// calendar database changes, and hands each widget the events it asked for.
@MainActor
final class CalendarStore {
    static let shared = CalendarStore()
    let store = EKEventStore()
    private(set) var granted: Bool?
    private var waiting: [(Bool) -> Void] = []
    private var asked = false

    func access(_ done: @escaping (Bool) -> Void) {
        if let granted { done(granted); return }
        waiting.append(done)
        guard !asked else { return }
        asked = true
        store.requestFullAccessToEvents { [weak self] ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.granted = ok
                    self.waiting.forEach { $0(ok) }
                    self.waiting.removeAll()
                }
            }
        }
    }

    func events(from start: Date, to end: Date) -> [EKEvent] {
        guard granted == true else { return [] }
        let p = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: p).sorted { $0.startDate < $1.startDate }
    }

    func observe(_ action: @escaping () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
    }
}

struct DayEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: NSColor

    init(_ e: EKEvent) {
        id = (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)"
        title = e.title ?? "Event"
        start = e.startDate
        end = e.endDate
        allDay = e.isAllDay
        color = e.calendar.map { NSColor(cgColor: $0.cgColor) ?? .systemBlue } ?? .systemBlue
    }
}

private func openCalendarApp(_ date: Date? = nil) {
    if let date {
        // Calendar's URL scheme opens a day: ical://, with the date as seconds since 2001.
        let url = URL(string: "ical://?date=\(Int(date.timeIntervalSinceReferenceDate))")
        if let url, NSWorkspace.shared.open(url) { return }
    }
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
}

private struct NoCalendarAccess: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 22)).foregroundStyle(inkSoft)
            Text("Calendar access is off. Click to turn it on for Glass Widgets in Privacy & Security › Calendars.")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(inkSoft).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars") { NSWorkspace.shared.open(u) }
        }
    }
}

// MARK: - Calendar (month view)

@MainActor
final class CalendarWidget: ObservableObject, PackWidget {
    let id = "calendar"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.large
    let prefs = Prefs(id: "calendar")
    private var observer: NSObjectProtocol?
    private var dayTimer: Timer?

    @Published var monthOffset = 0
    @Published var busyDays: [Int: [NSColor]] = [:]     // day of month → up to 3 calendar colours
    @Published var upcoming: [DayEvent] = []
    @Published var granted: Bool?
    @Published var weekStartsMonday = false

    var controls: [HoverControl] {
        var c = [HoverControl(symbol: "chevron.left") { [weak self] in self?.shift(-1) },
                 HoverControl(symbol: "chevron.right") { [weak self] in self?.shift(1) }]
        if monthOffset != 0 { c.insert(HoverControl(symbol: "smallcircle.filled.circle") { [weak self] in self?.shift(0) }, at: 0) }
        return c
    }

    var month: Date {
        Calendar.current.date(byAdding: .month, value: monthOffset, to: Date()) ?? Date()
    }

    func start(_ host: HostState) {
        weekStartsMonday = prefs.bool("monday", Calendar.current.firstWeekday == 2)
        CalendarStore.shared.access { [weak self] ok in self?.granted = ok; self?.fetch() }
        observer = CalendarStore.shared.observe { [weak self] in self?.fetch() }
        // Refetch just after midnight so "today" moves on.
        let t = Timer(timeInterval: 900, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.fetch() } }
        t.tolerance = 120
        RunLoop.main.add(t, forMode: .common)
        dayTimer = t
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        dayTimer?.invalidate()
    }

    func shift(_ by: Int) {
        withAnimation(.easeInOut(duration: 0.3)) { monthOffset = by == 0 ? 0 : monthOffset + by }
        fetch()
    }

    func fetch() {
        guard granted == true else { return }
        let cal = Calendar.current
        guard let iv = cal.dateInterval(of: .month, for: month) else { return }
        var days: [Int: [NSColor]] = [:]
        for e in CalendarStore.shared.events(from: iv.start, to: iv.end) {
            var d = max(e.startDate, iv.start)
            let last = min(e.endDate.addingTimeInterval(-1), iv.end.addingTimeInterval(-1))
            while d <= last {
                let n = cal.component(.day, from: d)
                let c = e.calendar.map { NSColor(cgColor: $0.cgColor) ?? .systemBlue } ?? .systemBlue
                if (days[n]?.count ?? 0) < 3, !(days[n] ?? []).contains(c) { days[n, default: []].append(c) }
                d = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: d)) ?? last.addingTimeInterval(1)
            }
        }
        busyDays = days
        let now = Date()
        upcoming = CalendarStore.shared.events(from: now, to: now.addingTimeInterval(7 * 86400))
            .filter { $0.endDate > now }.prefix(4).map(DayEvent.init)
    }

    func doubleClick() { openCalendarApp() }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "monday": weekStartsMonday = value == "1"; prefs.set(weekStartsMonday, "monday")
        case "today": shift(0)
        case "open": openCalendarApp()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(CalendarMonthView(w: self, host: host)) }
}

struct CalendarMonthView: View {
    @ObservedObject var w: CalendarWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            Group {
                if w.granted == false {
                    NoCalendarAccess()
                } else if host.size == .medium {
                    HStack(spacing: 14) {
                        grid(ctx.date, compact: true).frame(width: 150)
                        list(ctx.date)
                    }
                } else {
                    grid(ctx.date, compact: host.size == .small)
                }
            }
            .padding(host.size.padding)
        }
    }

    private func cells(_ now: Date) -> [Int?] {
        let cal = Calendar.current
        let m = w.month
        guard let first = cal.dateInterval(of: .month, for: m)?.start,
              let count = cal.range(of: .day, in: .month, for: m)?.count else { return [] }
        let weekday = cal.component(.weekday, from: first)            // 1 = Sunday
        let lead = (weekday - (w.weekStartsMonday ? 2 : 1) + 7) % 7
        var out: [Int?] = Array(repeating: nil, count: lead) + (1...count).map { $0 }
        while out.count % 7 != 0 { out.append(nil) }
        return out
    }

    private func symbols() -> [String] {
        var s = Calendar.current.veryShortWeekdaySymbols
        if w.weekStartsMonday { s.append(s.removeFirst()) }
        return s
    }

    private func grid(_ now: Date, compact: Bool) -> some View {
        let cal = Calendar.current
        let isThisMonth = cal.isDate(w.month, equalTo: now, toGranularity: .month)
        let today = cal.component(.day, from: now)
        let list = cells(now)
        let fontSize: CGFloat = compact ? 10 : 13
        return VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(w.month.formatted(.dateTime.month(.wide)).uppercased())
                    .font(.system(size: compact ? 11 : 13, weight: .bold)).foregroundStyle(Color(Palette.red.1))
                if !isThisMonth || !compact {
                    Text(w.month.formatted(.dateTime.year())).font(.system(size: compact ? 11 : 13, weight: .semibold))
                        .foregroundStyle(inkSoft)
                }
                Spacer(minLength: 0)
            }
            .padding(.trailing, host.hovering && !compact ? Config.controlsWidth(w.controls.count) + 4 : 0)
            .frame(height: compact ? 14 : 18)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: compact ? 1 : 4) {
                ForEach(Array(symbols().enumerated()), id: \.offset) { _, s in
                    Text(s).font(.system(size: fontSize - 2, weight: .semibold)).foregroundStyle(inkFaint)
                }
                ForEach(Array(list.enumerated()), id: \.offset) { _, d in
                    ZStack {
                        if let d {
                            let isToday = isThisMonth && d == today
                            let dot: CGFloat = compact ? 2.5 : 4
                            let disc = fontSize * 2
                            if isToday {
                                // Today: a red-tinted glass disc with a soft bright rim.
                                Circle()
                                    .fill(LinearGradient(colors: [Color(Palette.red.1).opacity(0.62),
                                                                  Color(Palette.red.1).opacity(0.30)],
                                                         startPoint: .top, endPoint: .bottom))
                                    .overlay(alignment: .top) {              // a soft glint near the top
                                        Ellipse()
                                            .fill(LinearGradient(colors: [.white.opacity(0.35), .clear],
                                                                 startPoint: .top, endPoint: .bottom))
                                            .frame(width: disc * 0.62, height: disc * 0.34)
                                            .padding(.top, disc * 0.07)
                                    }
                                    .frame(width: disc, height: disc)
                                    .glassEffect(.regular.tint(Color(Palette.red.1).opacity(0.5)), in: .circle)
                                    .overlay(
                                        Circle().strokeBorder(
                                            LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)],
                                                           startPoint: .top, endPoint: .bottom),
                                            lineWidth: 0.8)
                                    )
                                    .shadow(color: Color(Palette.red.1).opacity(0.35), radius: 6)
                            }
                            // The number sits exactly in the middle; the event dots hang just below it
                            // without pushing it up.
                            Text("\(d)").font(rounded(fontSize, isToday ? .bold : .medium)).monospacedDigit()
                                .foregroundStyle(isToday ? Color.white : inkStrong)
                                .overlay(alignment: .bottom) {
                                    HStack(spacing: 1.5) {
                                        ForEach(Array((w.busyDays[d] ?? []).enumerated()), id: \.offset) { _, c in
                                            Circle().fill(isToday ? Color.white : Color(c)).frame(width: dot, height: dot)
                                        }
                                    }
                                    .fixedSize()
                                    .offset(y: dot + (isToday ? disc * 0.12 : 2))
                                }
                        }
                    }
                    .frame(height: compact ? 17 : 34)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func list(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer().frame(height: host.hovering ? 20 : 0)
            if w.upcoming.isEmpty {
                Spacer()
                Text("Nothing in the next week").font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                Spacer()
            } else {
                ForEach(w.upcoming.prefix(3)) { e in
                    HStack(spacing: 7) {
                        Capsule().fill(Color(e.color)).frame(width: 3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
                            Text(agendaTime(e, now)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
                        }
                    }
                    .frame(height: 30)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private func agendaTime(_ e: DayEvent, _ now: Date) -> String {
    let cal = Calendar.current
    let day = cal.isDateInToday(e.start) ? "Today" : cal.isDateInTomorrow(e.start) ? "Tomorrow"
        : e.start.formatted(.dateTime.weekday(.wide))
    if e.allDay { return day + " · All day" }
    if e.start <= now && e.end > now { return "Now · until " + e.end.formatted(date: .omitted, time: .shortened) }
    return day + " · " + e.start.formatted(date: .omitted, time: .shortened)
}

// MARK: - Agenda

@MainActor
final class AgendaWidget: ObservableObject, PackWidget {
    let id = "agenda"
    let sizes: [WidgetSize] = [.medium, .large]
    let defaultSize = WidgetSize.large
    let prefs = Prefs(id: "agenda")
    private var observer: NSObjectProtocol?
    private var timer: Timer?

    @Published var today: [DayEvent] = []
    @Published var tomorrow: [DayEvent] = []
    @Published var granted: Bool?
    @Published var showAllDay = true

    var controls: [HoverControl] {
        [HoverControl(symbol: "calendar") { openCalendarApp() }]
    }

    func start(_ host: HostState) {
        showAllDay = prefs.bool("allDay", true)
        CalendarStore.shared.access { [weak self] ok in self?.granted = ok; self?.fetch() }
        observer = CalendarStore.shared.observe { [weak self] in self?.fetch() }
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.fetch() } }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        timer?.invalidate()
    }

    func fetch() {
        guard granted == true else { return }
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let mid = cal.date(byAdding: .day, value: 1, to: start)!
        let end = cal.date(byAdding: .day, value: 2, to: start)!
        let now = Date()
        let keep: (EKEvent) -> Bool = { [showAllDay] in (showAllDay || !$0.isAllDay) && $0.endDate > now }
        today = CalendarStore.shared.events(from: start, to: mid).filter(keep).map(DayEvent.init)
        tomorrow = CalendarStore.shared.events(from: mid, to: end).filter { showAllDay || !$0.isAllDay }.map(DayEvent.init)
    }

    func doubleClick() { openCalendarApp() }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "allDay": showAllDay = value == "1"; prefs.set(showAllDay, "allDay"); fetch()
        case "open": openCalendarApp()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(AgendaView(w: self, host: host)) }
}

struct AgendaView: View {
    @ObservedObject var w: AgendaWidget
    @ObservedObject var host: HostState

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            Group {
                if w.granted == false { NoCalendarAccess() } else { content(ctx.date) }
            }
            .padding(host.size.padding)
        }
    }

    private func content(_ now: Date) -> some View {
        let room = host.size == .large ? 7 : 3
        let t = Array(w.today.prefix(room))
        let m = Array(w.tomorrow.prefix(max(0, room - t.count - 1)))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(now.formatted(.dateTime.weekday(.wide))).font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(Palette.red.1))
                Text(now.formatted(.dateTime.month(.wide).day())).font(.system(size: 13, weight: .semibold)).foregroundStyle(inkStrong)
                Spacer()
                Text(w.today.isEmpty ? "Free today" : "\(w.today.count) left").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(inkSoft)
                    .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            }
            .frame(height: 18)
            if t.isEmpty && m.isEmpty {
                Spacer()
                VStack(spacing: 4) {
                    Image(systemName: "sun.max").font(.system(size: 20)).foregroundStyle(inkSoft)
                    Text("No more events today or tomorrow").font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ForEach(t) { row($0, now) }
                if !m.isEmpty {
                    Text("TOMORROW").font(.system(size: 9.5, weight: .bold)).foregroundStyle(inkFaint).padding(.top, 3)
                    ForEach(m) { row($0, now) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(_ e: DayEvent, _ now: Date) -> some View {
        let live = !e.allDay && e.start <= now && e.end > now
        return HStack(spacing: 8) {
            Capsule().fill(Color(e.color)).frame(width: 3.5)
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
                Text(e.allDay ? "All day"
                     : e.start.formatted(date: .omitted, time: .shortened) + " – " + e.end.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(inkSoft).lineLimit(1)
            }
            Spacer(minLength: 4)
            if live {
                Text("NOW").font(.system(size: 9, weight: .heavy)).foregroundStyle(Color(e.color))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(Color(e.color).opacity(0.18)))
            } else if !e.allDay && Calendar.current.isDateInToday(e.start) && e.start > now {
                let mins = Int(e.start.timeIntervalSince(now) / 60)
                Text(mins < 60 ? "in \(mins)m" : "in \(mins / 60)h").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(inkSoft)
            }
        }
        .frame(height: 29)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(live ? 0.1 : 0.04)))
    }
}

// MARK: - Time Tracker

struct TrackedProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var hue: Double
}

@MainActor
final class TrackerWidget: ObservableObject, PackWidget {
    let id = "tracker"
    let sizes: [WidgetSize] = [.small, .medium, .large]
    let defaultSize = WidgetSize.medium
    let prefs = Prefs(id: "tracker")
    private var tick: Timer?

    @Published var projects: [TrackedProject] = []
    /// Seconds per project for today, keyed by project id. Resets at midnight.
    @Published var totals: [UUID: Double] = [:]
    @Published var runningID: UUID?
    @Published var runningSince: Date?
    @Published var now = Date()
    private var day = ""

    var controls: [HoverControl] {
        [HoverControl(symbol: "plus") { [weak self] in self?.addProject() }]
    }

    private static func dayKey(_ d: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    func start(_ host: HostState) {
        if let d = prefs.data("projects"), let p = try? JSONDecoder().decode([TrackedProject].self, from: d) {
            projects = p
        } else {
            projects = [TrackedProject(name: "Work", hue: 0.58), TrackedProject(name: "Learning", hue: 0.33),
                        TrackedProject(name: "Side Project", hue: 0.08)]
        }
        day = prefs.string("day", Self.dayKey())
        if let d = prefs.data("totals"), let t = try? JSONDecoder().decode([String: Double].self, from: d) {
            totals = Dictionary(uniqueKeysWithValues: t.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        }
        if let r = prefs.string("running"), let u = UUID(uuidString: r) {
            runningID = u
            runningSince = Date(timeIntervalSince1970: prefs.double("since", Date().timeIntervalSince1970))
        }
        rollDay()
        startTick()
    }

    func stop() { tick?.invalidate(); save() }

    /// Only ticks while something is running, and only once a second for the display.
    private func startTick() {
        tick?.invalidate()
        guard runningID != nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.now = Date(); self?.rollDay() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        tick = t
        now = Date()
    }

    private func rollDay() {
        let today = Self.dayKey()
        guard today != day else { return }
        // Midnight passed: credit the old day up to midnight, then start fresh.
        if let id = runningID, let s = runningSince {
            let midnight = Calendar.current.startOfDay(for: Date())
            totals[id, default: 0] += max(0, midnight.timeIntervalSince(s))
            runningSince = midnight
        }
        totals = [:]
        day = today
        save()
    }

    func seconds(_ p: TrackedProject) -> Double {
        var s = totals[p.id] ?? 0
        if p.id == runningID, let since = runningSince { s += max(0, now.timeIntervalSince(since)) }
        return s
    }

    var totalToday: Double { projects.reduce(0) { $0 + seconds($1) } }

    func toggle(_ p: TrackedProject) {
        let wasRunning = runningID == p.id
        if let id = runningID, let s = runningSince { totals[id, default: 0] += max(0, Date().timeIntervalSince(s)) }
        runningID = wasRunning ? nil : p.id
        runningSince = wasRunning ? nil : Date()
        save()
        startTick()
    }

    func stopAll() {
        if let p = projects.first(where: { $0.id == runningID }) { toggle(p) }
    }

    func addProject() {
        guard let name = Ask.text("New Project", "Track time spent on it, a click to start or stop.", placeholder: "Project"),
              !name.isEmpty else { return }
        let hues = [0.58, 0.33, 0.08, 0.83, 0.0, 0.5, 0.15, 0.7]
        projects.append(TrackedProject(name: name, hue: hues[projects.count % hues.count]))
        save()
    }

    private func save() {
        prefs.set(try? JSONEncoder().encode(projects), "projects")
        prefs.set(try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: totals.map { ($0.key.uuidString, $0.value) })), "totals")
        prefs.set(day, "day")
        prefs.set(runningID?.uuidString, "running")
        prefs.set(runningSince?.timeIntervalSince1970, "since")
    }

    func isInteractive(_ p: CGPoint, size: WidgetSize) -> Bool { p.y > size.padding + 22 }

    func hub(_ key: String, _ value: String) {
        switch key {
        case "add": addProject()
        case "stop": stopAll()
        case "remove":
            guard let pick = Ask.choice("Remove Project", "Its time today is removed too.", options: projects.map(\.name), selected: nil),
                  let p = projects.first(where: { $0.name == pick }) else { return }
            if runningID == p.id { toggle(p) }
            projects.removeAll { $0.id == p.id }; totals[p.id] = nil; save()
        case "resetToday":
            if let id = runningID { runningSince = Date(); _ = id }
            totals = [:]; save()
        default: break
        }
    }

    func view(_ host: HostState) -> AnyView { AnyView(TrackerView(w: self, host: host)) }
}

private func hms(_ s: Double, seconds: Bool = false) -> String {
    let t = Int(s)
    if seconds { return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60) }
    return t >= 3600 ? "\(t / 3600)h \(t / 60 % 60)m" : "\(t / 60)m"
}

struct TrackerView: View {
    @ObservedObject var w: TrackerWidget
    @ObservedObject var host: HostState

    var body: some View {
        Group {
            if host.size == .small { small } else { list }
        }
        .padding(host.size.padding)
    }

    private var small: some View {
        let running = w.projects.first { $0.id == w.runningID }
        let shown = running ?? w.projects.first
        return VStack(spacing: 6) {
            HStack {
                Image(systemName: "stopwatch").font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
                Text("Today " + hms(w.totalToday)).font(.system(size: 11, weight: .semibold)).foregroundStyle(inkSoft)
                Spacer()
            }
            .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
            Spacer(minLength: 0)
            if let p = shown {
                Text(hms(w.seconds(p), seconds: true)).font(rounded(30, .bold)).monospacedDigit().foregroundStyle(inkStrong)
                    .contentTransition(.numericText())
                Text(p.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hue: p.hue, saturation: 0.55, brightness: 1))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button { w.toggle(p) } label: {
                    Image(systemName: running != nil ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(inkStrong)
                        .frame(width: 54, height: 26)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 5) {
            WidgetHeader(symbol: "stopwatch", title: "Time Today", trailing: hms(w.totalToday), tint: Color(Palette.teal.0))
                .padding(.trailing, host.hovering ? Config.controlsWidth(1) + 4 : 0)
                .frame(height: 18)
            let room = host.size == .large ? 7 : 3
            ForEach(w.projects.prefix(room)) { p in row(p) }
            if host.size == .large && w.totalToday > 0 { breakdown.padding(.top, 4) }
            Spacer(minLength: 0)
        }
    }

    private func row(_ p: TrackedProject) -> some View {
        let on = p.id == w.runningID
        let tint = Color(hue: p.hue, saturation: 0.55, brightness: 1)
        return Button { w.toggle(p) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "pause.circle.fill" : "play.circle")
                    .font(.system(size: 17)).foregroundStyle(on ? tint : inkSoft)
                Text(p.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(inkStrong).lineLimit(1)
                Spacer()
                Text(hms(w.seconds(p), seconds: on)).font(rounded(12.5, on ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(on ? tint : inkSoft)
            }
            .padding(.horizontal, 8)
            .frame(height: host.size == .large ? 30 : 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? tint.opacity(0.16) : Color.white.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var breakdown: some View {
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(w.projects) { p in
                    let f = w.seconds(p) / max(1, w.totalToday)
                    if f > 0 {
                        RoundedRectangle(cornerRadius: 3).fill(Color(hue: p.hue, saturation: 0.55, brightness: 1))
                            .frame(width: max(3, (g.size.width - 2 * CGFloat(w.projects.count)) * f))
                    }
                }
            }
        }
        .frame(height: 8)
    }
}
