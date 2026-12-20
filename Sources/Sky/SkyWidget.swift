// SkyWidget — weather with a living sky, plus the sun's path and tonight's moon, on the macOS
// desktop. Same look and behaviour as the other widgets: native Liquid Glass edges, Apple's fixed
// widget sizes, grid snapping without overlapping, hidden in Mission Control.
//
// Weather: Open-Meteo (free, no account). Only your approximate location (rounded to ~10 km)
// is sent. The moon phase is calculated on your Mac.

import AppKit
import Combine
import CoreImage
import CoreLocation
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
    static let refreshMinutes = 15.0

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

/// "Live Sky" paints the sky for the current weather; the others are the shared themes,
/// with the weather effects (clouds, rain, snow, stars) floating over them.
enum Backdrop: String, CaseIterable {
    case sky = "Live Sky"
    case glass = "Liquid Glass", clearGlass = "Clear Glass"
    case dusk = "Dusk", ocean = "Ocean", mono = "Mono"

    var theme: Theme? {
        switch self {
        case .sky: return nil
        case .glass: return .glass
        case .clearGlass: return .clearGlass
        case .dusk: return .dusk
        case .ocean: return .ocean
        case .mono: return .mono
        }
    }
}

enum TempUnit: String, CaseIterable {
    case celsius = "Celsius (°C)", fahrenheit = "Fahrenheit (°F)"
    static var regional: TempUnit { Locale.current.measurementSystem == .us ? .fahrenheit : .celsius }
}

// MARK: - Weather data

/// What the sky is doing, in the terms the animation needs.
enum SkyKind: Equatable { case clear, partly, cloudy, fog, drizzle, rain, heavyRain, snow, storm }

struct WeatherCode {
    let code: Int

    var kind: SkyKind {
        switch code {
        case 0, 1: return .clear
        case 2: return .partly
        case 3: return .cloudy
        case 45, 48: return .fog
        case 51, 53, 55, 56, 57: return .drizzle
        case 65, 67, 82: return .heavyRain
        case 61, 63, 66, 80, 81: return .rain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .storm
        default: return .cloudy
        }
    }

    var text: String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly Clear"
        case 2: return "Partly Cloudy"
        case 3: return "Cloudy"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "Freezing Drizzle"
        case 61, 63: return "Rain"
        case 65: return "Heavy Rain"
        case 66, 67: return "Freezing Rain"
        case 71, 73, 75, 77: return "Snow"
        case 80, 81: return "Showers"
        case 82: return "Heavy Showers"
        case 85, 86: return "Snow Showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Thunderstorm, Hail"
        default: return "Cloudy"
        }
    }

    func symbol(day: Bool) -> String {
        switch kind {
        case .clear: return day ? "sun.max.fill" : "moon.stars.fill"
        case .partly: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: return "cloud.fill"
        case .fog: return "cloud.fog.fill"
        case .drizzle: return "cloud.drizzle.fill"
        case .rain: return "cloud.rain.fill"
        case .heavyRain: return "cloud.heavyrain.fill"
        case .snow: return "cloud.snow.fill"
        case .storm: return "cloud.bolt.rain.fill"
        }
    }
}

struct HourForecast: Identifiable {
    let time: Date
    let temp: Double
    let code: Int
    let rainChance: Int
    let isDay: Bool
    var id: Date { time }
}

struct DayForecast: Identifiable {
    let date: Date
    let code: Int
    let high: Double
    let low: Double
    let sunrise: Date
    let sunset: Date
    var id: Date { date }
}

struct Forecast {
    let temp: Double
    let feelsLike: Double
    let code: Int
    let isDay: Bool
    let wind: Double
    let humidity: Int
    let hours: [HourForecast]      // from the current hour on
    let days: [DayForecast]        // today first
    let timeZone: TimeZone
    let fetched: Date
}

/// Open-Meteo's response, decoded loosely.
private struct OMResponse: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let apparent_temperature: Double
        let weather_code: Int
        let is_day: Int
        let wind_speed_10m: Double
        let relative_humidity_2m: Int
    }
    struct Hourly: Decodable {
        let time: [String]
        let temperature_2m: [Double]
        let weather_code: [Int]
        let precipitation_probability: [Int?]
        let is_day: [Int]
    }
    struct Daily: Decodable {
        let time: [String]
        let weather_code: [Int]
        let temperature_2m_max: [Double]
        let temperature_2m_min: [Double]
        let sunrise: [String]
        let sunset: [String]
    }
    let utc_offset_seconds: Int
    let current: Current
    let hourly: Hourly
    let daily: Daily
}

enum OpenMeteo {
    static func url(lat: Double, lon: Double, unit: TempUnit) -> URL {
        // Rounded to one decimal place (~10 km): plenty for weather, and no more precise than that.
        let la = (lat * 10).rounded() / 10, lo = (lon * 10).rounded() / 10
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(la)),
            .init(name: "longitude", value: String(lo)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m,relative_humidity_2m"),
            .init(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability,is_day"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "6"),
            .init(name: "temperature_unit", value: unit == .fahrenheit ? "fahrenheit" : "celsius"),
            .init(name: "wind_speed_unit", value: unit == .fahrenheit ? "mph" : "kmh"),
        ]
        return c.url!
    }

    static func decode(_ data: Data) throws -> Forecast {
        let r = try JSONDecoder().decode(OMResponse.self, from: data)
        let tz = TimeZone(secondsFromGMT: r.utc_offset_seconds) ?? .current
        let full = DateFormatter(); full.timeZone = tz; full.dateFormat = "yyyy-MM-dd'T'HH:mm"
        full.locale = Locale(identifier: "en_US_POSIX")
        let day = DateFormatter(); day.timeZone = tz; day.dateFormat = "yyyy-MM-dd"
        day.locale = Locale(identifier: "en_US_POSIX")

        let nowHour = Date().addingTimeInterval(-3599)
        var hours: [HourForecast] = []
        for i in r.hourly.time.indices {
            guard let t = full.date(from: r.hourly.time[i]), t >= nowHour else { continue }
            hours.append(HourForecast(time: t, temp: r.hourly.temperature_2m[i], code: r.hourly.weather_code[i],
                                      rainChance: r.hourly.precipitation_probability[i] ?? 0,
                                      isDay: r.hourly.is_day[i] == 1))
            if hours.count >= 24 { break }
        }
        var days: [DayForecast] = []
        for i in r.daily.time.indices {
            guard let d = day.date(from: r.daily.time[i]),
                  let rise = full.date(from: r.daily.sunrise[i]),
                  let set = full.date(from: r.daily.sunset[i]) else { continue }
            days.append(DayForecast(date: d, code: r.daily.weather_code[i], high: r.daily.temperature_2m_max[i],
                                    low: r.daily.temperature_2m_min[i], sunrise: rise, sunset: set))
        }
        let c = r.current
        return Forecast(temp: c.temperature_2m, feelsLike: c.apparent_temperature, code: c.weather_code,
                        isDay: c.is_day == 1, wind: c.wind_speed_10m, humidity: c.relative_humidity_2m,
                        hours: hours, days: days, timeZone: tz, fetched: Date())
    }
}

