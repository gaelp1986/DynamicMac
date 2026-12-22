import Combine
import Foundation

/// Time-synced lyrics from LRCLIB (lrclib.net), shown in the open island in place of the artist.
/// Off unless the user turns on Preferences.lyrics, because looking a song up sends its title, artist,
/// album and length to LRCLIB. Even then it only asks while the island is open and the song is playing,
/// at most once per song, and never for ads.
///
/// Nothing runs while the island is closed: lyrics are not shown there (the wings beside the notch are
/// too narrow for a line), so there is no timer and no request. While open, or on the lock screen, one timer waits for the next
/// line and is set again whenever the track's state changes (play, pause, seek, skip).
final class LyricsService: ObservableObject {
    /// The line being sung, or nil to show the artist (no lyrics, an instrumental gap, before the first line).
    var line: String? { sung?.text }
    /// The same line with its word timings, for the lock screen.
    @Published private(set) var sung: SungLine?

    /// Copies of what the publishers last sent, since @Published sends before the property changes.
    private var track: Track?
    private var enabled = false
    private var expanded = false

    private var lines: [LyricLine] = []
    private var loadedKey: NSString?
    private var timer: Timer?
    /// Recent songs, including "no lyrics", so going back to a song never asks again.
    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 30
        return cache
    }()
    private var download: LyricsDownload?
    private var downloadKey: NSString?
    /// A song whose lookup failed (network, server) is not asked about again until another one fails.
    private var failedKey: NSString?
    /// After errors or a 429, no lookups at all until then.
    private var pausedUntil = Date.distantPast
    private var isDemo = false
    private var subscriptions: Set<AnyCancellable> = []

    private final class Entry {
        let lines: [LyricLine]
        init(_ lines: [LyricLine]) { self.lines = lines }
    }

    func start(music: MusicService, expanded: AnyPublisher<Bool, Never>) {
        music.$track.sink { [weak self] in self?.track = $0; self?.update() }.store(in: &subscriptions)
        Preferences.shared.$lyrics.removeDuplicates()
            .sink { [weak self] in self?.enabled = $0; self?.update() }.store(in: &subscriptions)
        expanded.removeDuplicates().sink { [weak self] in self?.expanded = $0; self?.update() }.store(in: &subscriptions)
    }

    /// Sample lyrics for MusicService's demo song, so DYNAMICMAC_DEMO=lyrics needs no network.
    func showDemo(for demo: Track) {
        isDemo = true
        let words = ["City lights are fading out", "Headlights on the open road", "Nothing left to talk about",
                     "Radio is all we know", "", "Turn it up and let it go", "Midnight drive, we're almost home"]
        let sample = stride(from: 0.0, to: demo.duration, by: 2.5).enumerated()
            .map { LyricLine(time: $0.element, text: words[$0.offset % words.count]) }
        cache.setObject(Entry(sample), forKey: Self.key(for: demo))
        update()
    }

    private func update() {
        timer?.invalidate()
        timer = nil
        guard enabled || isDemo else {
            cancelDownload()
            return setLine(nil)
        }
        guard expanded, let track, Self.canLookUp(track) else { return setLine(nil) }
        let key = Self.key(for: track)
        if loadedKey != key {
            if let entry = cache.object(forKey: key) {
                lines = entry.lines
                loadedKey = key
            } else {
                lines = []
                loadedKey = nil
                setLine(nil)
                if track.isPlaying { fetch(track, key: key) }
                return
            }
        }
        let plan = LRC.plan(lines, at: track.position(at: Date()), playing: track.isPlaying)
        setLine(plan.index.flatMap { SungLine(lines, at: $0, songEnd: track.duration) })
        guard let wait = plan.wait else { return }
        let next = Timer(timeInterval: wait, repeats: false) { [weak self] _ in self?.update() }
        next.tolerance = 0.05
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func setLine(_ value: SungLine?) {
        if sung != value { sung = value }
    }

    /// LRCLIB matches on length (within 2 s), so a song without a known length is not worth asking about.
    /// Web pages send the length a moment after the title, and update() runs again when it comes.
    private static func canLookUp(_ track: Track) -> Bool {
        !track.looksLikeAd && !track.isLive && (1...3600).contains(track.duration)
            && !track.title.isEmpty && !track.artist.isEmpty
    }

    private static func key(for track: Track) -> NSString {
        [track.title, track.artist, track.album, String(Int(track.duration.rounded()))].joined(separator: "\u{1F}") as NSString
    }

    private func fetch(_ track: Track, key: NSString) {
        guard !isDemo, downloadKey != key, failedKey != key, Date() >= pausedUntil,
              let url = LyricsDownload.url(for: track) else { return }
        cancelDownload()
        downloadKey = key
        download = LyricsDownload(url: url) { [weak self] result in
            guard let self, self.downloadKey == key else { return }
            self.download = nil
            self.downloadKey = nil
            switch result {
            case .found(let lines):
                NSLog("DynamicMac: lyrics found (%d lines)", lines.count)
                self.cache.setObject(Entry(lines), forKey: key)
            case .none:
                NSLog("DynamicMac: no synced lyrics for this song")
                self.cache.setObject(Entry([]), forKey: key)
            case .failed(let status, let retryAfter):
                NSLog("DynamicMac: lyrics lookup failed (%d)", status)
                self.failedKey = key
                self.pausedUntil = Date().addingTimeInterval(retryAfter ?? 30)
            }
            self.update()
        }
    }

    private func cancelDownload() {
        download?.cancel()
        download = nil
        downloadKey = nil
    }
}

