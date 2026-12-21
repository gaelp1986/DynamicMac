import AppKit
import Combine
import CoreLocation

/// The weather beside the date, from Open-Meteo (no account, no key). Off until the user turns it on,
/// since it sends a rough location: coordinates rounded to 0.1 degree, about 10 km, and nothing else.
/// One location fix and one request about every 30 minutes, none while the Mac or its displays sleep.
final class WeatherService: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Status: Equatable {
        /// Preferences.shared.weather is off.
        case off
        /// Waiting for the user to answer the location prompt.
        case needsPermission
        /// Location access is off; the settings window can say where to turn it on.
        case denied
        case loading
        case ready
        /// The last refresh failed (offline, no location fix, a bad answer). Kept data still shows while fresh.
        case failed
    }

    struct Conditions: Equatable {
        /// Degrees Celsius; converted for display so changing the unit needs no new request.
        let temperature: Double
        let high: Double?
        let low: Double?
        /// WMO weather interpretation code.
        let code: Int
        let isDay: Bool
        let fetchedAt: Date
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var conditions: Conditions?

    static let refreshInterval: TimeInterval = 30 * 60
    /// Older than this, the reading is hidden rather than shown as if it were current.
    static let maxAge: TimeInterval = 3 * 3600

    private var manager: CLLocationManager?
    private var timer: Timer?
    /// Rounded, kept in memory only, for when a fix fails but the Mac has not moved far.
    private var lastCoordinate: (latitude: Double, longitude: Double)?
    private var lastAttempt = Date.distantPast
    private var inFlight = false
    private var asleep = false
    private var screensAsleep = false
    private var subscriptions: Set<AnyCancellable> = []
    private var isDemo = false

    /// The running service, so the settings window can show its permission state.
    private(set) static weak var current: WeatherService?

    func start() {
        Self.current = self
        Preferences.shared.$weather.removeDuplicates()
            .sink { [weak self] on in on ? self?.enable() : self?.disable() }
            .store(in: &subscriptions)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.asleep = true
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.asleep = false
            self?.refreshIfStale()
        }
        center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true
        }
        center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false
            self?.refreshIfStale()
        }
    }

    func showDemo() {
        isDemo = true
        status = .ready
        conditions = Conditions(temperature: 12, high: 14, low: 6, code: 1, isDay: true, fetchedAt: Date())
    }

    /// The reading worth showing: only while weather is on and the data is recent.
    var shown: Conditions? {
        guard let conditions, isDemo || Preferences.shared.weather,
              Date().timeIntervalSince(conditions.fetchedAt) < Self.maxAge else { return nil }
        return conditions
    }

    /// For opening the island, waking up and the like: refreshes only if the data is old,
    /// and after a failure waits a few minutes before trying again.
    func refreshIfStale() {
        guard !isDemo, status != .off else { return }
        let age = conditions.map { Date().timeIntervalSince($0.fetchedAt) } ?? .infinity
        guard age > Self.refreshInterval, Date().timeIntervalSince(lastAttempt) > 5 * 60 else { return }
        refresh()
    }

    // MARK: On and off

    private func enable() {
        guard !isDemo, manager == nil else { return }
        NSLog("DynamicMac: weather on")
        status = .loading
        // Created only now, so nothing touches Location Services until the user asks for weather.
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        self.manager = manager
        // The delegate hears the current authorization right away, and starts from there.
    }

    private func disable() {
        guard !isDemo else { return }
        if manager != nil { NSLog("DynamicMac: weather off") }
        timer?.invalidate()
        timer = nil
        manager?.delegate = nil
        manager = nil
        inFlight = false
        lastCoordinate = nil
        conditions = nil
        status = .off
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            status = .needsPermission
            NSLog("DynamicMac: asking for location access for weather")
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways: // macOS has no separate "when in use" grant.
            if conditions == nil { status = .loading }
            scheduleTimer()
            refresh()
        default:
            NSLog("DynamicMac: location access is off, so no weather")
            timer?.invalidate()
            timer = nil
            lastCoordinate = nil
            conditions = nil
            status = .denied
        }
    }

    // MARK: Refreshing

    private func scheduleTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 5 * 60 // Weather can wait; this lets macOS fold the wake-up into others.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        // A fix or request that never answered must not block every later refresh.
        let stuck = Date().timeIntervalSince(lastAttempt) > 120
        guard let manager, !inFlight || stuck, !asleep, !screensAsleep,
              manager.authorizationStatus == .authorizedAlways else { return }
        inFlight = true
        lastAttempt = Date()
        // One fix, then Location Services stops on its own: no continuous updates.
        manager.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, let location = locations.last else { return }
        let c = location.coordinate
        guard CLLocationCoordinate2DIsValid(c) else { return failed("no valid location") }
        // Rounded before it leaves this function: the service never sees more than about 10 km.
        let rounded = ((c.latitude * 10).rounded() / 10, (c.longitude * 10).rounded() / 10)
        lastCoordinate = rounded
        fetch(latitude: rounded.0, longitude: rounded.1)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        // A failed fix (no Wi-Fi nearby, say) can still use where the Mac was half an hour ago.
        if let last = lastCoordinate { return fetch(latitude: last.latitude, longitude: last.longitude) }
        failed("no location fix")
    }

    private func fetch(latitude: Double, longitude: Double) {
        WeatherDownload.start(Self.url(latitude: latitude, longitude: longitude)) { [weak self] data, error in
            guard let self, self.manager != nil else { return } // Turned off meanwhile.
            guard let data, let result = Self.parse(data) else {
                // Codes only: an error's description can carry the URL, and with it the coordinates.
                let e = (error ?? LoadError.implausible) as NSError
                NSLog("DynamicMac: weather request failed (%@ %ld)", e.domain, e.code)
                return self.failed(nil)
            }
            self.inFlight = false
            self.conditions = result
            self.status = .ready
            NSLog("DynamicMac: weather updated")
        }
    }

    private func failed(_ reason: String?) {
        inFlight = false
        if let reason { NSLog("DynamicMac: weather not updated: %@", reason) }
        if status != .off && status != .denied { status = .failed }
    }

    // MARK: Open-Meteo

    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
        }
        let current: Current
        let daily: Daily?
    }

    enum LoadError: Error { case badStatus, tooLarge, implausible }

    /// The whole answer is about 500 bytes; anything past 64 KB is not what we asked for.
    static let maxResponseSize = 64 * 1024

    static func url(latitude: Double, longitude: Double) -> URL {
        let posix = Locale(identifier: "en_US_POSIX")
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.open-meteo.com"
        components.path = "/v1/forecast"
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.1f", locale: posix, latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.1f", locale: posix, longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1"),
        ]
        return components.url!
    }

    /// nil for anything that is not a sensible forecast.
    static func parse(_ data: Data) -> Conditions? {
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let plausible = -100.0...70.0
        let t = decoded.current.temperature_2m
        guard plausible.contains(t), (0...99).contains(decoded.current.weather_code) else { return nil }
        func day(_ values: [Double?]?) -> Double? { values?.first.flatMap { $0 }.flatMap { plausible.contains($0) ? $0 : nil } }
        return Conditions(temperature: t, high: day(decoded.daily?.temperature_2m_max),
                          low: day(decoded.daily?.temperature_2m_min), code: decoded.current.weather_code,
                          isDay: decoded.current.is_day != 0, fetchedAt: Date())
    }
}