// MARK: - Moon

/// The moon's phase for a moment, calculated locally (accurate to a few hours).
struct MoonPhase {
    let phase: Double            // 0 = new, 0.25 = first quarter, 0.5 = full, 0.75 = last quarter
    let illumination: Double     // 0…1

    init(_ date: Date) {
        let synodic = 29.530588853
        let reference = Date(timeIntervalSince1970: 947_182_440)       // new moon, 6 Jan 2000 18:14 UTC
        var p = (date.timeIntervalSince(reference) / 86_400 / synodic).truncatingRemainder(dividingBy: 1)
        if p < 0 { p += 1 }
        phase = p
        illumination = (1 - cos(2 * .pi * p)) / 2
    }

    var name: String {
        switch phase {
        case ..<0.034: return "New Moon"
        case ..<0.216: return "Waxing Crescent"
        case ..<0.284: return "First Quarter"
        case ..<0.466: return "Waxing Gibbous"
        case ..<0.534: return "Full Moon"
        case ..<0.716: return "Waning Gibbous"
        case ..<0.784: return "Last Quarter"
        case ..<0.966: return "Waning Crescent"
        default: return "New Moon"
        }
    }

    /// Days until the next full moon.
    var daysToFull: Int {
        let d = ((0.5 - phase + 1).truncatingRemainder(dividingBy: 1)) * 29.530588853
        return Int(d.rounded())
    }
}

// MARK: - Weather store

/// Finds where you are, fetches the forecast every 15 minutes, and remembers the last one.
@MainActor
final class WeatherStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Status: Equatable { case loading, ready, needsLocation, offline }

    @Published private(set) var forecast: Forecast?
    @Published private(set) var status: Status = .loading
    @Published private(set) var place: String?
    @Published private(set) var latitude: Double?
    var unit: TempUnit = loadPref("tempUnit", TempUnit.regional) {
        didSet { UserDefaults.standard.set(unit.rawValue, forKey: "tempUnit"); refresh() }
    }

    private let manager = CLLocationManager()
    private var coordinate: CLLocationCoordinate2D?
    private var timer: Timer?
    private var fetching = false

    /// A city typed in the menu wins over the Mac's location.
    private var manual: (lat: Double, lon: Double, name: String)? {
        let d = UserDefaults.standard
        guard let name = d.string(forKey: "manualName") else { return nil }
        return (d.double(forKey: "manualLat"), d.double(forKey: "manualLon"), name)
    }
    var usesManualLocation: Bool { manual != nil }

    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        locate()
        let t = Timer(timeInterval: Config.refreshMinutes * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func locate() {
        if let m = manual {
            coordinate = CLLocationCoordinate2D(latitude: m.lat, longitude: m.lon)
            latitude = m.lat
            place = m.name
            refresh()
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: status = .needsLocation
        default: manager.requestLocation()
        }
    }

    /// Fetch now (also when coming back from sleep).
    func refresh() {
        guard let c = coordinate, !fetching else { return }
        fetching = true
        let url = OpenMeteo.url(lat: c.latitude, lon: c.longitude, unit: unit)
        Task { @MainActor in
            defer { fetching = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                forecast = try OpenMeteo.decode(data)
                status = .ready
            } catch {
                status = forecast == nil ? .offline : .ready     // keep showing the last forecast
            }
        }
    }

    func setManual(name: String, lat: Double, lon: Double) {
        let d = UserDefaults.standard
        d.set(name, forKey: "manualName"); d.set(lat, forKey: "manualLat"); d.set(lon, forKey: "manualLon")
        locate()
    }

    func useCurrentLocation() {
        let d = UserDefaults.standard
        for k in ["manualName", "manualLat", "manualLon"] { d.removeObject(forKey: k) }
        place = nil
        locate()
    }

    // MARK: CLLocationManagerDelegate (delivered on the main thread)

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated {
            guard manual == nil else { return }
            switch m.authorizationStatus {
            case .authorized, .authorizedAlways: m.requestLocation()
            case .denied, .restricted: if coordinate == nil { status = .needsLocation }
            default: break
            }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            guard manual == nil, let loc = locations.last else { return }
            let moved = coordinate.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: loc) > 3000 } ?? true
            coordinate = loc.coordinate
            latitude = loc.coordinate.latitude
            if moved || forecast == nil { refresh() }
            // Place name from Apple's geocoder (on Apple's servers, like Maps).
            CLGeocoder().reverseGeocodeLocation(loc) { [weak self] marks, _ in
                let name = marks?.first.flatMap { $0.locality ?? $0.subAdministrativeArea ?? $0.administrativeArea }
                DispatchQueue.main.async { MainActor.assumeIsolated { if let name { self?.place = name } } }
            }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            // Not knowing where we are isn't a network problem: ask for a city instead of
            // blaming the weather service (which hasn't even been asked yet).
            if coordinate == nil && manual == nil { status = .needsLocation }
        }
    }
}

// MARK: - The living sky (Core Animation, runs on the GPU)

struct SkyCondition: Equatable {
    let kind: SkyKind
    let isDay: Bool
    let golden: Bool              // within ~45 minutes of sunrise or sunset
}

