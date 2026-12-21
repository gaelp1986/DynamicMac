import AppKit
import notify

/// Shows what Claude Code is doing. Claude Code runs Helper/claude-hook.sh on its hook events; the
/// script writes one small file per session and posts a Darwin notification, so nothing here polls.
/// While a session works, its transcript is watched with kqueue for the live token count.
final class ClaudeService: ObservableObject {
    enum Phase: Equatable { case working, waiting, done }

    struct Session: Equatable {
        let id: String
        var project: String
        var phase: Phase
        var tool: String?
        var startedAt: Date
        var updatedAt: Date
        var finishedAt: Date?
        /// Output tokens of the current turn.
        var tokens = 0
    }

    /// The session the island shows: one that needs you, else the latest working one, else one that just finished.
    @Published private(set) var shown: Session?
    /// Sessions working or waiting, including the shown one.
    @Published private(set) var activeCount = 0

    static let notification = "local.dynamicmac.claude"
    /// How long "Done" stays beside the notch.
    static let doneFlash: TimeInterval = 6
    /// A session that stays silent this long has most likely crashed or been closed.
    private static let staleAfter: TimeInterval = 30 * 60

    private let queue = DispatchQueue(label: "dynamicmac.claude", qos: .utility)
    private var sessions: [String: Session] = [:]
    /// What each state file said last, so a repeated read changes nothing. Only used on `queue`.
    private var lastState: [String: String] = [:]
    /// Only used on `queue`.
    private var tails: [String: TranscriptTail] = [:]
    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var scanScheduled = false
    private var expiry: Timer?
    private var enabled = false

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicMac", isDirectory: true)
    }
    private static var stateFolder: URL { folder.appendingPathComponent("claude", isDirectory: true) }

    /// Follows the island's Claude Code switch. Off, nothing listens, reads or times; on again,
    /// the state files are read afresh, as at launch.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            notify_register_dispatch(Self.notification, &token, .main) { [weak self] _ in self?.scanSoon() }
            scanSoon()
            return
        }
        notify_cancel(token)
        token = NOTIFY_TOKEN_INVALID
        expiry?.invalidate()
        expiry = nil
        sessions = [:]
        queue.async { [weak self] in
            guard let self else { return }
            self.tails.values.forEach { $0.stop() }
            self.tails = [:]
            self.lastState = [:] // So turning it back on reads every file again.
        }
        if shown != nil { shown = nil }
        if activeCount != 0 { activeCount = 0 }
    }

    func showDemo() {
        let now = Date()
        shown = Session(id: "demo", project: "DynamicMac", phase: .working, tool: "Bash",
                        startedAt: now.addingTimeInterval(-133), updatedAt: now, tokens: 3420)
        activeCount = 1
    }

    // MARK: State files

    /// A tool call can bring a burst of events; read them once.
    private func scanSoon() {
        guard !scanScheduled else { return }
        scanScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.scanScheduled = false
            guard self.enabled else { return }
            let known = self.sessions
            self.queue.async { self.scan(known: known) }
        }
    }

    private struct Event {
        let session: String, name: String, time: Date, project: String, transcript: String, tool: String, kind: String
    }

    /// On `queue`.
    private func scan(known: [String: Session]) {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.stateFolder, includingPropertiesForKeys: nil)) ?? []
        var events: [Event] = []
        for file in files where file.pathExtension == "state" {
            let id = file.deletingPathExtension().lastPathComponent
            // Small by design; anything else in this folder is not ours to read.
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 16_384,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            guard text != lastState[id] else { continue }
            lastState[id] = text
            let f = text.components(separatedBy: "\n")
            // TimeInterval() also reads "nan", "inf" and "1e300", and such a time would break every duration shown.
            guard f.count >= 6, let seconds = TimeInterval(f[1]), seconds.isFinite else { continue }
            let time = Date(timeIntervalSince1970: seconds)
            let age = Date().timeIntervalSince(time)
            if age > 86_400 { try? FileManager.default.removeItem(at: file); continue }
            guard age > -60 else { continue } // The hook writes the current time, so this is not from it.
            events.append(Event(session: id, name: f[0], time: time, project: f[2], transcript: f[3], tool: f[4], kind: f[5]))
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async {
            guard self.enabled else { return } // Turned off while this was being read.
            events.sorted { $0.time < $1.time }.forEach(self.apply)
        }
    }

    private func apply(_ event: Event) {
        var session = sessions[event.session] ?? Session(
            id: event.session, project: "", phase: .done, startedAt: event.time, updatedAt: event.time, finishedAt: .distantPast)
        let project = (event.project as NSString).lastPathComponent
        if !project.isEmpty { session.project = project }
        session.updatedAt = event.time

        func beginTurn() {
            session.phase = .working
            session.startedAt = event.time
            session.finishedAt = nil
            session.tokens = 0
            session.tool = nil
            follow(event.session, transcript: event.transcript)
        }

        switch event.name {
        case "UserPromptSubmit":
            beginTurn()
        case "PreToolUse", "PostToolUse":
            // A turn whose prompt was missed, such as one already running when DynamicMac started.
            if session.phase == .done { beginTurn() } else { refresh(event.session) }
            session.phase = .working
            session.tool = event.tool.isEmpty ? nil : event.tool
        case "Notification":
            // Idle reminders come after a turn has ended; only a question during a turn needs you.
            if session.phase != .done, event.kind != "idle_prompt", event.kind != "auth_success" { session.phase = .waiting }
        case "Stop":
            guard session.phase != .done else { break }
            session.phase = .done
            session.finishedAt = event.time
            unfollow(event.session, finalRead: true)
        case "SessionEnd":
            sessions[event.session] = nil
            unfollow(event.session, finalRead: false)
            let file = Self.stateFolder.appendingPathComponent(event.session + ".state")
            queue.async { [weak self] in
                try? FileManager.default.removeItem(at: file)
                self?.lastState[event.session] = nil
            }
            return publish()
        default:
            break
        }
        sessions[event.session] = session
        publish()
    }

    private func publish() {
        let now = Date()
        sessions = sessions.filter { now.timeIntervalSince($0.value.updatedAt) < Self.staleAfter }
        let active = sessions.values.filter { $0.phase != .done }.sorted { $0.updatedAt > $1.updatedAt }
        let justDone = sessions.values.filter {
            $0.phase == .done && now.timeIntervalSince($0.finishedAt ?? .distantPast) < Self.doneFlash
        }.max { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }
        let next = active.first { $0.phase == .waiting } ?? active.first ?? justDone
        if next != shown { shown = next }
        if activeCount != active.count { activeCount = active.count }
        scheduleExpiry(now: now)
    }

    /// One timer, for the next moment the picture changes on its own: a "Done" fading or a session going stale.
    private func scheduleExpiry(now: Date) {
        expiry?.invalidate()
        let moments = sessions.values.compactMap { s -> Date? in
            switch s.phase {
            case .done:
                guard let finished = s.finishedAt else { return nil }
                let end = finished.addingTimeInterval(Self.doneFlash)
                return end > now ? end : nil
            case .working, .waiting:
                return s.updatedAt.addingTimeInterval(Self.staleAfter) // Done sessions just drop out at the next change.
            }
        }
        guard let next = moments.min() else { return }
        let timer = Timer(fire: next.addingTimeInterval(0.05), interval: 0, repeats: false) { [weak self] _ in self?.publish() }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        expiry = timer
    }

    // MARK: Transcript

    /// Counts from the end of the transcript as it is now, which is where the turn starts.
    private func follow(_ id: String, transcript: String) {
        // Transcripts are JSON Lines files; never follow anything else a state file might name.
        guard transcript.hasSuffix(".jsonl"), transcript.hasPrefix("/") else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.tails[id]?.stop()
            let tail = TranscriptTail(path: transcript, queue: self.queue) { [weak self] tokens in
                DispatchQueue.main.async {
                    guard let self, var s = self.sessions[id], s.tokens != tokens else { return }
                    s.tokens = tokens
                    self.sessions[id] = s
                    self.publish()
                }
            }
            self.tails[id] = tail
            tail.start()
        }
    }

    /// Catches up on every event too, in case the transcript was not there to watch when the turn began.
    private func refresh(_ id: String) {
        queue.async { [weak self] in
            guard let tail = self?.tails[id] else { return }
            tail.watch()
            tail.read()
        }
    }

    private func unfollow(_ id: String, finalRead: Bool) {
        queue.async { [weak self] in
            guard let tail = self?.tails.removeValue(forKey: id) else { return }
            if finalRead { tail.read() }
            tail.stop()
        }
    }
}

