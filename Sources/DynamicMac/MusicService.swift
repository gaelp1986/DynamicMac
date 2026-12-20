import AppKit
import ImageIO

struct Track: Equatable {
    var player: MusicService.Player
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var position: TimeInterval
    var isPlaying: Bool
    var fetchedAt: Date

    func position(at date: Date) -> TimeInterval {
        let p = isPlaying ? position + date.timeIntervalSince(fetchedAt) : position
        return min(max(0, p), duration)
    }

    var coverKey: NSString { [player.rawValue, title, artist, album].joined(separator: "\u{1F}") as NSString }

    func isSameSong(as other: Track?) -> Bool {
        guard let other else { return false }
        return player == other.player && title == other.title && artist == other.artist && album == other.album
    }
}

/// Reads and controls Music and Spotify through AppleScript.
/// Both apps broadcast a notification on every change, so there is no constant polling.
final class MusicService: ObservableObject {
    enum Player: String, CaseIterable {
        case music = "Music"
        case spotify = "Spotify"

        var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
        var notification: Notification.Name {
            .init(self == .music ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged")
        }
        /// Asked on the main thread, because elsewhere macOS sometimes wrongly answers no.
        /// Nothing on the main thread waits for the script queues, so this can't deadlock.
        var isRunning: Bool {
            func check() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
            return Thread.isMainThread ? check() : DispatchQueue.main.sync(execute: check)
        }
    }

    @Published private(set) var track: Track?
    /// Just after a song change this is still the previous cover, until the new one is ready.
    @Published private(set) var cover: Cover?
    /// Where the progress bar is being dragged to, from 0 to 1. Keeps the island open meanwhile.
    @Published var scrub: Double?
    @Published private(set) var permissionDenied = false

    private let queue = DispatchQueue(label: "dynamicmac.music")
    /// Separate, so a slow cover never holds up the controls.
    private let artworkQueue = DispatchQueue(label: "dynamicmac.artwork")
    /// Players whose permission prompt has been answered. Only used on `queue`.
    private var answered: Set<Player> = []
    private var refreshScheduled = false
    private var isRefreshing = false
    private var needsAnotherRefresh = false
    private var isLoadingArtwork = false
    private var artworkAttempts = 0
    private var artworkRetry: DispatchWorkItem?
    private var songChangedAt = Date()
    private var hasCurrentCover = false
    private var staleCoverExpiry: DispatchWorkItem?
    /// Recent covers, so going back to a song shows its cover at once.
    private let covers: NSCache<NSString, Cover> = {
        let cache = NSCache<NSString, Cover>()
        cache.countLimit = 50
        return cache
    }()
    /// Music often has no cover yet when a song starts, so ask again quickly, then back off.
    private static let artworkRetryDelays: [TimeInterval] = [0.1, 0.15, 0.2, 0.3, 0.4, 0.6, 1, 2, 3]
    private var isDemo = false