/// Sky gradient, sun glow, twinkling stars, drifting clouds, fog, rain, snow and lightning.
/// Everything here is a Core Animation layer animation, so it costs almost no CPU, and none of it
/// makes SwiftUI redraw the card.
@MainActor
final class SkyView: NSView {
    private let gradient = CAGradientLayer()
    private let glow = CAGradientLayer()
    private let stars = CALayer()
    private let clouds = CALayer()
    private let fog = CALayer()
    private let rain = CAEmitterLayer()
    private let snow = CAEmitterLayer()
    private let flash = CALayer()
    private let scrim = CAGradientLayer()
    private var condition: SkyCondition?
    private var builtSize: CGSize = .zero

    var showsGradient = true { didSet { gradient.isHidden = !showsGradient; scrim.isHidden = !showsGradient } }
    var paused = false { didSet { if paused != oldValue { setPaused(paused) } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        for l in [gradient, glow, stars, clouds, fog, rain, snow, flash, scrim] as [CALayer] { layer?.addSublayer(l) }
        glow.type = .radial
        flash.backgroundColor = NSColor.white.cgColor
        flash.opacity = 0
        // Darkens the bottom a touch so the text always reads.
        scrim.colors = [NSColor.black.withAlphaComponent(0.28).cgColor, NSColor.clear.cgColor]
        scrim.startPoint = CGPoint(x: 0.5, y: 0); scrim.endPoint = CGPoint(x: 0.5, y: 0.6)
        rain.emitterShape = .line
        snow.emitterShape = .line
        rain.birthRate = 0; snow.birthRate = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ c: SkyCondition) {
        guard c != condition else { return }
        condition = c
        rebuild()
    }

    override func layout() {
        super.layout()
        guard bounds.size != builtSize else { return }
        builtSize = bounds.size
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [gradient, stars, clouds, fog, flash, scrim] as [CALayer] { l.frame = bounds }
        let w = bounds.width, h = bounds.height
        glow.frame = CGRect(x: w * 0.55 - h * 0.6, y: h * 0.45 - h * 0.6, width: h * 1.4, height: h * 1.4)
        for e in [rain, snow] {
            e.frame = bounds
            e.emitterPosition = CGPoint(x: w / 2, y: h + 8)      // just above the top edge (layers are y-up)
            e.emitterSize = CGSize(width: w * 1.3, height: 1)
        }
        CATransaction.commit()
        rebuild()
    }

    // MARK: Building the scene

    private func rebuild() {
        guard let c = condition, bounds.width > 10 else { return }
        let w = bounds.width, h = bounds.height
        let scale = window?.backingScaleFactor ?? 2

        // Sky colours: muted and deep, so soft grey text stays readable on every one.
        let (top, bottom) = SkyView.colors(c)
        let anim = CABasicAnimation(keyPath: "colors")
        anim.fromValue = gradient.colors
        anim.duration = 1.5
        gradient.colors = [top.cgColor, bottom.cgColor]
        gradient.startPoint = CGPoint(x: 0.3, y: 1); gradient.endPoint = CGPoint(x: 0.7, y: 0)
        gradient.add(anim, forKey: "colors")

        // Sun glow: a warm, slowly breathing light in the upper right.
        let sunny = c.isDay && (c.kind == .clear || c.kind == .partly)
        glow.removeAllAnimations()
        glow.isHidden = !sunny
        if sunny {
            let warm = c.golden ? NSColor(srgbRed: 1, green: 0.62, blue: 0.35, alpha: 0.55)
                                : NSColor(srgbRed: 1, green: 0.93, blue: 0.7, alpha: 0.42)
            glow.colors = [warm.cgColor, warm.withAlphaComponent(0).cgColor]
            glow.startPoint = CGPoint(x: 0.5, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 1)
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.7; breathe.toValue = 1
            breathe.duration = 6; breathe.autoreverses = true; breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(breathe, forKey: "breathe")
        }

        // Stars: clear or partly cloudy nights.
        stars.sublayers?.forEach { $0.removeFromSuperlayer() }
        if !c.isDay && (c.kind == .clear || c.kind == .partly) {
            var rng = SeededRandom(seed: 7)
            let count = Int(w * h / 2600)
            for _ in 0..<count {
                let s = CGFloat(rng.next(0.8, 2.0))
                let star = CALayer()
                star.frame = CGRect(x: CGFloat(rng.next(0, Double(w))), y: CGFloat(rng.next(Double(h) * 0.3, Double(h))),
                                    width: s, height: s)
                star.cornerRadius = s / 2
                star.backgroundColor = NSColor.white.cgColor
                star.opacity = Float(rng.next(0.25, 0.8))
                let tw = CABasicAnimation(keyPath: "opacity")
                tw.fromValue = star.opacity; tw.toValue = Float(rng.next(0.05, 0.3))
                tw.duration = rng.next(1.8, 4.5); tw.autoreverses = true; tw.repeatCount = .infinity
                tw.timeOffset = rng.next(0, 4)
                star.add(tw, forKey: "twinkle")
                stars.addSublayer(star)
            }
        }

        // Clouds drifting slowly across.
        clouds.sublayers?.forEach { $0.removeFromSuperlayer() }
        let cloudCount: Int, cloudAlpha: Double, dark: Bool
        switch c.kind {
        case .clear: cloudCount = 0; cloudAlpha = 0; dark = false
        case .partly: cloudCount = 3; cloudAlpha = 0.3; dark = false
        case .cloudy, .fog: cloudCount = 5; cloudAlpha = 0.32; dark = false
        case .snow: cloudCount = 4; cloudAlpha = 0.3; dark = false
        case .drizzle, .rain, .heavyRain, .storm: cloudCount = 5; cloudAlpha = 0.42; dark = true
        }
        var rng = SeededRandom(seed: 3)
        for i in 0..<cloudCount {
            let cw = min(w * CGFloat(rng.next(0.4, 0.62)), h * 1.4), ch = cw * 0.43
            let cloud = CALayer()
            cloud.contents = dark ? SkyImages.darkCloud : SkyImages.cloud
            cloud.contentsGravity = .resize
            cloud.bounds = CGRect(x: 0, y: 0, width: cw, height: ch)
            let y = h * CGFloat(rng.next(0.62, 1.0))
            cloud.position = CGPoint(x: -cw / 2, y: y)
            cloud.opacity = Float(cloudAlpha * rng.next(0.6, 1.0) * (c.isDay ? 1 : 0.55))
            let drift = CABasicAnimation(keyPath: "position.x")
            drift.fromValue = -cw / 2; drift.toValue = w + cw / 2
            drift.duration = rng.next(80, 150) * Double(max(1, w / 344))
            drift.repeatCount = .infinity
            drift.timeOffset = drift.duration * (Double(i) / Double(cloudCount) + rng.next(0, 0.15))
            cloud.add(drift, forKey: "drift")
            clouds.addSublayer(cloud)
        }

        // Fog: two wide, soft bands drifting in opposite directions.
        fog.sublayers?.forEach { $0.removeFromSuperlayer() }
        if c.kind == .fog {
            for (i, y) in [h * 0.35, h * 0.12].enumerated() {
                let band = CALayer()
                band.contents = SkyImages.fogBand
                band.contentsGravity = .resize
                band.bounds = CGRect(x: 0, y: 0, width: w * 2, height: h * 0.5)
                band.position = CGPoint(x: w / 2, y: y)
                band.opacity = 0.55
                let drift = CABasicAnimation(keyPath: "position.x")
                drift.fromValue = i == 0 ? w * 0.2 : w * 0.8
                drift.toValue = i == 0 ? w * 0.8 : w * 0.2
                drift.duration = 40; drift.autoreverses = true; drift.repeatCount = .infinity
                drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                band.add(drift, forKey: "drift")
                fog.addSublayer(band)
            }
        }

        // Rain and snow.
        let widthFactor = Float(w / 344)
        let raining: Float
        switch c.kind {
        case .drizzle: raining = 50
        case .rain: raining = 120
        case .heavyRain, .storm: raining = 230
        default: raining = 0
        }
        if raining > 0 {
            let cell = CAEmitterCell()
            cell.contents = SkyImages.drop
            cell.birthRate = raining * widthFactor
            cell.lifetime = 1.4
            cell.velocity = c.kind == .drizzle ? 260 : 420
            cell.velocityRange = 80
            cell.emissionLongitude = 0.12                     // down (y-up layers), slightly slanted
            cell.scale = c.kind == .drizzle ? 0.35 : 0.5
            cell.scaleRange = 0.15
            cell.alphaRange = 0.3
            cell.color = NSColor.white.withAlphaComponent(c.kind == .drizzle ? 0.25 : 0.36).cgColor
            rain.emitterCells = [cell]
            rain.birthRate = 1
        } else {
            rain.birthRate = 0
            rain.emitterCells = nil
        }
        if c.kind == .snow {
            let cell = CAEmitterCell()
            cell.contents = SkyImages.flake
            cell.birthRate = 22 * widthFactor
            cell.lifetime = 14
            cell.velocity = 34; cell.velocityRange = 16
            cell.yAcceleration = -4
            cell.emissionLongitude = 0; cell.emissionRange = .pi / 5
            cell.spin = 0.4; cell.spinRange = 1
            cell.scale = 0.45; cell.scaleRange = 0.3
            cell.alphaRange = 0.4
            cell.color = NSColor.white.withAlphaComponent(0.85).cgColor
            snow.emitterCells = [cell]
            snow.birthRate = 1
        } else {
            snow.birthRate = 0
            snow.emitterCells = nil
        }

        // Lightning: an occasional soft double flash.
        flash.removeAllAnimations()
        if c.kind == .storm {
            let f = CAKeyframeAnimation(keyPath: "opacity")
            f.values = [0, 0, 0.32, 0.04, 0.22, 0, 0]
            f.keyTimes = [0, 0.7, 0.72, 0.74, 0.76, 0.8, 1]
            f.duration = 9; f.repeatCount = .infinity
            flash.add(f, forKey: "flash")
        }

        for l in [stars, clouds, fog] { l.contentsScale = scale }
        if paused { setPaused(true) }
    }

    /// Freezes every animation while the widget is covered (and resumes where it left off).
    private func setPaused(_ on: Bool) {
        guard let l = layer else { return }
        if on {
            let t = l.convertTime(CACurrentMediaTime(), from: nil)
            l.speed = 0
            l.timeOffset = t
        } else {
            let pausedAt = l.timeOffset
            l.speed = 1
            l.timeOffset = 0
            l.beginTime = 0
            l.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - pausedAt
        }
    }

    static func colors(_ c: SkyCondition) -> (NSColor, NSColor) {
        func hex(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                    blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        switch (c.isDay, c.kind) {
        case (true, .clear), (true, .partly):
            return c.golden ? (hex(0x34407A), hex(0xC9784F)) : (hex(0x245A9E), hex(0x5C8FC4))
        case (true, .cloudy), (true, .fog): return (hex(0x4A5A70), hex(0x76869A))
        case (true, .snow): return (hex(0x5F7088), hex(0x95A4B6))
        case (true, .storm): return (hex(0x232A36), hex(0x434B5A))
        case (true, _): return (hex(0x36414F), hex(0x5A6574))
        case (false, .clear), (false, .partly): return (hex(0x060A1C), hex(0x1C2548))
        case (false, .storm): return (hex(0x0D1018), hex(0x232835))
        case (false, _): return (hex(0x0E131E), hex(0x262D3B))
        }
    }
}

/// Small images for the sky, drawn once.
@MainActor
enum SkyImages {
    static let cloud: CGImage = makeCloud(dark: false)
    static let darkCloud: CGImage = makeCloud(dark: true)
    static let drop: CGImage = {
        draw(CGSize(width: 3, height: 34)) { ctx, s in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.cgColor] as CFArray,
                               locations: [0, 1])!
            ctx.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: s), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.clip()
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: s.height), end: .zero, options: [])
        }
    }()
    static let flake: CGImage = {
        draw(CGSize(width: 14, height: 14)) { ctx, s in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                               locations: [0.2, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: 7, y: 7), startRadius: 0,
                                   endCenter: CGPoint(x: 7, y: 7), endRadius: 7, options: [])
        }
    }()
    static let fogBand: CGImage = {
        draw(CGSize(width: 400, height: 100)) { ctx, s in
            for i in 0..<9 {
                let x = CGFloat(i) * 50 - 20, w: CGFloat = 140
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [NSColor.white.withAlphaComponent(0.35).cgColor,
                                            NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: x + w / 2, y: 50), startRadius: 0,
                                       endCenter: CGPoint(x: x + w / 2, y: 50), endRadius: w / 2, options: [])
            }
        }
    }()

    private static func makeCloud(dark: Bool) -> CGImage {
        // Puffs sit well inside the image, so the blur fades out to nothing before the edges.
        let base = draw(CGSize(width: 440, height: 190)) { ctx, _ in
            let puffs: [(CGFloat, CGFloat, CGFloat)] = [(130, 78, 40), (180, 96, 52), (245, 92, 48), (305, 78, 36),
                                                         (215, 70, 44), (160, 68, 34), (275, 68, 36)]
            let tone: CGFloat = dark ? 0.62 : 1
            ctx.setFillColor(NSColor(white: tone, alpha: 1).cgColor)
            for (x, y, r) in puffs { ctx.fillEllipse(in: CGRect(x: x - r, y: y - r * 0.85, width: r * 2, height: r * 1.7)) }
        }
        // Soften the edges once, so the drifting cloud is just a cheap image.
        let ci = CIImage(cgImage: base)
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 14])
            .cropped(to: CGRect(x: 0, y: 0, width: 440, height: 190))
        return CIContext().createCGImage(ci, from: ci.extent) ?? base
    }

    private static func draw(_ size: CGSize, _ body: (CGContext, CGSize) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        body(ctx, size)
        return ctx.makeImage()!
    }
}