/// One LRCLIB lookup: https to lrclib.net only, no cookies or cache, a size cap and timeouts.
/// The completion runs on the main thread, and never after cancel().
final class LyricsDownload: NSObject, URLSessionDataDelegate {
    enum Result {
        case found([LyricLine])
        case none
        /// The HTTP status, or 0 for a network error; and how long the server asked us to wait.
        case failed(Int, retryAfter: TimeInterval?)
    }

    static let host = "lrclib.net"
    /// LRCLIB asks clients to say who they are.
    static let userAgent = "DynamicMac (https://github.com/gaelp1986/DynamicMac)"
    /// A record is a few kilobytes; anything far bigger is not one.
    private static let maxBytes = 1_000_000

    private var data = Data()
    private var status = 0
    private var retryAfter: TimeInterval?
    private var tooBig = false
    private var cancelled = false
    private var task: URLSessionDataTask?
    private let completion: (Result) -> Void

    static func url(for track: Track) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = "/api/get"
        parts.queryItems = [URLQueryItem(name: "track_name", value: track.title),
                            URLQueryItem(name: "artist_name", value: track.artist)]
            + (track.album.isEmpty ? [] : [URLQueryItem(name: "album_name", value: track.album)])
            + [URLQueryItem(name: "duration", value: String(Int(track.duration.rounded())))]
        // URLComponents leaves "+" alone, and servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    init(url: URL, completion: @escaping (Result) -> Void) {
        self.completion = completion
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        // The session holds this object until the task ends, then lets it go.
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
        session.finishTasksAndInvalidate()
    }

    /// Main thread only.
    func cancel() {
        cancelled = true
        task?.cancel()
    }

    private static func isAllowed(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && url?.host?.lowercased() == host
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.isAllowed(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        status = http?.statusCode ?? 0
        if let value = http?.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(value), seconds.isFinite {
            retryAfter = min(max(seconds, 1), 3600)
        }
        // Only a 200's body is read; for anything else the status says it all.
        completionHandler(status == 200 && response.expectedContentLength <= Self.maxBytes ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        data.append(chunk)
        if data.count > Self.maxBytes {
            tooBig = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result
        switch status {
        case 200 where error == nil && !tooBig: result = Self.decode(data)
        case 404: result = .none // LRCLIB has no record for this song.
        case 200: result = .failed(tooBig ? 413 : 0, retryAfter: nil)
        default: result = .failed(status, retryAfter: retryAfter)
        }
        data = Data()
        DispatchQueue.main.async { [self] in
            guard !cancelled else { return }
            completion(result)
        }
    }

    private static func decode(_ data: Data) -> Result {
        guard let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failed(200, retryAfter: nil) }
        if record["instrumental"] as? Bool == true { return .none }
        guard let synced = record["syncedLyrics"] as? String else { return .none }
        let lines = LRC.parse(synced)
        return lines.contains { !$0.text.isEmpty } ? .found(lines) : .none
    }
}