    func start() {
        for player in Player.allCases {
            DistributedNotificationCenter.default().addObserver(forName: player.notification, object: nil, queue: .main) { [weak self] _ in
                self?.refreshSoon()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            if let self, let track = self.track, !track.player.isRunning { self.refresh() }
        }
        refresh()
    }

    func playPause() { command("playpause") }
    func next() { command("next track") }
    func previous() { command("previous track") }

    func finishScrub() {
        guard let fraction = scrub else { return }
        scrub = nil
        guard var current = track, current.duration > 0 else { return }
        current.position = fraction * current.duration
        current.fetchedAt = Date()
        track = current // Move the bar now rather than after the player answers.
        command("set player position to \(String(format: "%.2f", current.position))")
    }

    func openPlayer() {
        let player = track?.player ?? .music
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func command(_ verb: String) {
        guard !isDemo, let player = track?.player else { return }
        queue.async { [weak self] in
            guard player.isRunning else { return }
            _ = Self.run(Self.script(player, "tell application id \"\(player.bundleID)\" to \(verb)"), timeout: 5)
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    /// Skipping a track fires several notifications in a burst; handle them once.
    private func refreshSoon() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    /// For opening the island: skips the work if the track was read moments ago.
    func refreshIfStale() {
        if let track, Date().timeIntervalSince(track.fetchedAt) < 5 { return }
        refresh()
    }

    func refresh() {
        guard !isDemo else { return }
        guard !isRefreshing else { needsAnotherRefresh = true; return }
        isRefreshing = true
        let shown = track
        queue.async { [weak self] in
            guard let self else { return }
            var denied = false
            var found: [Track] = []
            // Only ask running apps: scripting a closed app would launch it.
            for player in Player.allCases where player.isRunning {
                // The first script may be waiting for someone to answer the permission prompt.
                switch Self.run(Self.statusScript(player), timeout: self.answered.contains(player) ? 5 : nil) {
                case .success(let text):
                    self.answered.insert(player)
                    if let t = Self.parse(text, player: player) { found.append(t) }
                case .failure(let error):
                    if error.isPermission {
                        denied = true
                    } else if let shown, shown.player == player, player.isRunning {
                        found.append(shown) // Most likely a hiccup, so keep what is shown.
                    }
                }
            }
            let best = Self.choose(from: found, shown: shown?.player)
            DispatchQueue.main.async {
                self.isRefreshing = false
                self.apply(best, denied: denied)
                if self.needsAnotherRefresh {
                    self.needsAnotherRefresh = false
                    self.refreshSoon()
                }
            }
        }
    }

    private static func choose(from found: [Track], shown: Player?) -> Track? {
        found.first(where: \.isPlaying) ?? found.first(where: { $0.player == shown }) ?? found.first
    }

    private func apply(_ new: Track?, denied: Bool) {
        permissionDenied = denied && new == nil
        let sameSong = new?.isSameSong(as: track) ?? false
        track = new
        guard !sameSong else { return }
        songChangedAt = Date()
        scrub = nil // That drag was meant for the previous song.
        artworkAttempts = 0
        artworkRetry?.cancel()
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
        loadArtwork()
    }

    /// One load at a time.
    private func loadArtwork() {
        guard !isLoadingArtwork, !hasCurrentCover, artworkAttempts <= Self.artworkRetryDelays.count, let song = track else { return }
        isLoadingArtwork = true
        artworkAttempts += 1
        artworkQueue.async { [weak self] in
            let loaded = Self.fetchArtwork(for: song)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLoadingArtwork = false
                if let loaded { self.covers.setObject(loaded, forKey: song.coverKey) }
                guard song.isSameSong(as: self.track) else { return self.loadArtwork() }
                if let loaded {
                    self.staleCoverExpiry?.cancel()
                    self.hasCurrentCover = true
                    self.cover = loaded
                    NSLog("DynamicMac: cover ready after %.2f s, attempt %d",
                          Date().timeIntervalSince(self.songChangedAt), self.artworkAttempts)
                    return
                }
                guard self.artworkAttempts <= Self.artworkRetryDelays.count else {
                    NSLog("DynamicMac: no cover after %d attempts", self.artworkAttempts)
                    return
                }
                let delay = Self.artworkRetryDelays[self.artworkAttempts - 1]
                let retry = DispatchWorkItem { [weak self] in self?.loadArtwork() }
                self.artworkRetry = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
            }
        }
    }

    func showDemo() {
        isDemo = true
        track = Track(player: .music, title: "Midnight Drive", artist: "Sample Artist", album: "Demo",
                      duration: 214, position: 71, isPlaying: true, fetchedAt: Date())
    }

    // MARK: AppleScript

    private struct ScriptError: Error {
        /// nil when the script timed out or never started.
        var number: Int?
        var isPermission: Bool { number == -1743 }
    }

    /// Stops first if the player has quit, because `tell` would launch it again.
    private static func script(_ player: Player, _ body: String) -> String {
        "if application id \"\(player.bundleID)\" is not running then error number -600\n" + body
    }

    /// Streams can lack any of these, so each is read on its own and falls back to a default.
    private static func read(_ variable: String, _ expression: String, default fallback: String = "\"\"") -> String {
        """
        set \(variable) to \(fallback)
        try
            set v to \(expression)
            if v is not missing value then set \(variable) to v
        end try
        """
    }

    private static let readSong = [read("n", "name of t"), read("a", "artist of t"), read("b", "album of t")]
        .joined(separator: "\n")

    private static func statusScript(_ player: Player) -> String {
        // Whole milliseconds avoid locale-dependent decimal separators.
        let duration = player == .music ? "(duration of t) * 1000" : "duration of t"
        return script(player, """
        tell application id "\(player.bundleID)"
            if player state is stopped then return ""
            try
                set t to current track
            on error number -1728
                return ""
            end try
            set s to character id 31
            set p to "paused"
            if player state is playing then set p to "playing"
            \(read("d", "round (\(duration))", default: "0"))
            \(read("x", "round (player position * 1000)", default: "0"))
            \(readSong)
            return n & s & a & s & b & s & d & s & x & s & p
        end tell
        """)
    }

    private static func parse(_ text: String, player: Player) -> Track? {
        let f = text.components(separatedBy: "\u{1F}")
        guard f.count == 6 else { return nil }
        return Track(player: player, title: f[0], artist: f[1], album: f[2],
                     duration: (Double(f[3]) ?? 0) / 1000, position: (Double(f[4]) ?? 0) / 1000,
                     isPlaying: f[5] == "playing", fetchedAt: Date())
    }

    /// nil if there is no cover, or if the player has already moved on to another song.
    private static func fetchArtwork(for song: Track) -> Cover? {
        let player = song.player
        guard player.isRunning else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dynamicmac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let source = switch player {
        case .spotify: "set u to artwork url of t\nend tell"
        case .music: """
            set d to raw data of artwork 1 of t
            end tell
            set u to ""
            set f to open for access POSIX file "\(file.path)" with write permission
            write d to f
            close access f
            """
        }
        guard case .success(let text) = run(script(player, """
        tell application id "\(player.bundleID)"
            set t to current track
            \(readSong)
            \(source)
        set s to character id 31
        return n & s & a & s & b & s & u
        """), timeout: 10) else { return nil }

        let f = text.components(separatedBy: "\u{1F}")
        guard f.count == 4, f[0] == song.title, f[1] == song.artist, f[2] == song.album else { return nil }
        switch player {
        case .spotify:
            guard let url = URL(string: f[3]), let data = ArtworkDownload.fetch(url) else { return nil }
            return thumbnail(data)
        case .music:
            guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 32_000_000,
                  let data = try? Data(contentsOf: file) else { return nil }
            return thumbnail(data)
        }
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

    /// Runs out of process so a slow player or permission prompt never freezes the island.
    private static func run(_ source: String, timeout: TimeInterval?) -> Result<String, ScriptError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return .failure(.init()) }
        let stop = DispatchWorkItem { process.terminate() }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop) }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        stop.cancel()
        guard process.terminationStatus == 0 else {
            // The message ends in the error number, like "(-1743)". The rest can contain song names.
            let number = String(decoding: errors, as: UTF8.self)
                .split(separator: "(").last.flatMap { Int($0.prefix { $0 != ")" }) }
            NSLog("DynamicMac: AppleScript failed: %@", number.map(String.init) ?? "no answer")
            return .failure(.init(number: number))
        }
        return .success(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines))
    }
}

/// Downloads a cover over https only, with limits on size and total time.
private final class ArtworkDownload: NSObject, URLSessionDataDelegate {
    private static let maxBytes = 10_000_000
    private var data = Data()
    private var succeeded = false
    private let done = DispatchSemaphore(value: 0)

    /// Blocks, so never call it on the main thread.
    static func fetch(_ url: URL) -> Data? {
        guard isAllowed(url) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10
        let download = ArtworkDownload()
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        session.dataTask(with: url).resume()
        session.finishTasksAndInvalidate()
        download.done.wait()
        return download.succeeded ? download.data : nil
    }

    private static func isAllowed(_ url: URL?) -> Bool { url?.scheme?.lowercased() == "https" }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.isAllowed(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let ok = (response as? HTTPURLResponse)?.statusCode == 200 && response.expectedContentLength <= Self.maxBytes
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        data.append(chunk)
        if data.count > Self.maxBytes { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        succeeded = error == nil && data.count <= Self.maxBytes
        done.signal()
    }
}
