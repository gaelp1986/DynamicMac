import ServiceManagement
import SwiftUI

/// What the settings window shows beyond Preferences: states that live outside the app and the errors from changing them.
/// Made when the window opens and freed when it closes.
final class SettingsModel: ObservableObject {
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var loginError: String?
    @Published private(set) var claudeHookInstalled = ClaudeHooks.isInstalled
    @Published private(set) var claudeError: String?
    /// The app whose equalizer is being edited; "" is every app without its own.
    @Published var equalizerApp = Equalizer.everythingElse
    /// Which output is being edited, when headphones have their own settings. Starts with the one in use.
    @Published var equalizerHeadphones = EqualizerService.isUsingHeadphones()
    @Published private(set) var equalizerApps: [(id: String, name: String)] = []

    /// The action whose new keys are being pressed.
    @Published private(set) var recording: ShortcutAction?
    @Published private(set) var recordingHint: String?
    private var keyMonitor: Any?

    func record(_ action: ShortcutAction) {
        let again = recording == action
        stopRecording()
        if again { return } // A second click cancels.
        recording = action
        ShortcutService.shared.isPaused = true
        // Only sees keys pressed in this window.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let action = self.recording else { return event }
            self.recorded(event.keyCode, event.modifierFlags, for: action)
            return nil
        }
    }

    func recorded(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, for action: ShortcutAction) {
        let bare = flags.isDisjoint(with: Shortcut.usable)
        if bare, keyCode == 53 { return stopRecording() } // Escape
        guard let shortcut = Shortcut(keyCode: Int(keyCode), modifiers: flags) else {
            recordingHint = "Include ⌘ or ⌃, so the key still works for typing"
            return
        }
        // The same keys can't do two things, so the last one set wins.
        var all = Preferences.shared.shortcuts.filter { $0.value != shortcut.saved }
        all[action.rawValue] = shortcut.saved
        Preferences.shared.shortcuts = all
        stopRecording()
    }

    func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if recording != nil { recording = nil }
        if recordingHint != nil { recordingHint = nil }
        ShortcutService.shared.isPaused = false
    }

    /// Both can change elsewhere: Login Items in System Settings, or someone editing ~/.claude/settings.json.
    func refresh() {
        let status = SMAppService.mainApp.status
        if status != loginStatus { loginStatus = status }
        let installed = ClaudeHooks.isInstalled
        if installed != claudeHookInstalled { claudeHookInstalled = installed }
        refreshEqualizerApps()
        LevelService.shared.updateTap()
        ClipboardService.shared.recheck()
    }

    /// Apps that can play sound now, plus those with settings of their own.
    func refreshEqualizerApps() {
        var apps = EqualizerService.audibleApps()
        let saved = Set(Preferences.shared.equalizerGains.keys).union(Preferences.shared.equalizerHeadphoneGains.keys)
        for id in saved where !id.isEmpty && !apps.contains(where: { $0.id == id }) {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            apps.append((id, url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id))
        }
        equalizerApps = apps.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        if !equalizerApp.isEmpty, !apps.contains(where: { $0.id == equalizerApp }) { equalizerApp = Equalizer.everythingElse }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            NSLog("DynamicMac: launch at login failed: %@", String(describing: error))
            loginError = error.localizedDescription
        }
        refresh()
    }

    func setClaudeHook(_ on: Bool) {
        do {
            if on { try ClaudeHooks.install() } else { try ClaudeHooks.uninstall() }
            claudeError = nil
        } catch {
            claudeError = (error as? ClaudeHooks.Failure)?.message ?? error.localizedDescription
        }
        refresh()
    }

    var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Island") {
                Toggle("Music and videos", isOn: $prefs.showMusic)
                Toggle("Calendar", isOn: $prefs.showCalendar)
                Toggle("Timer", isOn: $prefs.showTimer)
                Toggle("Battery", isOn: $prefs.showBattery)
                Toggle("Claude Code", isOn: $prefs.showClaude)
                Toggle(isOn: $prefs.airDrop) {
                    Text("AirDrop")
                    Text("Drag files onto the notch to send them")
                }
                Toggle(isOn: $prefs.shelf) {
                    Text("Shelf")
                    Text("Drag files onto the notch to keep them there, and drag them out later. The originals stay where they are")
                }
                Toggle(isOn: $prefs.downloads) {
                    Text("Downloads")
                    Text("Shows the progress of browser downloads into your Downloads folder. No files are opened")
                }
                Toggle(isOn: $prefs.airPods) {
                    Text("AirPods and headphones")
                    Text("Shows the name and battery when Bluetooth headphones connect")
                }
            }

            Section("Focus timer") {
                Picker("Focus", selection: $prefs.focusMinutes) {
                    ForEach(CountdownService.focusChoices, id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Break", selection: $prefs.breakMinutes) {
                    ForEach(CountdownService.breakChoices, id: \.self) { Text("\($0) min").tag($0) }
                }
                Text("Every fourth round ends with a \(CountdownService.longBreakMinutes)-minute break.").font(.footnote).foregroundStyle(.secondary)
            }
            .disabled(!prefs.showTimer)

            ClipboardSection(prefs: prefs, clipboard: .shared)

            Section("Privacy") {
                Toggle(isOn: $prefs.capture) {
                    Text("Microphone and camera")
                    Text("Shows when an app is using them, and which app has the microphone. DynamicMac never opens either one")
                }
            }

            LevelSection(prefs: prefs, levels: .shared)

            Section {
                Toggle(isOn: $prefs.lyrics) {
                    Text("Lyrics")
                    Text("Sends the song's title, artist, album and length to LRCLIB (lrclib.net)")
                }
                Toggle(isOn: $prefs.weather) {
                    Text("Weather")
                    Text("Sends your rough location to Open-Meteo (open-meteo.com)")
                }
                if prefs.weather, let weather = WeatherService.current {
                    WeatherPermissionHint(weather: weather)
                }
                Picker("Temperature", selection: $prefs.temperatureUnit) {
                    Text("Celsius").tag("C")
                    Text("Fahrenheit").tag("F")
                }
                .disabled(!prefs.weather)
            } header: {
                Text("Online features")
            } footer: {
                Text("Everything else stays on your Mac. These are off until you turn them on.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Picker("Island", selection: $prefs.islandStyle) {
                    Text("Black").tag("black")
                    Text("Liquid Glass").tag("glass")
                }
                .pickerStyle(.segmented)
                Slider(value: $prefs.glassTransparency, in: 0...1) {
                    Text("Transparency")
                } minimumValueLabel: {
                    Text("Frosted").font(.footnote).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("See-through").font(.footnote).foregroundStyle(.secondary)
                }
                .disabled(prefs.islandStyle != "glass")
            }

            Section("Lock screen") {
                Toggle(isOn: $prefs.lockScreen) {
                    Text("Show on the lock screen")
                    Text("The player, weather, battery and headphones. Anyone near your Mac can see them and control the music")
                }
                Toggle(isOn: $prefs.lockArt) {
                    Text("Full-screen album art")
                    Text(prefs.lyrics ? "The cover fills the screen, with the lyrics lighting up word by word"
                                      : "The cover fills the screen. Turn on Lyrics above to see them here too")
                }
                .disabled(!prefs.lockScreen)
            }

            EqualizerSection(prefs: prefs, model: model, service: .shared)

            ShortcutSection(prefs: prefs, model: model, service: .shared)

            Section("Feel") {
                Toggle("Haptics", isOn: $prefs.haptics)
                Toggle(isOn: $prefs.swipeToSkip) {
                    Text("Swipe to skip")
                    Text("Swipe sideways on the music row to change songs")
                }
            }

            Section("Display") {
                Picker("Show the island on", selection: $prefs.display) {
                    Text("Display with a notch").tag("notch")
                    Text("Main display").tag("main")
                }
                Text(prefs.display == "notch"
                     ? "Uses the built-in display when it has a notch, else the one with the menu bar."
                     : "Uses the display with the menu bar, set in System Settings > Displays.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                                                        set: model.setLaunchAtLogin))
                if model.loginStatus == .requiresApproval {
                    HStack {
                        Text("Needs your OK in Login Items").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let error = model.loginError { Text(error).foregroundStyle(.red) }

                Toggle(isOn: Binding(get: { model.claudeHookInstalled }, set: model.setClaudeHook)) {
                    Text("Claude Code activity")
                    Text(model.claudeHookInstalled
                         ? "On: a hook in ~/.claude/settings.json tells DynamicMac what Claude Code is doing. Nothing leaves your Mac."
                         : "Adds a small hook to ~/.claude/settings.json, with a backup next to it.")
                }
                if let error = model.claudeError { Text(error).foregroundStyle(.red) }
            }

            UpdateSection(prefs: prefs, updates: .shared)

            Section("About") {
                LabeledContent("Version", value: model.version)
                LabeledContent("Source") {
                    Link("github.com/gaelp1986/DynamicMac", destination: URL(string: "https://github.com/gaelp1986/DynamicMac")!)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, idealWidth: 460, minHeight: 360, idealHeight: 640)
    }
}

private struct ShortcutSection: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: SettingsModel
    @ObservedObject var service: ShortcutService

    var body: some View {
        Section {
            ForEach(ShortcutAction.allCases, id: \.self) { action in
                let shortcut = prefs.shortcuts[action.rawValue].flatMap(Shortcut.init(saved:))
                let recording = model.recording == action
                LabeledContent {
                    HStack(spacing: 6) {
                        Button(recording ? "Press keys…" : shortcut?.label ?? "Set…") { model.record(action) }
                            .accessibilityLabel("\(action.title): \(shortcut?.label ?? "not set")")
                        Button {
                            model.stopRecording()
                            prefs.shortcuts[action.rawValue] = nil
                        } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .opacity(shortcut == nil ? 0 : 1).disabled(shortcut == nil)
                            .accessibilityLabel("Remove the shortcut for \(action.title)")
                    }
                } label: {
                    Text(action.title)
                    if recording {
                        Text(model.recordingHint ?? "Esc to cancel")
                    } else if service.failed.contains(action) {
                        Text("macOS won't allow these keys. Try others").foregroundStyle(.red)
                    }
                }
            }
            Picker("Timer length", selection: $prefs.shortcutMinutes) {
                ForEach(CountdownService.presets, id: \.self) { Text("\($0) min").tag($0) }
            }
            if prefs.shortcuts.isEmpty {
                HStack {
                    Text("Suggested: ⌃⌥⌘ with I, P, →, ← and T").foregroundStyle(.secondary)
                    Spacer()
                    Button("Use these") {
                        model.stopRecording()
                        prefs.shortcuts = ShortcutAction.suggested
                    }
                }
            }
        } header: {
            Text("Keyboard shortcuts")
        } footer: {
            Text("These work in every app. No permission needed.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct ClipboardSection: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var clipboard: ClipboardService

    var body: some View {
        Section("Clipboard") {
            Toggle(isOn: $prefs.clipboard) {
                Text("Clipboard history")
                Text("Keeps the last \(ClipboardService.limit) texts you copied in the island, until you quit. Nothing is saved or sent. Copies that apps mark as private, as most password managers do, are skipped")
            }
            if prefs.clipboard, clipboard.access != .fine {
                HStack {
                    Text(clipboard.access == .denied ? "DynamicMac isn't allowed to read the clipboard. Change it under Paste from Other Apps."
                                                     : "Set DynamicMac to Allow under Paste from Other Apps. Until then nothing is read, or macOS would ask at every copy.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }
}

private struct LevelSection: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var levels: LevelService

    var body: some View {
        Section("Volume and brightness") {
            Toggle(isOn: Binding(get: { prefs.levels }, set: { on in
                prefs.levels = on
                if on, !levels.handlesKeys { LevelService.askForAccess() }
            })) {
                Text("Show in the notch")
                Text("Replaces macOS's pop-up when you press the volume and brightness keys")
            }
            if prefs.levels, !levels.handlesKeys {
                HStack {
                    Text("To replace the pop-up, allow DynamicMac under Accessibility. It only receives the special keys, such as volume and brightness, never what you type. Until then, macOS's pop-up shows too.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }
}

/// Five sliders for one app at a time, or for every app without settings of its own.
private struct EqualizerSection: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: SettingsModel
    @ObservedObject var service: EqualizerService

    var body: some View {
        let app = model.equalizerApp
        let own = saved[app]
        Section {
            Toggle(isOn: $prefs.equalizer) {
                Text("Equalizer")
                Text("Changes how each app sounds. macOS asks for System Audio Recording, which this needs; nothing is recorded")
            }
            if prefs.equalizer {
                status
                Toggle(isOn: Binding(get: { prefs.equalizerPerOutput }, set: setPerOutput)) {
                    Text("Separate settings for headphones")
                    Text("For Bluetooth sound and wired headphones. Everything else counts as speakers")
                }
                if prefs.equalizerPerOutput {
                    Picker("Settings for", selection: $model.equalizerHeadphones) {
                        Text("Speakers").tag(false)
                        Text("Headphones").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                Picker("App", selection: $model.equalizerApp) {
                    Text("All other apps").tag(Equalizer.everythingElse)
                    ForEach(model.equalizerApps, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Preset", selection: preset(app)) {
                    if Equalizer.preset(for: shown(app)) == nil { Text("Custom").tag("") }
                    ForEach(Equalizer.presets, id: \.name) { Text($0.name).tag($0.name) }
                }
                ForEach(Array(Equalizer.bands.enumerated()), id: \.offset) { band, name in
                    LabeledContent(name) {
                        HStack {
                            Slider(value: gain(app, band), in: Equalizer.range) { Text(name) }
                                .labelsHidden()
                            Text(String(format: "%+.0f dB", shown(app)[band].rounded() + 0)) // + 0 turns "-0" into "+0".
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                        }
                    }
                }
                HStack {
                    if !app.isEmpty, own == nil {
                        Text("Uses the settings of All other apps until you change it").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset") { save(nil, app) }.disabled(own == nil)
                }
            }
        } header: {
            Text("Equalizer")
        }
    }

    private func shown(_ app: String) -> [Double] {
        saved[app] ?? saved[Equalizer.everythingElse] ?? Equalizer.flat
    }

    private var editsHeadphones: Bool { prefs.equalizerPerOutput && model.equalizerHeadphones }
    private var saved: [String: [Double]] { editsHeadphones ? prefs.equalizerHeadphoneGains : prefs.equalizerGains }

    private func save(_ gains: [Double]?, _ app: String) {
        guard saved[app] != gains else { return }
        if editsHeadphones { prefs.equalizerHeadphoneGains[app] = gains } else { prefs.equalizerGains[app] = gains }
    }

    /// Headphones start from what they sounded like until now.
    private func setPerOutput(_ on: Bool) {
        if on, prefs.equalizerHeadphoneGains.isEmpty { prefs.equalizerHeadphoneGains = prefs.equalizerGains }
        prefs.equalizerPerOutput = on
    }

    private func preset(_ app: String) -> Binding<String> {
        Binding(get: { Equalizer.preset(for: shown(app)) ?? "" }, set: { name in
            if let preset = Equalizer.presets.first(where: { $0.name == name }) { save(preset.gains, app) }
        })
    }

    private func gain(_ app: String, _ band: Int) -> Binding<Double> {
        Binding(get: { shown(app)[band] }, set: { value in
            var gains = shown(app)
            gains[band] = value.rounded() // Whole decibels, so there are few steps while dragging.
            save(gains, app)
        })
    }

    @ViewBuilder private var status: some View {
        switch service.status {
        case .listening:
            HStack {
                Text("Waiting to hear sound. If something is playing, allow DynamicMac under System Audio Recording Only.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        case .failed:
            Text("macOS wouldn't let the equalizer use this sound output, so apps sound as usual.").font(.callout).foregroundStyle(.secondary)
        case .unsupported:
            Text("The equalizer needs macOS 14.2 or later.").font(.callout).foregroundStyle(.secondary)
        case .off, .idle, .working:
            EmptyView()
        }
    }
}

/// Shown under the weather switch when Location access is off, since the island then just shows no weather.
private struct WeatherPermissionHint: View {
    @ObservedObject var weather: WeatherService

    var body: some View {
        if weather.status == .denied {
            HStack {
                Text("Location access is off for DynamicMac, so no weather can be shown.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}
