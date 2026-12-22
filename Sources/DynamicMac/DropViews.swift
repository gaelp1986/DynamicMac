import SwiftUI
import UniformTypeIdentifiers

/// Shown instead of the usual rows while files are dragged to the notch.
struct DropContent: View {
    @ObservedObject var drop: DropService
    let shelf: ShelfService
    let showsAirDrop: Bool
    let showsShelf: Bool
    let notchHeight: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            if showsAirDrop {
                zone(.airDrop, title: "AirDrop", hint: "Drop files here to send", release: "Release to choose a device",
                     color: .blue, perform: drop.airDrop) { icon }
            }
            if showsShelf {
                zone(.shelf, title: "Shelf", hint: "Drop files here for later", release: "Release to keep them here",
                     color: .orange, perform: { DropService.load($0, then: shelf.add) }) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 26, weight: .medium)).foregroundStyle(.orange)
                }
            }
        }
        .padding(EdgeInsets(top: notchHeight + 4, leading: 18, bottom: 16, trailing: 18))
    }

    private func zone(_ zone: DropService.Zone, title: String, hint: String, release: String, color: Color,
                      perform: @escaping ([NSItemProvider]) -> Bool, @ViewBuilder icon: () -> some View) -> some View {
        let targeted = drop.target == zone
        return VStack(spacing: 6) {
            icon()
                .frame(width: 40, height: 40)
                .scaleEffect(targeted ? 1.15 : 1)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(targeted ? release : hint)
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(color.opacity(targeted ? 0.35 : 0.1))
                .strokeBorder(color.opacity(targeted ? 0.9 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [6, 4]))
        )
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { drop.target == zone }, set: { drop.setTargeted(zone, $0) }), perform: perform)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: targeted)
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
