import ServiceManagement
import SwiftUI

/// What the settings window shows beyond Preferences: states that live outside the app and the errors from changing them.
/// Made when the window opens and freed when it closes.
final class SettingsModel: ObservableObject {
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var loginError: String?
    @Published private(set) var claudeHookInstalled = ClaudeHooks.isInstalled
    @Published private(set) var claudeError: String?

    /// Both can change elsewhere: Login Items in System Settings, or someone editing ~/.claude/settings.json.
    func refresh() {
        let status = SMAppService.mainApp.status
        if status != loginStatus { loginStatus = status }
        let installed = ClaudeHooks.isInstalled
        if installed != claudeHookInstalled { claudeHookInstalled = installed }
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
                Toggle(isOn: $prefs.airPods) {
                    Text("AirPods and headphones")
                    Text("Shows the name and battery when Bluetooth headphones connect")
                }
            }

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
                Text("Glass shows when the island opens. Closed, it stays black to match the notch.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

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
