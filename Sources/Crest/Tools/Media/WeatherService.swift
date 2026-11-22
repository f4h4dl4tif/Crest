import SwiftUI
import CoreLocation

// MARK: - Models

struct WeatherPlace: Codable, Identifiable, Hashable {
    var id: String              // "current" for My Location, else "lat,lon"
    var name: String
    var region: String          // "England, United Kingdom"
    var latitude: Double
    var longitude: Double

    var isCurrent: Bool { id == "current" }

    static func make(name: String, region: String, lat: Double, lon: Double) -> WeatherPlace {
        WeatherPlace(id: String(format: "%.3f,%.3f", lat, lon), name: name, region: region, latitude: lat, longitude: lon)
    }
}

struct WeatherSnapshot: Codable, Equatable {
    struct Current: Codable, Equatable {
        var temperature: Double
        var apparent: Double
        var humidity: Double
        var wind: Double          // km/h
        var precipitation: Double // mm
        var code: Int
        var isDay: Bool
    }
    struct Hour: Codable, Equatable, Identifiable {
        var time: Date
        var temperature: Double
        var precipProbability: Double
        var code: Int
        var isDay: Bool
        var id: Date { time }
    }
    struct Day: Codable, Equatable, Identifiable {
        var date: Date
        var max: Double
        var min: Double
        var code: Int
        var precipProbability: Double
        var id: Date { date }
    }
    var placeID: String
    var fetchedAt: Date
    var timezone: String
    var current: Current
    var hourly: [Hour]
    var daily: [Day]
}

private struct WeatherStoreFile: Codable {
    var places: [WeatherPlace] = []
    var selectedID: String = "current"
    var fahrenheit: Bool? = nil
    var cache: [String: WeatherSnapshot] = [:]
    var currentPlace: WeatherPlace? = nil  // last resolved "My Location"
}

// MARK: - Service