/// Repeatable randomness, so the stars and clouds don't jump around each time the sky is rebuilt.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next(_ lo: Double, _ hi: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return lo + (hi - lo) * Double(state >> 11) / Double(1 << 53)
    }
}

struct SkyBackdrop: NSViewRepresentable {
    let condition: SkyCondition
    let showsGradient: Bool
    let paused: Bool

    func makeNSView(context: Context) -> SkyView {
        let v = SkyView()
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: SkyView, context: Context) {
        v.showsGradient = showsGradient
        v.apply(condition)
        v.paused = paused
    }
}

// MARK: - Sun and moon drawings

/// The moon as it looks tonight: lit side shaded like a sphere, faint maria, and a dim earthshine
/// on the dark side. Mirrored in the southern hemisphere.
struct MoonDisc: View {
    let phase: MoonPhase
    var southern = false

    var body: some View {
        Canvas { gc, size in
            let d = min(size.width, size.height) - 2
            let r = d / 2
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let disc = CGRect(x: c.x - r, y: c.y - r, width: d, height: d)

            // The dark side's faint earthshine.
            gc.fill(Path(ellipseIn: disc), with: .color(.white.opacity(0.08)))

            // The lit part: a half circle plus the terminator's half ellipse.
            let p = phase.phase
            let k = CGFloat(cos(2 * .pi * p))
            let waxing = p < 0.5
            var lit = Path()
            let steps = 48
            for i in 0...steps {                                   // outer edge, top to bottom
                let t = -Double.pi / 2 + Double.pi * Double(i) / Double(steps)
                let x = waxing ? c.x + r * CGFloat(cos(t)) : c.x - r * CGFloat(cos(t))
                let pt = CGPoint(x: x, y: c.y + r * CGFloat(sin(t)))
                if i == 0 { lit.move(to: pt) } else { lit.addLine(to: pt) }
            }
            for i in 0...steps {                                   // terminator, bottom to top
                let t = Double.pi / 2 - Double.pi * Double(i) / Double(steps)
                let x = waxing ? c.x + k * r * CGFloat(cos(t)) : c.x - k * r * CGFloat(cos(t))
                lit.addLine(to: CGPoint(x: x, y: c.y + r * CGFloat(sin(t))))
            }
            lit.closeSubpath()
            if southern { lit = lit.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * c.x, ty: 0)) }

