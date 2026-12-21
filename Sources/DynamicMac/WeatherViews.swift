import SwiftUI

/// "· ☀︎ 12°" after the date in the open island's header. Shows nothing without a recent reading,
/// so a denied permission or a failed request just leaves the date on its own.
struct WeatherGlance: View {
    @ObservedObject var weather: WeatherService
    @ObservedObject var preferences = Preferences.shared

    var body: some View {
        if let now = weather.shown {
            let unit = preferences.temperatureUnit
            HStack(spacing: 4) {
                Text("·")
                Image(systemName: now.symbol).symbolRenderingMode(.multicolor)
                Text(WeatherService.Conditions.degrees(now.temperature, unit: unit)).monospacedDigit()
            }
            .help(tooltip(now, unit: unit))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tooltip(now, unit: unit))
        }
    }

    private func tooltip(_ now: WeatherService.Conditions, unit: String) -> String {
        var text = "\(now.summary), \(WeatherService.Conditions.degrees(now.temperature, unit: unit))"
        if let high = now.high, let low = now.low {
            text += " · H \(WeatherService.Conditions.degrees(high, unit: unit)) L \(WeatherService.Conditions.degrees(low, unit: unit))"
        }
        return text
    }
}
