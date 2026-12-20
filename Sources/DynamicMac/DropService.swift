import AppKit
import UniformTypeIdentifiers

/// Sends files dropped on the island through AirDrop.
final class DropService: ObservableObject {
    /// A file drag is over the AirDrop zone.
    @Published var isTargeted = false

    static let airDropIcon = NSSharingService(named: .sendViaAirDrop)?.image

    private let dragPasteboard = NSPasteboard(name: .drag)
    /// The drag pasteboard's changeCount when the current mouse press began.
    private var pressChangeCount = 0
    /// Whether this press is dragging files; nil until a drag is seen near the notch.
    private var pressCarriesFiles: Bool?

    /// One changeCount read per click, so a later plain drag can't be mistaken for an old file drag.
    func mouseDown() {
        pressChangeCount = dragPasteboard.changeCount
        pressCarriesFiles = nil
    }

    /// Returns whether the press that just ended was a file drag.
    func mouseUp() -> Bool {
        defer { pressCarriesFiles = nil }
        // The zone may vanish before SwiftUI reports the drag leaving it. Every click lands here, so publish only a change.
        if isTargeted { isTargeted = false }
        return pressCarriesFiles == true
    }

    /// Only called near the notch. The pasteboard is read once per drag, as soon as one has started.
    var isDraggingFiles: Bool {
        if let pressCarriesFiles { return pressCarriesFiles }
        guard dragPasteboard.changeCount != pressChangeCount else { return false } // No drag yet.
        let files = dragPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        pressCarriesFiles = files
        NSLog("DynamicMac: drag near the notch, files: %@", files ? "yes" : "no")
        return files
    }

    func airDrop(_ providers: [NSItemProvider]) -> Bool {
        let providers = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !providers.isEmpty else { return false }
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url, url.isFileURL { urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { Self.share(urls) }
        return true
    }

    private static func share(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else {
            NSLog("DynamicMac: AirDrop can't send %d file(s)", urls.count)
            return
        }
        NSLog("DynamicMac: AirDrop %d file(s)", urls.count)
        // No window or activation needed: the picker activates this accessory app and comes to the front itself.
        service.perform(withItems: urls)
    }
}