            var g = gc
            g.clip(to: lit)
            g.fill(Path(ellipseIn: disc), with: .radialGradient(
                Gradient(colors: [Color(red: 0.95, green: 0.94, blue: 0.90), Color(red: 0.74, green: 0.73, blue: 0.70)]),
                center: CGPoint(x: c.x - r * 0.25, y: c.y - r * 0.3), startRadius: 0, endRadius: r * 1.25))
            // Maria: the moon's darker "seas", soft and faint.
            g.addFilter(.blur(radius: r * 0.07))
            let maria: [(CGFloat, CGFloat, CGFloat)] = [(-0.22, -0.28, 0.26), (0.18, -0.12, 0.22), (-0.05, 0.12, 0.3),
                                                         (0.3, 0.3, 0.16), (-0.35, 0.25, 0.14), (0.05, -0.45, 0.12)]
            for (dx, dy, rr) in maria {
                let m = CGRect(x: c.x + dx * r - rr * r, y: c.y + dy * r - rr * r, width: rr * r * 2, height: rr * r * 2)
                g.fill(Path(ellipseIn: m), with: .color(Color(red: 0.42, green: 0.42, blue: 0.45).opacity(0.3)))
            }
        }
    }
}

/// The sun's path across the day: sunrise on the left, sunset on the right, the sun where it is now.
struct SunArc: View {
    let sunrise: Date
    let sunset: Date
    let now: Date
    let k: CGFloat

    var body: some View {
        Canvas { gc, size in
            let w = size.width, h = size.height
            let base = h - 2, top: CGFloat = 8 * k
            let left = CGPoint(x: 6, y: base), right = CGPoint(x: w - 6, y: base)
            func point(_ f: CGFloat) -> CGPoint {               // along a half-ellipse
                let a = Double.pi * (1 - Double(f))
                return CGPoint(x: (left.x + right.x) / 2 + (right.x - left.x) / 2 * CGFloat(cos(a)),
                               y: base - (base - top) * CGFloat(sin(a)))
            }
            var arc = Path()
            for i in 0...60 { let p = point(CGFloat(i) / 60); if i == 0 { arc.move(to: p) } else { arc.addLine(to: p) } }

            // Horizon
            var horizon = Path(); horizon.move(to: CGPoint(x: 0, y: base)); horizon.addLine(to: CGPoint(x: w, y: base))
            gc.stroke(horizon, with: .color(Ink.tone.opacity(0.22)), lineWidth: 1)

            let span = sunset.timeIntervalSince(sunrise)
            let f = CGFloat(max(0, min(1, now.timeIntervalSince(sunrise) / max(1, span))))
            let daytime = now >= sunrise && now <= sunset
            gc.stroke(arc, with: .color(Ink.tone.opacity(0.28)),
                      style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [3, 4]))
            if daytime {
                var done = Path()
                for i in 0...60 {
                    let p = point(f * CGFloat(i) / 60)
                    if i == 0 { done.move(to: p) } else { done.addLine(to: p) }
                }
                gc.stroke(done, with: .linearGradient(Gradient(colors: [Color.orange.opacity(0.5), Color.yellow.opacity(0.9)]),
                                                     startPoint: left, endPoint: point(f)),
                          style: StrokeStyle(lineWidth: 2, lineCap: .round))
                let s = point(f), r = 6 * k
                gc.fill(Path(ellipseIn: CGRect(x: s.x - r * 2.6, y: s.y - r * 2.6, width: r * 5.2, height: r * 5.2)),
                        with: .radialGradient(Gradient(colors: [Color.yellow.opacity(0.45), .clear]),
                                              center: s, startRadius: 0, endRadius: r * 2.6))
                gc.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)),
                        with: .color(Color(red: 1, green: 0.88, blue: 0.45)))
            }
            for p in [left, right] {
                gc.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)),
                        with: .color(Ink.tone.opacity(0.5)))
            }
        }
    }
}

