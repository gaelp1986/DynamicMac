import Foundation
import IOKit.ps

final class BatteryService: ObservableObject {
    /// nil on Macs without a battery.
    @Published private(set) var percent: Int?
    @Published private(set) var isPluggedIn = false

    var onPowerSourceChange: (() -> Void)?

    init() {
        update()
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<BatteryService>.fromOpaque(context).takeUnretainedValue().update()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func update() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = d[kIOPSMaxCapacityKey] as? Int, maximum > 0, maximum < 1_000_000 else { continue }
            let plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let changed = percent != nil && plugged != isPluggedIn
            // Assigning a @Published value redraws the island even when it is the same, and this runs often.
            // Clamped first: any process can publish a power source, and a huge value would overflow and trap.
            let level = min(max(current, 0), maximum) * 100 / maximum
            if level != percent { percent = level }
            if plugged != isPluggedIn { isPluggedIn = plugged }
            if changed { onPowerSourceChange?() }
            return
        }
    }

    var symbol: String {
        if isPluggedIn { return "battery.100percent.bolt" }
        switch percent ?? 100 {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
