import Combine
import Foundation

/// Every user setting, saved in UserDefaults. Features read their own switch; the settings window edits them all.
/// Anything that sends data off the Mac (lyrics, weather) is off until the user turns it on.
final class Preferences: ObservableObject {
    static let shared = Preferences()

    // What the island shows.
    @Published var showMusic: Bool { didSet { save(showMusic, "showMusic") } }
    @Published var showCalendar: Bool { didSet { save(showCalendar, "showCalendar") } }
    @Published var showTimer: Bool { didSet { save(showTimer, "showTimer") } }
    @Published var showBattery: Bool { didSet { save(showBattery, "showBattery") } }
    @Published var showClaude: Bool { didSet { save(showClaude, "showClaude") } }
    @Published var airDrop: Bool { didSet { save(airDrop, "airDrop") } }
    @Published var airPods: Bool { didSet { save(airPods, "airPods") } }

    // Off by default: these ask a web service, sending the song or a rough location.
    @Published var lyrics: Bool { didSet { save(lyrics, "lyrics") } }
    @Published var weather: Bool { didSet { save(weather, "weather") } }
    /// "C" or "F".
    @Published var temperatureUnit: String { didSet { save(temperatureUnit, "temperatureUnit") } }

    // Feel.
    @Published var haptics: Bool { didSet { save(haptics, "haptics") } }
    @Published var swipeToSkip: Bool { didSet { save(swipeToSkip, "swipeToSkip") } }

    // Where the island sits.
    /// "notch" (the built-in display with a notch, else the main one), "main" (the display with the menu bar).
    @Published var display: String { didSet { save(display, "display") } }

    // Look.
    /// "black" or "glass". Glass applies to the open island; closed, it stays black to blend with the notch.
    @Published var islandStyle: String { didSet { save(islandStyle, "islandStyle") } }
    /// 0 is frosted and dark, 1 is as clear as the glass gets.
    @Published var glassTransparency: Double { didSet { save(glassTransparency, "glassTransparency") } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // bool(forKey:) also understands "NO"/"YES" strings, such as `-showMusic NO` passed at launch.
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key) }
        func string(_ key: String, _ fallback: String) -> String { defaults.string(forKey: key) ?? fallback }
        showMusic = bool("showMusic", true)
        showCalendar = bool("showCalendar", true)
        showTimer = bool("showTimer", true)
        showBattery = bool("showBattery", true)
        showClaude = bool("showClaude", true)
        airDrop = bool("airDrop", true)
        airPods = bool("airPods", true)
        lyrics = bool("lyrics", false)
        weather = bool("weather", false)
        temperatureUnit = string("temperatureUnit", Locale.current.measurementSystem == .us ? "F" : "C")
        haptics = bool("haptics", true)
        swipeToSkip = bool("swipeToSkip", true)
        display = string("display", "notch")
        islandStyle = string("islandStyle", "black")
        let transparency = defaults.object(forKey: "glassTransparency") == nil ? 0.5 : defaults.double(forKey: "glassTransparency")
        glassTransparency = transparency.isFinite ? min(max(transparency, 0), 1) : 0.5
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}