// MARK: - Text pieces

let inkStrong = Ink.tone.opacity(0.92)
let inkSoft = Ink.tone.opacity(0.6)

func deg(_ v: Double) -> String { "\(Int(v.rounded()))°" }

func clock(_ d: Date, _ tz: TimeZone) -> String {
    let f = DateFormatter()
    f.timeZone = tz
    f.setLocalizedDateFormatFromTemplate("jmm")
    return f.string(from: d)
}

func hourLabel(_ d: Date, _ tz: TimeZone) -> String {
    let f = DateFormatter()
    f.timeZone = tz
    f.setLocalizedDateFormatFromTemplate("j")
    return f.string(from: d).replacingOccurrences(of: " ", with: "")
}

func weatherSymbol(_ name: String, size: CGFloat) -> some View {
    Image(systemName: name)
        .symbolRenderingMode(.multicolor)
        .font(.system(size: size, weight: .medium))
        .frame(height: size * 1.15)
}

struct CurrentBlock: View {
    let f: Forecast
    let place: String?
    let tempSize: CGFloat
    var showsDetails = false

    var body: some View {
        let today = f.days.first
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(place ?? "Here")
                    .font(.system(size: max(12, tempSize * 0.27), weight: .semibold))
                    .foregroundStyle(inkStrong)
                    .lineLimit(1)
                Image(systemName: "location.fill")
                    .font(.system(size: max(8, tempSize * 0.17)))
                    .foregroundStyle(inkSoft)
            }
            Text(deg(f.temp))
                .font(.system(size: tempSize, weight: .regular))
                .foregroundStyle(inkStrong)
                .padding(.vertical, -tempSize * 0.08)
            weatherSymbol(WeatherCode(code: f.code).symbol(day: f.isDay), size: tempSize * 0.32)
            Text(WeatherCode(code: f.code).text)
                .font(.system(size: max(11, tempSize * 0.25), weight: .medium))
                .foregroundStyle(inkStrong)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let t = today {
                Text("H:\(deg(t.high))  L:\(deg(t.low))")
                    .font(.system(size: max(11, tempSize * 0.24), weight: .medium))
                    .foregroundStyle(inkSoft)
                    .lineLimit(1)
            }
            if showsDetails {
                VStack(alignment: .leading, spacing: 3) {
                    detail("thermometer.medium", "Feels like \(deg(f.feelsLike))")
                    detail("wind", "\(Int(f.wind.rounded())) \(UserDefaults.standard.string(forKey: "tempUnit") == TempUnit.fahrenheit.rawValue ? "mph" : "km/h")")
                    detail("humidity.fill", "\(f.humidity)%")
                }
                .padding(.top, 8)
            }
        }
    }

    private func detail(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 14)
            Text(text).font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(inkSoft)
    }
}

struct HourlyStrip: View {
    let f: Forecast
    let count: Int
    let k: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(f.hours.prefix(count).enumerated()), id: \.element.id) { i, h in
                VStack(spacing: 4 * k) {
                    Text(i == 0 ? "Now" : hourLabel(h.time, f.timeZone))
                        .font(.system(size: 11 * k + 1, weight: .semibold))
                        .foregroundStyle(inkSoft)
                        .lineLimit(1)
                    weatherSymbol(WeatherCode(code: h.code).symbol(day: h.isDay), size: 17 * k + 2)
                    Text(h.rainChance >= 30 ? "\(h.rainChance)%" : " ")
                        .font(.system(size: 9 * k + 1, weight: .bold))
                        .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1).opacity(0.9))
                    Text(deg(h.temp))
                        .font(.system(size: 14 * k + 1, weight: .medium))
                        .foregroundStyle(inkStrong)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct SunPanel: View {
    let day: DayForecast
    let now: Date
    let tz: TimeZone
    let k: CGFloat

    var body: some View {
        let daytime = now >= day.sunrise && now <= day.sunset
        VStack(alignment: .leading, spacing: 4 * k) {
            HStack(spacing: 5) {
                Image(systemName: daytime ? "sun.max.fill" : "sunrise.fill").symbolRenderingMode(.multicolor)
                Text(caption(daytime)).lineLimit(1)
            }
            .font(.system(size: 10.5 * k + 1, weight: .semibold))
            .foregroundStyle(inkSoft)
            SunArc(sunrise: day.sunrise, sunset: day.sunset, now: now, k: k)
            HStack {
                Label(clock(day.sunrise, tz), systemImage: "sunrise.fill")
                Spacer(minLength: 4)
                Label(clock(day.sunset, tz), systemImage: "sunset.fill")
            }
            .labelStyle(TightLabel())
            .lineLimit(1)
            .font(.system(size: 11 * k + 1, weight: .medium))
            .foregroundStyle(inkStrong)
        }
    }

    private func caption(_ daytime: Bool) -> String {
        let length = day.sunset.timeIntervalSince(day.sunrise)
        if daytime { return "\(duration(length)) of daylight" }
        if now < day.sunrise { return "Sunrise in \(duration(day.sunrise.timeIntervalSince(now)))" }
        return "Sun set \(duration(now.timeIntervalSince(day.sunset))) ago"
    }

    private func duration(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.symbolRenderingMode(.multicolor).font(.system(size: 10))
            configuration.title
        }
    }
}