/// Follows a transcript from where the turn began and adds up its output tokens.
/// Lives on the service's queue.
private final class TranscriptTail {
    private let path: String
    private let queue: DispatchQueue
    private let onTokens: (Int) -> Void
    private var offset: UInt64 = 0
    /// Output tokens per message. A message is written once per content block, each time with its usage so far.
    private var perMessage: [String: Int] = [:]
    private var source: DispatchSourceFileSystemObject?
    private var readScheduled = false

    init(path: String, queue: DispatchQueue, onTokens: @escaping (Int) -> Void) {
        self.path = path
        self.queue = queue
        self.onTokens = onTokens
    }

    func start() {
        // A new session's transcript appears during its first turn; then the whole file belongs to this turn.
        if let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64 { offset = size }
        watch()
    }

    /// Starts watching once the file exists. Safe to call again.
    func watch() {
        guard source == nil else { return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write], queue: queue)
        source.setEventHandler { [weak self] in self?.readSoon() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    /// Claude writes in bursts while it streams; half a second is live enough.
    private func readSoon() {
        guard !readScheduled else { return }
        readScheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.readScheduled = false
            self?.read()
        }
    }

    func read() {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: 8_000_000), !data.isEmpty else { return }
        // Only whole lines; the rest is read next time.
        guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else {
            if data.count >= 8_000_000 { offset += UInt64(data.count) } // One giant line: skip it.
            return
        }
        offset += UInt64(lastNewline - data.startIndex + 1)
        let marker = Data("\"type\":\"assistant\"".utf8)
        for line in data[data.startIndex...lastNewline].split(separator: UInt8(ascii: "\n")) {
            // Tool results can be huge; only parse the assistant's messages.
            guard line.range(of: marker) != nil,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let message = object["message"] as? [String: Any], let id = message["id"] as? String,
                  let usage = message["usage"] as? [String: Any], let tokens = usage["output_tokens"] as? Int
            else { continue }
            perMessage[id] = tokens
        }
        onTokens(perMessage.values.reduce(0, +))
    }
}

