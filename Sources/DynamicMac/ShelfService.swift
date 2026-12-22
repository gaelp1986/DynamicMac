import AppKit
import QuickLookThumbnailing

/// Files parked in the island to drag out later. Only links to them are kept, in memory: the files stay where they are,
/// nothing is copied or written down, and quitting empties the shelf.
final class ShelfService: NSObject, ObservableObject {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        var image: NSImage
        var name: String { url.lastPathComponent }
    }

    static let limit = 30

    @Published private(set) var items: [Item] = []
    /// Files are being dragged out of the shelf, so the island must not offer itself as the place to drop them.
    private(set) var isDragging = false

    /// Newest first. A file already there moves to the front.
    func add(_ urls: [URL]) {
        var seen: Set<URL> = []
        let new = urls.map(\.standardizedFileURL).filter { $0.isFileURL && seen.insert($0).inserted }
        guard !new.isEmpty else { return }
        let added = new.map { url in
            items.first { $0.url == url } ?? Item(url: url, image: NSWorkspace.shared.icon(forFile: url.path))
        }
        let known = Set(items.map(\.id))
        items = Array((added + items.filter { !seen.contains($0.url) }).prefix(Self.limit))
        for item in items where !known.contains(item.id) { loadThumbnail(item) }
    }

    func remove(_ item: Item) { items.removeAll { $0.id == item.id } }
    func clear() { items = [] }

    /// Files may have been moved or deleted since. Checked when the island opens, and off the main thread,
    /// because a disconnected network drive can take a long time to answer.
    func dropMissing() {
        guard !items.isEmpty else { return }
        let checked = items
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let missing = Set(checked.filter { !FileManager.default.fileExists(atPath: $0.url.path) }.map(\.id))
            guard !missing.isEmpty else { return }
            DispatchQueue.main.async { self?.items.removeAll { missing.contains($0.id) } }
        }
    }

    /// Made by a separate macOS process, so a damaged file can't harm this one.
    private func loadThumbnail(_ item: Item) {
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 40, height: 40), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] result, _ in
            guard let image = result?.nsImage else { return } // Keeps the icon.
            DispatchQueue.main.async {
                guard let self, let i = self.items.firstIndex(where: { $0.id == item.id }) else { return }
                self.items[i].image = image
            }
        }
    }
}

extension ShelfService: NSDraggingSource {
    /// The service is the source, not the view under the pointer, since the island closes while the drag goes on.
    func beginDrag(_ dragged: [Item], from view: NSView, event: NSEvent) {
        guard !dragged.isEmpty, !isDragging else { return }
        isDragging = true
        let point = view.convert(event.locationInWindow, from: nil)
        let entries = dragged.enumerated().map { i, item in
            let entry = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            let offset = CGFloat(min(i, 4)) * 4
            entry.setDraggingFrame(NSRect(x: point.x - 20 + offset, y: point.y - 20 + offset, width: 40, height: 40), contents: item.image)
            return entry
        }
        view.beginDraggingSession(with: entries, event: event, source: self)
    }

    /// Copies only: dragging out must never move or delete the original.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        dropMissing()
    }
}