struct MoonPanel: View {
    let now: Date
    let southern: Bool
    let k: CGFloat
    var compact = false

    var body: some View {
        let m = MoonPhase(now)
        HStack(spacing: 10 * k) {
            MoonDisc(phase: m, southern: southern)
                .frame(width: (compact ? 40 : 54) * k + 6, height: (compact ? 40 : 54) * k + 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.name)
                    .font(.system(size: 12.5 * k + 1, weight: .semibold))
                    .foregroundStyle(inkStrong)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("\(Int((m.illumination * 100).rounded()))% lit")
                    .font(.system(size: 11 * k + 1, weight: .medium))
                    .foregroundStyle(inkSoft)
                if !compact {
                    Text(m.daysToFull == 0 ? "Full moon tonight" : "Full in \(m.daysToFull) day\(m.daysToFull == 1 ? "" : "s")")
                        .font(.system(size: 11 * k + 1, weight: .medium))
                        .foregroundStyle(inkSoft)
                        .lineLimit(1)
                }
            }
        }
    }
}

struct DailyList: View {
    let f: Forecast
    let count: Int

    var body: some View {
        let lo = f.days.prefix(count).map(\.low).min() ?? 0
        let hi = f.days.prefix(count).map(\.high).max() ?? 1
        VStack(spacing: 6) {
            ForEach(Array(f.days.prefix(count).enumerated()), id: \.element.id) { i, d in
                HStack(spacing: 6) {
                    Text(i == 0 ? "Today" : dayName(d.date))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(inkStrong)
                        .frame(width: 42, alignment: .leading)
                    weatherSymbol(WeatherCode(code: d.code).symbol(day: true), size: 13).frame(width: 22)
                    Text(deg(d.low)).font(.system(size: 12, weight: .medium)).foregroundStyle(inkSoft)
                        .frame(width: 28, alignment: .trailing)
                    TempBar(lo: lo, hi: hi, dayLo: d.low, dayHi: d.high)
                        .frame(height: 4)
                    Text(deg(d.high)).font(.system(size: 12, weight: .medium)).foregroundStyle(inkStrong)
                        .frame(width: 28, alignment: .leading)
                }
            }
        }
    }

    private func dayName(_ d: Date) -> String {
        let f = DateFormatter(); f.timeZone = self.f.timeZone; f.setLocalizedDateFormatFromTemplate("EEE")
        return f.string(from: d)
    }
}

