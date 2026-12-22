import AppKit
import ImageIO
import os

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
        // Players without a bundle ID are told apart by process, so they are cached too.
        let key = id.isEmpty ? "pid:\(pid)" : id
        if let app = known[key] { return app }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) ?? running?.bundleURL
        let name = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName
            ?? url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? running?.localizedName ?? "the player"
        let app = SourceApp(bundleID: id, name: name, icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) })
        known[key] = app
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
    /// Playing in a web page rather than an app.
    var isWeb = false
    /// A live stream, which has no duration.
    var isLive = false

    func position(at date: Date) -> TimeInterval {
        let p = isPlaying ? position + date.timeIntervalSince(fetchedAt) : position
        return duration > 0 ? min(max(0, p), duration) : max(0, p)
    }

    var coverKey: NSString { [app.bundleID, title, artist, album].joined(separator: "\u{1F}") as NSString }

    func isSameSong(as other: Track?) -> Bool {
        guard let other else { return false }
        return app == other.app && title == other.title && artist == other.artist && album == other.album
    }

    /// Browsers whose videos show up in Now Playing. Safari is also caught by `isWeb`, since WebKit plays
    /// pages in a helper process; Chromium and Firefox report themselves.
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "company.thebrowser.Browser",
        "company.thebrowser.dia", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly", "app.zen-browser.zen", "com.microsoft.edgemac", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.kagi.kagimacOS", "org.chromium.Chromium",
    ]

    private var isFromWeb: Bool {
        isWeb || Self.browsers.contains(app.bundleID) || app.bundleID.hasPrefix("com.google.Chrome")
    }

    /// YouTube reports each ad as an ordinary item: the ad's own title, its advertiser as the artist and the
    /// ad's thumbnail as the cover, with nothing marking it as an ad. Ads are short and songs rarely are,
    /// so a short video in a browser is taken for an ad. Apps such as Music and Spotify are never affected.
    var looksLikeAd: Bool {
        guard isFromWeb else { return false }
        if artist.hasPrefix("YouTube Ads") { return true }
        return duration > 0 && duration <= 65
    }

    /// Whether the cover the player sends can be shown. A web page sends the cover a moment before the
    /// duration, so its cover waits until the duration says it is not an ad.
    var mayShowCover: Bool {
        guard isFromWeb else { return true }
        return !looksLikeAd && (duration > 0 || isLive)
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
    /// Counts covers sent to the queue, so one already replaced by a newer cover is never decoded.
    private let artworkGeneration = OSAllocatedUnfairLock(initialState: 0)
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
    /// The current song's cover as the player sent it, still compressed. The lock screen decodes it large;
    /// keeping large pictures for every song would cost far more memory.
    private var original: (key: NSString, data: Data)?

    private var observing = false

    /// Also turns Now Playing back on after `stop()`.
    func start() {
        if !observing {
            observing = true
            helper.onMessage = { [weak self] in self?.received($0) }
            helper.onAvailabilityChange = { [weak self] in self?.isUnavailable = !$0 }
            // Some players vanish without telling Now Playing; ask again when one quits.
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                              object: nil, queue: .main) { [weak self] note in
                let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let self, let track = self.track, quit?.bundleIdentifier == track.app.bundleID { self.helper.send("refresh") }
            }
        }
        helper.start()
    }

    /// Music is hidden in Settings: end the helper rather than keep it reading what nobody sees.
    func stop() {
        helper.stop()
        apply(nil)
    }

    func playPause() { Haptics.tap(); command("toggle") }
    func next() { Haptics.tap(); command("next") }
    func previous() { Haptics.tap(); command("previous") }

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
                        isPlaying: (message["playing"] as? NSNumber)?.boolValue ?? false, fetchedAt: Date(),
                        isWeb: (message["web"] as? NSNumber)?.boolValue ?? false,
                        isLive: (message["live"] as? NSNumber)?.boolValue ?? false)
        apply(new)
        // The helper sends a cover once per song, so decode it whenever one comes.
        if let artwork = message["artwork"] as? String { loadArtwork(artwork, for: new) }
    }

    private func apply(_ new: Track?) {
        let sameSong = new?.isSameSong(as: track) ?? false
        let wasAd = track?.looksLikeAd ?? false
        if new != track { track = new }
        guard !sameSong else {
            // A web page's duration comes after its cover: show the cover once it is known not to be an ad.
            if let new, new.looksLikeAd, !wasAd { NSLog("DynamicMac: hiding the cover of what looks like an ad") }
            if let new, !hasCurrentCover || new.looksLikeAd { showCachedCover(for: new) }
            return
        }
        if let new {
            NSLog("DynamicMac: now playing in %@ (%@)%@", new.app.name, new.isPlaying ? "playing" : "paused",
                  new.looksLikeAd ? ", looks like an ad" : "")
        }
        songChangedAt = Date()
        scrub = nil // That drag was meant for the previous song.
        staleCoverExpiry?.cancel()
        let cached = new.flatMap { $0.mayShowCover ? covers.object(forKey: $0.coverKey) : nil }
        hasCurrentCover = cached != nil
        if new == nil || cached != nil || new?.looksLikeAd == true {
            // No ad cover, and not the previous song's cover either: that song is not what is playing.
            cover = cached
        } else {
            // Keep the old cover briefly so there is no gap, but not long enough to mislead.
            let expiry = DispatchWorkItem { [weak self] in self?.cover = nil }
            staleCoverExpiry = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: expiry)
        }
    }

    private func loadArtwork(_ base64: String, for song: Track) {
        let generation = artworkGeneration.withLock { $0 += 1; return $0 }
        artworkQueue.async { [weak self] in
            guard let self, self.artworkGeneration.withLock({ $0 }) == generation else { return }
            let data = Data(base64Encoded: base64)
            let loaded = data.flatMap { Self.decode($0, maxSize: 256) }.map(Cover.init)
            DispatchQueue.main.async {
                guard let data, let loaded else { return }
                self.original = data.count <= 4_000_000 ? (song.coverKey, data) : nil
                self.covers.setObject(loaded, forKey: song.coverKey)
                // The current state, since the duration may have come in while this decoded.
                guard let current = self.track, song.isSameSong(as: current), current.mayShowCover else { return }
                self.staleCoverExpiry?.cancel()
                if !self.hasCurrentCover {
                    NSLog("DynamicMac: cover ready after %.2f s", Date().timeIntervalSince(self.songChangedAt))
                }
                self.hasCurrentCover = true
                self.cover = loaded
            }
        }
    }

    /// Shows the current song's cover once it may be shown, and takes it away if it turns out to be an ad's.
    private func showCachedCover(for song: Track) {
        guard song.mayShowCover else {
            if song.looksLikeAd, cover != nil || hasCurrentCover {
                staleCoverExpiry?.cancel()
                hasCurrentCover = false
                cover = nil
            }
            return
        }
        guard let cached = covers.object(forKey: song.coverKey) else { return }
        staleCoverExpiry?.cancel()
        hasCurrentCover = true
        cover = cached
    }

    /// The current cover, large. Nil when there is none, it is an ad's, or it may belong to the previous song.
    func largeCover(maxSize: Int, completion: @escaping (CGImage?) -> Void) {
        guard let track, track.mayShowCover, cover != nil, let original, original.key == track.coverKey else { return completion(nil) }
        artworkQueue.async {
            let image = Self.decode(original.data, maxSize: maxSize)
            DispatchQueue.main.async { completion(image) }
        }
    }

    func showDemo(cover: Cover? = nil) {
        isDemo = true
        self.cover = cover
        track = Track(app: SourceApp.resolve(bundleID: "com.apple.Music", pid: 0), title: "Midnight Drive",
                      artist: "Sample Artist", album: "Demo", duration: 214, position: 71, isPlaying: true,
                      fetchedAt: Date())
    }

    /// Checks the dimensions before decoding: a tiny file can expand to gigabytes.
    private static func decode(_ data: Data, maxSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width <= 8000,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height <= 8000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxSize,
              ] as CFDictionary) else { return nil }
        return image
    }
}