final class WeatherService: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WeatherService()

    enum LocationState: Equatable { case unknown, locating, ok, denied, failed }

    @Published private(set) var places: [WeatherPlace] = []
    @Published private(set) var selectedID: String = "current"
    @Published var fahrenheit: Bool = false { didSet { if oldValue != fahrenheit { save() } } }
    @Published private(set) var snapshot: WeatherSnapshot?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var currentPlace: WeatherPlace?
    @Published private(set) var locationState: LocationState = .unknown

    private var cache: [String: WeatherSnapshot] = [:]
    private let manager = CLLocationManager()
    private var timer: Timer?
    private var started = false
    private var fetchTask: URLSessionDataTask?
    private let saver = Debouncer(delay: 0.4)

    var selectedPlace: WeatherPlace? {
        selectedID == "current" ? currentPlace : places.first { $0.id == selectedID }
    }

    override init() {
        super.init()
        let file = Store.load(WeatherStoreFile.self, from: "weather") ?? WeatherStoreFile()
        places = file.places
        selectedID = file.selectedID
        cache = file.cache
        currentPlace = file.currentPlace
        fahrenheit = file.fahrenheit ?? (Locale.current.measurementSystem == .us)
        snapshot = cache[selectedID]
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func start() {
        guard !started else { return }
        started = true
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.refreshIfStale() }
        }
    }

    /// Called when the Weather tab appears.
    func refreshIfStale() {
        if let s = snapshot, s.placeID == selectedID, Date().timeIntervalSince(s.fetchedAt) < 10 * 60 { return }
        refresh()
    }

    func refresh() {
        if selectedID == "current" {
            requestLocation()
        } else if let p = selectedPlace {
            fetch(p)
        } else {
            select("current")
        }
    }

    // MARK: Places

    func select(_ id: String) {
        guard id != selectedID || snapshot == nil else { return }
        selectedID = id
        snapshot = cache[id]
        error = nil
        save()
        refresh()
    }

    func add(_ place: WeatherPlace) {
        if !places.contains(where: { $0.id == place.id }) {
            places.append(place)
            if places.count > 8 { places.removeFirst() }
        }
        select(place.id)
        save()
    }

    func remove(_ place: WeatherPlace) {
        places.removeAll { $0.id == place.id }
        cache[place.id] = nil
        if selectedID == place.id { select("current") }
        save()
    }

    private func save() {
        saver.run { [weak self] in
            guard let self else { return }
            let file = WeatherStoreFile(places: self.places, selectedID: self.selectedID, fahrenheit: self.fahrenheit,
                                        cache: self.cache, currentPlace: self.currentPlace)
            Store.save(file, to: "weather")
        }
    }

    // MARK: Location

    /// The location prompt is only shown once the user opens the Weather tab, never at launch.
    private var promptAllowed = false
    private var holdingPanel = false

    func allowLocationPrompt() {
        guard !promptAllowed else { return }
        promptAllowed = true
        if selectedID == "current", manager.authorizationStatus == .notDetermined { requestLocation() }
    }

    func requestLocation() {
        switch manager.authorizationStatus {
        case .notDetermined:
            guard promptAllowed else {
                locationState = .unknown
                if let cp = currentPlace { fetch(cp) }
                return
            }
            locationState = .locating
            holdingPanel = true
            PanelCommands.shared.setHold(true)
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            locationState = .denied
            if let cp = currentPlace { fetch(cp) }
        default:
            locationState = .locating
            manager.requestLocation()
            // Show cached "My Location" weather immediately while locating.
            if snapshot == nil, let cp = currentPlace { fetch(cp) }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if holdingPanel, manager.authorizationStatus != .notDetermined {
            holdingPanel = false
            PanelCommands.shared.setHold(false)
        }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorized:
            if selectedID == "current" { locationState = .locating; manager.requestLocation() }
        case .denied, .restricted:
            locationState = .denied
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        locationState = .ok
        let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude
        // Reuse the previous name if we haven't moved far.
        if let cp = currentPlace, CLLocation(latitude: cp.latitude, longitude: cp.longitude).distance(from: loc) < 3000 {
            fetch(cp)
            return
        }
        let provisional = WeatherPlace(id: "current", name: currentPlace?.name ?? "My Location", region: "", latitude: lat, longitude: lon)
        currentPlace = provisional
        fetch(provisional)
        CLGeocoder().reverseGeocodeLocation(loc) { [weak self] marks, _ in
            guard let self, let m = marks?.first else { return }
            DispatchQueue.main.async {
                let name = m.locality ?? m.subAdministrativeArea ?? m.administrativeArea ?? "My Location"
                let region = [m.administrativeArea, m.country].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ")
                self.currentPlace = WeatherPlace(id: "current", name: name, region: region, latitude: lat, longitude: lon)
                self.save()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied {
            locationState = .denied
        } else {
            locationState = .failed
        }
        if let cp = currentPlace, snapshot == nil { fetch(cp) }
    }

    func openLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Fetch

    private func fetch(_ place: WeatherPlace) {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", place.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", place.longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,precipitation,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,weather_code,is_day"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "7"),
            .init(name: "forecast_hours", value: "25"),
        ]
        guard let url = c.url else { return }
        fetchTask?.cancel()
        loading = true
        let placeID = place.id
        fetchTask = URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 15)) { [weak self] data, _, err in
            if (err as? URLError)?.code == .cancelled { return }
            let snap = data.flatMap { Self.parse($0, placeID: placeID) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                if let snap {
                    self.cache[placeID] = snap
                    if self.selectedID == placeID {
                        withAnimation(.easeOut(duration: 0.2)) { self.snapshot = snap }
                    }
                    self.error = nil
                    self.save()
                } else if self.selectedID == placeID {
                    self.error = err == nil ? "Weather data unavailable" : "You're offline"
                }
            }
        }
        fetchTask?.resume()
    }

    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let relative_humidity_2m: Double
            let wind_speed_10m: Double
            let precipitation: Double
            let weather_code: Int
            let is_day: Int
        }
        struct Hourly: Decodable {
            let time: [String]
            let temperature_2m: [Double?]
            let precipitation_probability: [Double?]
            let weather_code: [Int?]
            let is_day: [Int?]
        }
        struct Daily: Decodable {
            let time: [String]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
            let precipitation_probability_max: [Double?]
        }
        let timezone: String
        let utc_offset_seconds: Int
        let current: Current
        let hourly: Hourly
        let daily: Daily
    }

    static func parse(_ data: Data, placeID: String) -> WeatherSnapshot? {
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let tz = TimeZone(identifier: r.timezone) ?? TimeZone(secondsFromGMT: r.utc_offset_seconds) ?? .current
        let hf = DateFormatter(); hf.locale = Locale(identifier: "en_US_POSIX"); hf.timeZone = tz; hf.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.timeZone = tz; df.dateFormat = "yyyy-MM-dd"
        var hours: [WeatherSnapshot.Hour] = []
        for (i, t) in r.hourly.time.enumerated() {
            guard let date = hf.date(from: t), let temp = r.hourly.temperature_2m[wxSafe: i] ?? nil else { continue }
            hours.append(.init(time: date, temperature: temp,
                               precipProbability: (r.hourly.precipitation_probability[wxSafe: i] ?? nil) ?? 0,
                               code: (r.hourly.weather_code[wxSafe: i] ?? nil) ?? 0,
                               isDay: ((r.hourly.is_day[wxSafe: i] ?? nil) ?? 1) == 1))
        }
        var days: [WeatherSnapshot.Day] = []
        for (i, t) in r.daily.time.enumerated() {
            guard let date = df.date(from: t),
                  let hi = r.daily.temperature_2m_max[wxSafe: i] ?? nil,
                  let lo = r.daily.temperature_2m_min[wxSafe: i] ?? nil else { continue }
            days.append(.init(date: date, max: hi, min: lo,
                              code: (r.daily.weather_code[wxSafe: i] ?? nil) ?? 0,
                              precipProbability: (r.daily.precipitation_probability_max[wxSafe: i] ?? nil) ?? 0))
        }
        let c = r.current
        return WeatherSnapshot(placeID: placeID, fetchedAt: Date(), timezone: tz.identifier,
                               current: .init(temperature: c.temperature_2m, apparent: c.apparent_temperature,
                                              humidity: c.relative_humidity_2m, wind: c.wind_speed_10m,
                                              precipitation: c.precipitation, code: c.weather_code, isDay: c.is_day == 1),
                               hourly: hours, daily: days)
    }

    // MARK: Geocoding search

    func search(_ query: String, done: @escaping ([WeatherPlace]) -> Void) -> URLSessionDataTask? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { done([]); return nil }
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [
            .init(name: "name", value: q),
            .init(name: "count", value: "6"),
            .init(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en"),
        ]
        guard let url = c.url else { return nil }
        struct R: Decodable {
            struct Item: Decodable {
                let name: String
                let latitude: Double
                let longitude: Double
                let country: String?
                let admin1: String?
            }
            let results: [Item]?
        }
        let task = URLSession.shared.dataTask(with: url) { data, _, _ in
            let items = data.flatMap { try? JSONDecoder().decode(R.self, from: $0) }?.results ?? []
            let places = items.map { i in
                WeatherPlace.make(name: i.name,
                                  region: [i.admin1, i.country].compactMap { $0 }.filter { $0 != i.name }.joined(separator: ", "),
                                  lat: i.latitude, lon: i.longitude)
            }
            DispatchQueue.main.async { done(places) }
        }
        task.resume()
        return task
    }

    // MARK: Units

    func temp(_ c: Double) -> Double { fahrenheit ? c * 9 / 5 + 32 : c }
    func tempString(_ c: Double) -> String { "\(Int(temp(c).rounded()))°" }
    func windString(_ kmh: Double) -> String {
        fahrenheit ? "\(Int((kmh * 0.621371).rounded())) mph" : "\(Int(kmh.rounded())) km/h"
    }
    func precipString(_ mm: Double) -> String {
        fahrenheit ? String(format: "%.2f in", mm / 25.4) : String(format: mm < 10 ? "%.1f mm" : "%.0f mm", mm)
    }
}