/// The range bar from the Weather app: where this day's low–high sits within the week's.
struct TempBar: View {
    let lo: Double, hi: Double, dayLo: Double, dayHi: Double
    var body: some View {
        GeometryReader { g in
            let span = max(1, hi - lo)
            let x0 = g.size.width * CGFloat((dayLo - lo) / span)
            let x1 = g.size.width * CGFloat((dayHi - lo) / span)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.8, blue: 0.95), Color(red: 1, green: 0.78, blue: 0.35)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, x1 - x0))
                    .offset(x: x0)
            }
        }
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
    @Published var backdrop: Backdrop = loadPref("backdrop", Backdrop.sky) {
        didSet { UserDefaults.standard.set(backdrop.rawValue, forKey: "backdrop") }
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

struct SkyWidgetView: View {
    @ObservedObject var state: WidgetState
    @ObservedObject var weather: WeatherStore

    var body: some View {
        let k = state.size.k
        let shape = RoundedRectangle(cornerRadius: Config.cornerRadius, style: .continuous)

        TimelineView(.everyMinute) { ctx in
            let now = ctx.date
            ZStack {
                background(now)
                PointerSheen(pointer: state.pointer, visible: state.hovering, radius: 240 * k)
                Group {
                    if let f = weather.forecast {
                        layout(f, now)
                    } else {
                        placeholder
                    }
                }
                .padding(state.size.padding)
                .id(state.size)
                .transition(.opacity)
            }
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

    private func condition(_ now: Date) -> SkyCondition {
        guard let f = weather.forecast else { return SkyCondition(kind: .partly, isDay: true, golden: false) }
        var golden = false
        if let d = f.days.first {
            golden = min(abs(now.timeIntervalSince(d.sunrise)), abs(now.timeIntervalSince(d.sunset))) < 45 * 60
        }
        return SkyCondition(kind: WeatherCode(code: f.code).kind, isDay: f.isDay, golden: golden)
    }

    @ViewBuilder private func background(_ now: Date) -> some View {
        if let theme = state.backdrop.theme {
            if theme.isGlass {
                NativeGlass(cornerRadius: Config.cornerRadius, clear: theme == .clearGlass, tint: state.glassTint)
            } else {
                FlowingBackground(colors: theme.colors, paused: state.paused)
                RadialGradient(colors: [.clear, .black.opacity(0.35)], center: .center,
                               startRadius: 60 * state.size.k, endRadius: 420 * state.size.k)
            }
            SkyBackdrop(condition: condition(now), showsGradient: false, paused: state.paused)
                .opacity(0.7)
                .allowsHitTesting(false)
        } else {
            SkyBackdrop(condition: condition(now), showsGradient: true, paused: state.paused)
                .allowsHitTesting(false)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: weather.status == .needsLocation ? "location.slash" : (weather.status == .offline ? "wifi.slash" : "cloud.sun"))
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 26))
            Text(weather.status == .needsLocation
                 ? "Can’t find your location\nChoose a city in Glass Widgets › Sky › Choose City…"
                 : weather.status == .offline ? "Can’t reach the weather service" : "Looking at the sky…")
                .font(.system(size: 12, weight: .medium))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(inkStrong)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func layout(_ f: Forecast, _ now: Date) -> some View {
        let southern = (weather.latitude ?? 1) < 0
        switch state.size {
        case .small:
            VStack(alignment: .leading, spacing: 0) {
                CurrentBlock(f: f, place: weather.place, tempSize: 40)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                MoonDisc(phase: MoonPhase(now), southern: southern)
                    .frame(width: 26, height: 26)
                    .opacity(f.isDay ? 0.0 : 1)
            }
        case .medium:
            HStack(alignment: .top, spacing: 10) {
                CurrentBlock(f: f, place: weather.place, tempSize: 40)
                    .frame(width: 118, alignment: .leading)
                HourlyStrip(f: f, count: 5, k: 0.82)
                    .padding(.top, 22)
            }
        case .large:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    CurrentBlock(f: f, place: weather.place, tempSize: 46)
                    Spacer()
                }
                HourlyStrip(f: f, count: 6, k: 0.85)
                if let d = f.days.first {
                    HStack(alignment: .bottom, spacing: 14) {
                        SunPanel(day: d, now: now, tz: f.timeZone, k: 0.85)
                        MoonPanel(now: now, southern: southern, k: 0.85, compact: true)
                            .frame(width: 128, alignment: .leading)
                    }
                    .frame(height: 74)
                }
            }
        case .extraLarge:
            HStack(alignment: .top, spacing: 20) {
                CurrentBlock(f: f, place: weather.place, tempSize: 54, showsDetails: true)
                    .frame(width: 136, alignment: .leading)
                VStack(spacing: 18) {
                    HourlyStrip(f: f, count: 6, k: 0.92)
                    if let d = f.days.first {
                        SunPanel(day: d, now: now, tz: f.timeZone, k: 1).frame(height: 92)
                    }
                }
                .padding(.top, 26)
                VStack(alignment: .leading, spacing: 18) {
                    DailyList(f: f, count: 4)
                    MoonPanel(now: now, southern: southern, k: 0.9)
                }
                .frame(width: 192)
                .padding(.top, 40)
            }
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: Config.controlSpacing) {
            HStack(spacing: Config.controlSpacing) {
                if state.hovering {
                    control("thermometer.medium", index: 0) {
                        weather.unit = weather.unit == .celsius ? .fahrenheit : .celsius
                        state.flash(weather.unit == .celsius ? "Celsius" : "Fahrenheit")
                    }
                    control("arrow.clockwise", index: 1) {
                        weather.locate()
                        state.flash("Updating…")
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
    let weather = WeatherStore()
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
        weather.start()
        // After sleep the forecast is stale: fetch again once the network is back.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { self?.weather.locate() } }
        }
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

        let host = DragHostingView(rootView: SkyWidgetView(state: state, weather: weather))
        host.onDoubleClick = { [weak self] in self?.openWeather() }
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
        window.setFrameOrigin(snapped(Placement.bottomLeft.origin(for: window.frame.size, in: screen.visibleFrame)))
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
                  ["local.quotewidget", "local.netwidget", "local.clockwidget", "local.skywidget", "local.syswidget", "local.widgetengine"].contains(id),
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
        case "theme", "backdrop":
            if Backdrop(rawValue: value) != nil { setBackdrop(hubItem(value)) }
        case "tempUnit": setUnit(hubItem(value))
        case "chooseCity": chooseCity()
        case "useMyLocation": useMyLocation()
        case "refresh": refresh()
        case "openWeather": openWeather()
        default: break
        }
    }

    // MARK: Menu bar

    private func makeMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cloud.sun", accessibilityDescription: "Sky Widget")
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

        let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        var line = weather.place ?? "Locating…"
        if let f = weather.forecast {
            line += " · \(deg(f.temp)) \(WeatherCode(code: f.code).text)"
            line += " · updated \(f.fetched.formatted(date: .omitted, time: .shortened))"
        }
        info.attributedTitle = NSAttributedString(
            string: line,
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                         .foregroundColor: NSColor.secondaryLabelColor])
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        menu.addItem(submenu("Background", Backdrop.allCases.map {
            item($0.rawValue, #selector(setBackdrop(_:)), value: $0.rawValue, on: state.backdrop == $0)
        }))
        menu.addItem(submenu("Size", WidgetSize.allCases.map {
            item("\($0.rawValue) (\($0.grid))", #selector(setSizePreset(_:)), value: $0.rawValue, on: state.size == $0)
        }))
        menu.addItem(submenu("Position", Placement.allCases.map {
            item($0.rawValue, #selector(setPlacement(_:)), value: $0.rawValue)
        }))
        menu.addItem(submenu("Units", TempUnit.allCases.map {
            item($0.rawValue, #selector(setUnit(_:)), value: $0.rawValue, on: weather.unit == $0)
        }))
        menu.addItem(.separator())
        menu.addItem(item("Use My Location", #selector(useMyLocation), on: !weather.usesManualLocation))
        menu.addItem(item("Choose City…", #selector(chooseCity), key: "l", on: weather.usesManualLocation))
        if weather.status == .needsLocation {
            menu.addItem(item("Allow Location Access…", #selector(openPrivacy)))
        }
        menu.addItem(item("Refresh", #selector(refresh), key: "r"))
        menu.addItem(item("Open Weather", #selector(openWeather), key: "o"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Sky Widget", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func setBackdrop(_ sender: NSMenuItem) {
        guard let b = (sender.representedObject as? String).flatMap(Backdrop.init) else { return }
        withAnimation(.easeInOut(duration: 0.4)) { state.backdrop = b }
    }

    @objc func setUnit(_ sender: NSMenuItem) {
        guard let u = (sender.representedObject as? String).flatMap(TempUnit.init) else { return }
        weather.unit = u
    }

    @objc func useMyLocation() { weather.useCurrentLocation() }

    @objc func refresh() {
        weather.locate()
        state.flash("Updating…")
    }

    /// Asks for a city and finds it with Apple's geocoder (the name you type goes to Apple, as in Maps).
    @objc func chooseCity() {
        let alert = NSAlert()
        alert.messageText = "Show Weather For"
        alert.informativeText = "Type a city, for example “Lahore” or “Toronto, Canada”."
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "City"
        field.stringValue = weather.usesManualLocation ? (weather.place ?? "") : ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Show")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        CLGeocoder().geocodeAddressString(query) { [weak self] marks, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let m = marks?.first, let loc = m.location else {
                        self.state.flash("Couldn’t find “\(query)”")
                        return
                    }
                    let name = m.locality ?? m.name ?? query
                    self.weather.setManual(name: name, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude)
                    self.state.flash(name)
                }
            }
        }
    }

    @objc func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openWeather() {
        let app = URL(fileURLWithPath: "/System/Applications/Weather.app")
        if FileManager.default.fileExists(atPath: app.path) { NSWorkspace.shared.open(app) }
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
