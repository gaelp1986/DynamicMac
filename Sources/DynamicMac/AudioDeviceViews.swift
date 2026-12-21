import SwiftUI

/// The headphones popup: the device icon and a battery ring beside the notch, and a line below it
/// with the name and each bud's level, like an iPhone's AirPods card squeezed into the notch.
struct AudioDeviceCompact: View {
    /// The name line hangs below the notch, so the island grows by this much while it shows.
    static let extraHeight: CGFloat = 24

    @ObservedObject var service: AudioDeviceService
    let notchHeight: CGFloat

    var body: some View {
        if let popup = service.popup {
            let connected = popup.kind == .connected
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Image(systemName: popup.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(connected ? .white : .white.opacity(0.45))
                    Spacer()
                    if connected, let level = popup.battery.headline {
                        BatteryRing(level: level)
                    } else if !connected {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(height: notchHeight)
                HStack(spacing: 8) {
                    Text(popup.name).lineLimit(1)
                    Spacer(minLength: 4)
                    if connected { parts(popup.battery) } else {
                        Text("Disconnected").foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .frame(height: Self.extraHeight - 4)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// "L 80%  R 75%  Case 55%", leaving out what macOS didn't report. Single-battery headphones just show "Connected".
    @ViewBuilder private func parts(_ battery: HeadphoneBattery) -> some View {
        let items: [(String, Int)] = [("L", battery.left), ("R", battery.right), ("Case", battery.case)]
            .compactMap { label, level in level.map { (label, $0) } }
        if items.isEmpty {
            Text(battery.single.map { "\($0)%" } ?? "Connected").foregroundStyle(.white.opacity(0.6))
        } else {
            ForEach(items.indices, id: \.self) { i in
                let (label, level) = items[i]
                HStack(spacing: 3) {
                    Text(label).foregroundStyle(.white.opacity(0.5))
                    Text("\(level)%").foregroundStyle(level <= 20 ? .red : .white.opacity(0.85))
                }
            }
        }
    }
}

/// The level as a ring with the number inside, like the iPhone's battery widget.
struct BatteryRing: View {
    let level: Int

    var body: some View {
        let color: Color = level <= 20 ? .red : .green
        ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: 2.5)
            Circle().trim(from: 0, to: CGFloat(level) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(level)").font(.system(size: 8, weight: .bold).monospacedDigit())
        }
        .frame(width: 20, height: 20)
        .accessibilityLabel("\(level) percent")
    }
}
