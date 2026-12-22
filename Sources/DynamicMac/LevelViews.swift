import SwiftUI

/// Volume or brightness either side of the notch: the icon and number, then a bar.
struct LevelCompact: View {
    @ObservedObject var levels: LevelService

    var body: some View {
        if let change = levels.change {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    LevelIcon(change: change)
                    Text("\(Int((change.level * 100).rounded()))").opacity(change.muted ? 0.5 : 0.9)
                }
                Spacer()
                LevelBar(change: change).frame(width: 58, height: 5)
            }
            .levelAccessibility(change)
        }
    }
}

/// The same in the open island's header, where the date usually is.
struct LevelHeader: View {
    let change: LevelChange

    var body: some View {
        HStack(spacing: 6) {
            LevelIcon(change: change)
            LevelBar(change: change).frame(width: 70, height: 5)
        }
        .foregroundStyle(.white)
        .levelAccessibility(change)
    }
}

private struct LevelIcon: View {
    let change: LevelChange

    var body: some View {
        // As wide as the widest symbol, so the number doesn't jump as the waves come and go.
        Image(systemName: change.symbol)
            .font(.system(size: change.output == nil ? 12 : 14, weight: .semibold)) // Device icons have finer detail.
            .opacity(crossed ? 0.45 : 1)
            .overlay { if crossed { Capsule().frame(width: 1.8, height: 19).rotationEffect(.degrees(-45)) } }
            .frame(width: 24, alignment: .leading)
    }

    /// Most device icons have no muted version, so the slash is drawn over them.
    private var crossed: Bool { change.isSilent && change.output != nil }
}

private struct LevelBar: View {
    let change: LevelChange

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white.opacity(change.muted ? 0.4 : 1)).frame(width: geo.size.width * change.level)
            }
        }
    }
}

private extension View {
    func levelAccessibility(_ change: LevelChange) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(change.kind == .volume ? "Volume" : "Brightness")
            .accessibilityValue(change.muted ? "Muted" : "\(Int((change.level * 100).rounded())) percent")
    }
}
