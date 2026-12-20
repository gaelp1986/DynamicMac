import SwiftUI
import UniformTypeIdentifiers

/// Shown instead of the usual rows while files are dragged to the notch.
struct DropContent: View {
    @ObservedObject var drop: DropService
    let notchHeight: CGFloat

    var body: some View {
        let targeted = drop.isTargeted
        VStack(spacing: 6) {
            icon
                .frame(width: 40, height: 40)
                .scaleEffect(targeted ? 1.15 : 1)
            Text("AirDrop").font(.system(size: 14, weight: .semibold))
            Text(targeted ? "Release to choose a device" : "Drop files here to send")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.blue.opacity(targeted ? 0.35 : 0.1))
                .strokeBorder(.blue.opacity(targeted ? 0.9 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [6, 4]))
        )
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { drop.isTargeted }, set: { drop.isTargeted = $0 }),
                perform: drop.airDrop)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: targeted)
        .padding(EdgeInsets(top: notchHeight + 4, leading: 18, bottom: 16, trailing: 18))
    }

    /// The system's own AirDrop icon, so the zone is recognisable at a glance.
    @ViewBuilder private var icon: some View {
        if let image = DropService.airDropIcon {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            Image(systemName: "dot.radiowaves.up.forward").font(.system(size: 30, weight: .medium)).foregroundStyle(.blue)
        }
    }
}