extension Array {
    fileprivate subscript(wxSafe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - WMO weather codes

enum WeatherCode {
    static func description(_ code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1: "Mostly Clear"
        case 2: "Partly Cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51, 53, 55: "Drizzle"
        case 56, 57: "Freezing Drizzle"
        case 61: "Light Rain"
        case 63: "Rain"
        case 65: "Heavy Rain"
        case 66, 67: "Freezing Rain"
        case 71: "Light Snow"
        case 73: "Snow"
        case 75: "Heavy Snow"
        case 77: "Snow Grains"
        case 80, 81: "Showers"
        case 82: "Heavy Showers"
        case 85, 86: "Snow Showers"
        case 95: "Thunderstorm"
        case 96, 99: "Thunderstorm & Hail"
        default: "—"
        }
    }

    static func symbol(_ code: Int, isDay: Bool = true) -> String {
        switch code {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1: isDay ? "sun.max.fill" : "moon.fill"
        case 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51, 53, 55, 56, 57: "cloud.drizzle.fill"
        case 61, 63: isDay ? "cloud.rain.fill" : "cloud.moon.rain.fill"
        case 65, 82: "cloud.heavyrain.fill"
        case 66, 67: "cloud.sleet.fill"
        case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
        case 80, 81: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 95: "cloud.bolt.fill"
        case 96, 99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }
}