/// Adds DynamicMac's hook to Claude Code's settings, or takes it out, leaving everything else as it was.
enum ClaudeHooks {
    static let events = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "SessionEnd"]
    private static let marker = "DynamicMac/claude-hook.sh"

    static var settingsURL: URL {
        let base = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        return base.appendingPathComponent("settings.json")
    }
    private static var script: URL { ClaudeService.folder.appendingPathComponent("claude-hook.sh") }
    private static var command: String { "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    struct Failure: Error { let message: String }

    static var isInstalled: Bool {
        guard let hooks = (try? readSettings())?["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ($0 as? [[String: Any]])?.contains(where: isOurs) ?? false }
    }

    /// Keeps the installed script in step with this version of the app.
    static func refreshScriptIfInstalled() {
        guard FileManager.default.fileExists(atPath: script.path) else { return }
        try? copyScript()
    }

    static func install() throws {
        try copyScript()
        try edit { hooks in
            for event in events {
                var groups = (hooks[event] as? [[String: Any]] ?? []).filter { !isOurs($0) }
                var group: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5]]]
                if event.hasSuffix("ToolUse") { group["matcher"] = "*" }
                groups.append(group)
                hooks[event] = groups
            }
        }
    }

    static func uninstall() throws {
        try edit { hooks in
            for (event, value) in hooks {
                guard let groups = value as? [[String: Any]] else { continue }
                let kept = groups.filter { !isOurs($0) }
                hooks[event] = kept.isEmpty ? nil : kept
            }
        }
        try? FileManager.default.removeItem(at: script)
    }

    private static func isOurs(_ group: [String: Any]) -> Bool {
        (group["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains(marker) ?? false } ?? false
    }

    private static func copyScript() throws {
        guard let bundled = Bundle.main.url(forResource: "claude-hook", withExtension: "sh") else {
            throw Failure(message: "The hook script is missing from the app.")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: ClaudeService.folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let data = try Data(contentsOf: bundled)
        if (try? Data(contentsOf: script)) == data { return }
        try data.write(to: script, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    }

    private static func readSettings() throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsURL) else { return nil }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(message: "Claude Code's settings.json is not a JSON object.")
        }
        return root
    }

    private static func edit(_ change: (inout [String: Any]) -> Void) throws {
        let original = try? Data(contentsOf: settingsURL)
        var root: [String: Any]
        do { root = try readSettings() ?? [:] } catch {
            // Never overwrite settings we can't read: that would lose the user's configuration.
            throw (error as? Failure) ?? Failure(message: "Claude Code's settings.json could not be read, so it was left alone.")
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        change(&hooks)
        root["hooks"] = hooks.isEmpty ? nil : hooks
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if let original {
            try? original.write(to: settingsURL.appendingPathExtension("dynamicmac-backup"), options: .atomic)
        }
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data + Data("\n".utf8)).write(to: settingsURL, options: .atomic)
    }
}