/// One request with a size cap: the download stops as soon as it passes the limit,
/// rather than being read in full first. Its own ephemeral session stores nothing on disk.
final class WeatherDownload: NSObject, URLSessionDataDelegate {
    private var data = Data()
    private let completion: (Data?, Error?) -> Void

    private init(completion: @escaping (Data?, Error?) -> Void) { self.completion = completion }

    static func start(_ url: URL, completion: @escaping (Data?, Error?) -> Void) {
        guard url.scheme == "https" else { return completion(nil, URLError(.badURL)) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        // Callbacks on the main queue, where the service lives.
        let session = URLSession(configuration: config, delegate: WeatherDownload(completion: completion), delegateQueue: .main)
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate() // Releases the delegate once the task ends.
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https",
              http.expectedContentLength <= WeatherService.maxResponseSize else { return completionHandler(.cancel) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        data.append(chunk)
        if data.count > WeatherService.maxResponseSize { dataTask.cancel() }
    }

    /// Redirects are not followed: the answer must come from api.open-meteo.com itself.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let ok = error == nil && data.count <= WeatherService.maxResponseSize
            && (task.response as? HTTPURLResponse)?.statusCode == 200
        completion(ok ? data : nil, error ?? (ok ? nil : WeatherService.LoadError.badStatus))
    }
}

// MARK: - WMO codes

extension WeatherService.Conditions {
    /// SF Symbol for the WMO code (https://open-meteo.com/en/docs, "WMO Weather interpretation codes").
    var symbol: String {
        switch code {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51, 53, 55, 56, 57: "cloud.drizzle.fill"
        case 61, 63: "cloud.rain.fill"
        case 65: "cloud.heavyrain.fill"
        case 66, 67: "cloud.sleet.fill"
        case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
        case 80, 81: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 82: "cloud.heavyrain.fill"
        case 95, 96, 99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }

    var summary: String {
        switch code {
        case 0: "Clear"
        case 1: "Mainly clear"
        case 2: "Partly cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51, 53, 55: "Drizzle"
        case 56, 57: "Freezing drizzle"
        case 61, 63: "Rain"
        case 65: "Heavy rain"
        case 66, 67: "Freezing rain"
        case 71, 73, 75: "Snow"
        case 77: "Snow grains"
        case 80, 81, 82: "Rain showers"
        case 85, 86: "Snow showers"
        case 95: "Thunderstorm"
        case 96, 99: "Thunderstorm with hail"
        default: "Weather"
        }
    }

    /// "12°" in the unit the user picked; the data is always Celsius.
    static func degrees(_ celsius: Double, unit: String) -> String {
        let value = unit == "F" ? celsius * 9 / 5 + 32 : celsius
        return "\(Int(value.rounded()))°"
    }
}
