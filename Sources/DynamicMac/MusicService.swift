import AppKit
import ImageIO

/// The app a track plays in: Music, Spotify, a browser, anything that shows up in Control Center.
struct SourceApp: Equatable {
    let bundleID: String
    let name: String
    let icon: NSImage?

    static func == (a: SourceApp, b: SourceApp) -> Bool { a.bundleID == b.bundleID }

    private static var known: [String: SourceApp] = [:]

    /// Looked up once per app, since the view asks for the name and icon on every redraw.
    static func resolve(bundleID: String, pid: pid_t) -> SourceApp {
        let running = pid > 0 ? NSRunningApplication(processIdentifier: pid) : nil
        let id = bundleID.isEmpty ? running?.bundleIdentifier ?? "" : bundleID
        if let app = known[id] { return app }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) ?? running?.bundleURL
        let name = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName
            ?? url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? running?.localizedName ?? "the player"
        let app = SourceApp(bundleID: id, name: name, icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) })
        if !id.isEmpty { known[id] = app }
        return app
    }
}

struct Track: Equatable {
    var app: SourceApp
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var position: TimeInterval
    var isPlaying: Bool
    var fetchedAt: Date

    func position(at date: Date) -> TimeInterval {
        let p = isPlaying ? position + date.timeIntervalSince(fetchedAt) : position
        return duration > 0 ? min(max(0, p), duration) : max(0, p)
    }

    var coverKey: NSString { [app.bundleID, title, artist, album].joined(separator: "\u{1F}") as NSString }

    func isSameSong(as other: Track?) -> Bool {
        guard let other else { return false }
        return app == other.app && title == other.title && artist == other.artist && album == other.album
    }
}

/// Whatever macOS shows as Now Playing in Control Center: Music, Spotify, videos in Safari or Chrome, and so on.
/// Everything comes from NowPlayingHelper as it happens, so there is no polling and no AppleScript.
final class MusicService: ObservableObject {
    @Published private(set) var track: Track?
    /// Just after a song change this is still the previous cover, until the new one is ready.
    @Published private(set) var cover: Cover?
    /// Where the progress bar is being dragged to, from 0 to 1. Keeps the island open meanwhile.
    @Published var scrub: Double?
    /// True when the helper keeps failing, for example if a macOS update closes the way it reads Now Playing.
    @Published private(set) var isUnavailable = false

    private let helper = NowPlayingHelper()
    /// Separate, so decoding a large cover never holds up the island.
    private let artworkQueue = DispatchQueue(label: "dynamicmac.artwork")
    private var songChangedAt = Date()
    private var hasCurrentCover = false
    private var staleCoverExpiry: DispatchWorkItem?
    /// Recent covers, so going back to a song shows its cover at once.
    private let covers: NSCache<NSString, Cover> = {
        let cache = NSCache<NSString, Cover>()
        cache.countLimit = 50
        return cache
    }()
    private var isDemo = false

    func start() {
        helper.onMessage = { [weak self] in self?.received($0) }
        helper.onAvailabilityChange = { [weak self] in self?.isUnavailable = !$0 }
        helper.start()
        // Some players vanish without telling Now Playing; ask again when one quits.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let self, let track = self.track, quit?.bundleIdentifier == track.app.bundleID { self.helper.send("refresh") }
        }
    }

    func playPause() { command("toggle") }
    func next() { command("next") }
    func previous() { command("previous") }

    func finishScrub() {
        guard let fraction = scrub else { return }
        scrub = nil
        guard var current = track, current.duration > 0 else { return }
        current.position = fraction * current.duration
        current.fetchedAt = Date()
        track = current // Move the bar now rather than after the player answers.
        command("seek \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), current.position))")
    }

    func openPlayer() {
        let id = track?.app.bundleID ?? "com.apple.Music"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func command(_ line: String) {
        guard !isDemo else { return }
        helper.send(line)
    }

    /// For opening the island: the helper already pushes every change, so this only guards against
    /// a player that stopped reporting. One cheap read, and only if nothing came in for a while.
    func refreshIfStale() {
        guard !isDemo, let track, Date().timeIntervalSince(track.fetchedAt) > 30 else { return }
        helper.send("refresh")
    }

    private func received(_ message: [String: Any]) {
        guard let title = message["title"] as? String, !title.isEmpty else { return apply(nil) }
        let app = SourceApp.resolve(bundleID: message["app"] as? String ?? "",
                                    pid: (message["pid"] as? NSNumber)?.int32Value ?? 0)
        let new = Track(app: app, title: title, artist: message["artist"] as? String ?? "",
                        album: message["album"] as? String ?? "",
                        duration: (message["duration"] as? NSNumber)?.doubleValue ?? 0,
                        position: (message["position"] as? NSNumber)?.doubleValue ?? 0,
                        isPlaying: (message["playing"] as? NSNumber)?.boolValue ?? false, fetchedAt: Date())
        apply(new)
        // The helper sends a cover once per song, so decode it whenever one comes.
        if let artwork = message["artwork"] as? String { loadArtwork(artwork, for: new) }
    }

    private func apply(_ new: Track?) {
        let sameSong = new?.isSameSong(as: track) ?? false
        if new != track { track = new }
        guard !sameSong else { return }
        if let new { NSLog("DynamicMac: now playing in %@ (%@): %@", new.app.name, new.isPlaying ? "playing" : "paused", new.title) }
        songChangedAt = Date()
        scrub = nil // That drag was meant for the previous song.
        staleCoverExpiry?.cancel()
        let cached = new.flatMap { covers.object(forKey: $0.coverKey) }
        hasCurrentCover = cached != nil
        if new == nil || cached != nil {
            cover = cached
        } else {
            // Keep the old cover briefly so there is no gap, but not long enough to mislead.
            let expiry = DispatchWorkItem { [weak self] in self?.cover = nil }
            staleCoverExpiry = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: expiry)
        }
    }

    private func loadArtwork(_ base64: String, for song: Track) {
        artworkQueue.async { [weak self] in
            let loaded = Data(base64Encoded: base64).flatMap(Self.thumbnail)
            DispatchQueue.main.async {
                guard let self, let loaded else { return }
                self.covers.setObject(loaded, forKey: song.coverKey)
                guard song.isSameSong(as: self.track) else { return }
                self.staleCoverExpiry?.cancel()
                if !self.hasCurrentCover {
                    NSLog("DynamicMac: cover ready after %.2f s", Date().timeIntervalSince(self.songChangedAt))
                }
                self.hasCurrentCover = true
                self.cover = loaded
            }
        }
    }

    func showDemo() {
        isDemo = true
        track = Track(app: SourceApp.resolve(bundleID: "com.apple.Music", pid: 0), title: "Midnight Drive",
                      artist: "Sample Artist", album: "Demo", duration: 214, position: 71, isPlaying: true,
                      fetchedAt: Date())
    }

    /// Checks the dimensions before decoding: a tiny file can expand to gigabytes.
    private static func thumbnail(_ data: Data) -> Cover? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width <= 8000,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height <= 8000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 256,
              ] as CFDictionary) else { return nil }
        return Cover(image)
    }
}
