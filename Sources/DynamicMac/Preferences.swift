import Combine
import Foundation

/// Every user setting, saved in UserDefaults. Features read their own switch; the settings window edits them all.
/// Anything that sends data off the Mac (lyrics, weather) is off until the user turns it on. The update check sends none.
final class Preferences: ObservableObject {
    static let shared = Preferences()

    // What the island shows.
    @Published var showMusic: Bool { didSet { save(showMusic, "showMusic") } }
    @Published var showCalendar: Bool { didSet { save(showCalendar, "showCalendar") } }
    @Published var showTimer: Bool { didSet { save(showTimer, "showTimer") } }
    @Published var showBattery: Bool { didSet { save(showBattery, "showBattery") } }
    @Published var showClaude: Bool { didSet { save(showClaude, "showClaude") } }
    @Published var airDrop: Bool { didSet { save(airDrop, "airDrop") } }
    @Published var shelf: Bool { didSet { save(shelf, "shelf") } }
    @Published var airPods: Bool { didSet { save(airPods, "airPods") } }

    /// Off by default: it reads everything copied, and macOS asks for permission.
    @Published var clipboard: Bool { didSet { save(clipboard, "clipboard") } }
    /// Off by default: macOS may ask for access to the Downloads folder.
    @Published var downloads: Bool { didSet { save(downloads, "downloads") } }
    @Published var focusMinutes: Int { didSet { save(focusMinutes, "focusMinutes") } }
    @Published var breakMinutes: Int { didSet { save(breakMinutes, "breakMinutes") } }
    /// The microphone and camera indicator.
    @Published var capture: Bool { didSet { save(capture, "capture") } }
    /// Volume and brightness in the island. Off by default: replacing macOS's pop-up needs Accessibility access.
    @Published var levels: Bool { didSet { save(levels, "levels") } }

    // Off by default: these ask a web service, sending the song or a rough location.
    @Published var lyrics: Bool { didSet { save(lyrics, "lyrics") } }
    @Published var weather: Bool { didSet { save(weather, "weather") } }
    /// "C" or "F".
    @Published var temperatureUnit: String { didSet { save(temperatureUnit, "temperatureUnit") } }

    /// Asks GitHub for the latest version about once a day.
    @Published var updateCheck: Bool { didSet { save(updateCheck, "updateCheck") } }

    // Feel.
    @Published var haptics: Bool { didSet { save(haptics, "haptics") } }
    @Published var swipeToSkip: Bool { didSet { save(swipeToSkip, "swipeToSkip") } }

    /// Key code and modifiers by action. None are set at first: a shortcut takes its keys from every other app.
    @Published var shortcuts: [String: [Int]] { didSet { save(shortcuts, "shortcuts") } }
    /// How long the timer shortcut's timer runs.
    @Published var shortcutMinutes: Int { didSet { save(shortcutMinutes, "shortcutMinutes") } }

    // Where the island sits.
    /// "notch" (the built-in display with a notch, else the main one), "main" (the display with the menu bar).
    @Published var display: String { didSet { save(display, "display") } }

    // Look.
    /// "black" or "glass". Glass applies whenever the island shows something, open or closed.
    @Published var islandStyle: String { didSet { save(islandStyle, "islandStyle") } }
    /// 0 is frosted and dark, 1 is as clear as the glass gets.
    @Published var glassTransparency: Double { didSet { save(glassTransparency, "glassTransparency") } }

    // Lock screen. Off by default: anyone walking past sees it.
    @Published var lockScreen: Bool { didSet { save(lockScreen, "lockScreen") } }
    /// The album cover fills the lock screen while music plays.
    @Published var lockArt: Bool { didSet { save(lockArt, "lockArt") } }

    // Equalizer. Off by default: it needs the System Audio Recording permission.
    @Published var equalizer: Bool { didSet { save(equalizer, "equalizer") } }
    /// Gains in dB for each band by app bundle ID; "" is every app without its own.
    @Published var equalizerGains: [String: [Double]] { didSet { save(equalizerGains, "equalizerGains") } }
    /// Headphones use `equalizerHeadphoneGains` instead.
    @Published var equalizerPerOutput: Bool { didSet { save(equalizerPerOutput, "equalizerPerOutput") } }
    @Published var equalizerHeadphoneGains: [String: [Double]] { didSet { save(equalizerHeadphoneGains, "equalizerHeadphoneGains") } }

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
        shelf = bool("shelf", true)
        airPods = bool("airPods", true)
        clipboard = bool("clipboard", false)
        downloads = bool("downloads", false)
        let focus = defaults.integer(forKey: "focusMinutes"), pause = defaults.integer(forKey: "breakMinutes")
        focusMinutes = CountdownService.focusChoices.contains(focus) ? focus : 25
        breakMinutes = CountdownService.breakChoices.contains(pause) ? pause : 5
        capture = bool("capture", true)
        levels = bool("levels", false)
        lyrics = bool("lyrics", false)
        weather = bool("weather", false)
        temperatureUnit = string("temperatureUnit", Locale.current.measurementSystem == .us ? "F" : "C")
        updateCheck = bool("updateCheck", true)
        haptics = bool("haptics", true)
        swipeToSkip = bool("swipeToSkip", true)
        shortcuts = ShortcutAction.sanitized(defaults.dictionary(forKey: "shortcuts"))
        let minutes = defaults.integer(forKey: "shortcutMinutes")
        shortcutMinutes = CountdownService.presets.contains(minutes) ? minutes : 25
        display = string("display", "notch")
        islandStyle = string("islandStyle", "black")
        lockScreen = bool("lockScreen", false)
        lockArt = bool("lockArt", true)
        equalizer = bool("equalizer", false)
        equalizerGains = Equalizer.sanitized(defaults.dictionary(forKey: "equalizerGains"))
        equalizerPerOutput = bool("equalizerPerOutput", false)
        equalizerHeadphoneGains = Equalizer.sanitized(defaults.dictionary(forKey: "equalizerHeadphoneGains"))
        let transparency = defaults.object(forKey: "glassTransparency") == nil ? 0.5 : defaults.double(forKey: "glassTransparency")
        glassTransparency = transparency.isFinite ? min(max(transparency, 0), 1) : 0.5
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}
