import AppKit
import SwiftUI

/// The shelf's row in the open island: a tile per file, and "All" to drag every one at once.
struct ShelfRow: View {
    @ObservedObject var shelf: ShelfService

    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(shelf.items) { item in
                        ShelfTile(item: item)
                            .overlay(ShelfDragArea(shelf: shelf, items: [item], menuItem: item))
                            .help(item.name)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(item.name)
                            .accessibilityAction(named: "Remove from shelf") { shelf.remove(item) }
                    }
                }
            }
            if shelf.items.count > 1 {
                Label("All \(shelf.items.count)", systemImage: "square.stack.3d.up.fill")
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.white.opacity(0.14)))
                    .overlay(ShelfDragArea(shelf: shelf, items: shelf.items, menuItem: nil))
                    .help("Drag all files out")
            }
            Button(action: shelf.clear) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 24)
                    .background(Circle().fill(.white.opacity(0.14)))
            }
            .buttonStyle(IslandButtonStyle())
            .help("Empty the shelf. The files stay where they are")
            .accessibilityLabel("Empty the shelf")
        }
        .font(.system(size: 11, weight: .semibold))
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: shelf.items.map(\.id))
    }
}

private struct ShelfTile: View {
    let item: ShelfService.Item

    var body: some View {
        VStack(spacing: 2) {
            Image(nsImage: item.image).resizable().scaledToFit().frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(item.name).font(.system(size: 9, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(width: 58, height: 52)
    }
}

/// SwiftUI can only drag one item out and doesn't say when that ends, so AppKit does the dragging.
private struct ShelfDragArea: NSViewRepresentable {
    let shelf: ShelfService
    let items: [ShelfService.Item]
    /// The file its right-click menu is about.
    let menuItem: ShelfService.Item?

    func makeNSView(context: Context) -> ShelfDragView { ShelfDragView() }
    func updateNSView(_ view: ShelfDragView, context: Context) {
        view.shelf = shelf
        view.items = items
        view.menuItem = menuItem
    }
}

private final class ShelfDragView: NSView {
    weak var shelf: ShelfService?
    var items: [ShelfService.Item] = []
    var menuItem: ShelfService.Item?
    private var pressedAt: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressedAt = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { pressedAt = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        pressedAt = nil
        shelf?.beginDrag(items, from: self, event: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard menuItem != nil else { return nil }
        let menu = NSMenu()
        for (title, action) in [("Show in Finder", #selector(showInFinder)), ("Remove from Shelf", #selector(removeFromShelf))] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func showInFinder() { if let menuItem { NSWorkspace.shared.activateFileViewerSelecting([menuItem.url]) } }
    @objc private func removeFromShelf() { if let menuItem { shelf?.remove(menuItem) } }
}
