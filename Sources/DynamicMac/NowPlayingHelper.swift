import AppKit
import Security

/// Runs the Now Playing helper (Helper/NowPlaying.m) inside /usr/bin/perl and talks to it over pipes.
/// macOS only gives now-playing info to some Apple-signed processes, and perl is one of them.
/// The helper prints a JSON line per change and sleeps otherwise, so this costs nothing while idle.
final class NowPlayingHelper {
    /// Called on the main thread with each message. An empty message means nothing is playing.
    var onMessage: (([String: Any]) -> Void)?
    /// Called on the main thread when the helper keeps failing, and again once it works.
    var onAvailabilityChange: ((Bool) -> Void)?

    private static let script = """
        DynaLoader::boot_DynaLoader("DynaLoader");
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $sym = DynaLoader::dl_find_symbol($lib, "dynamicmac_stream") or die DynaLoader::dl_error();
        DynaLoader::dl_install_xsub("main::stream", $sym)->();
        """

    /// The helper's process id, or 0 when none is running.
    private var pid: pid_t = 0
    private var exitWatch: DispatchSourceProcess?
    private var input: FileHandle?
    /// Kept, because a freed Pipe closes its read end and the helper would exit on its first write.
    private var output: Pipe?
    private var failures = 0
    private var isUnavailable = false
    private var startedAt = Date()
    private var stopped = false
    /// The helper `stop()` ended, so its exit is no failure.
    private var stoppedPid: pid_t = 0
    private var observesQuit = false

    private var library: URL? {
        Bundle.main.privateFrameworksURL?.appendingPathComponent("DynamicMacNowPlaying.dylib")
    }

    /// Can follow `stop()`: Now Playing can be turned off and on again in Settings.
    func start() {
        stopped = false
        if !observesQuit {
            observesQuit = true
            // Writing to a helper that just died must fail, not kill the app.
            signal(SIGPIPE, SIG_IGN)
            // Closing our end of stdin would also stop it, but quitting should not wait for that.
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                   queue: .main) { [weak self] _ in self?.stop() }
        }
        launch() // Waits for the exit instead, if a stopped helper is still on its way out.
    }

    func stop() {
        stopped = true
        input = nil
        if pid > 0 {
            stoppedPid = pid
            kill(pid, SIGTERM)
        }
    }

    func send(_ command: String) {
        guard let input else { return }
        // If the helper just died this fails quietly; the termination handler restarts it.
        try? input.write(contentsOf: Data((command + "\n").utf8))
    }

    private func launch() {
        guard !stopped, pid == 0 else { return }
        guard let library, FileManager.default.fileExists(atPath: library.path) else {
            NSLog("DynamicMac: now playing helper is missing from the app bundle")
            onAvailabilityChange?(false)
            return
        }
        // perl has no library validation, so it would load any file put in our bundle. Refuse a bundle that
        // no longer matches its signature. Disclaiming (below) is what keeps a race here from mattering.
        guard Self.bundleIsIntact() else {
            NSLog("DynamicMac: the app bundle failed its signature check, so the now playing helper stays off")
            onAvailabilityChange?(false)
            return
        }
        let output = Pipe(), commands = Pipe()
        guard let pid = Self.spawn(library: library.path, stdin: commands.fileHandleForReading.fileDescriptor,
                                   stdout: output.fileHandleForWriting.fileDescriptor) else {
            NSLog("DynamicMac: could not start the now playing helper")
            return retryLater()
        }
        // The child has its own copies; ours must close, or the pipes never report the end.
        try? output.fileHandleForWriting.close()
        try? commands.fileHandleForReading.close()

        // One reader per run, so a line cut off by a crash is never glued to the next run's first line.
        let reader = LineReader()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            for line in reader.lines(adding: chunk) { self?.received(line) }
        }
        let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        watch.setEventHandler { [weak self] in self?.ended(pid) }
        watch.resume()
        exitWatch = watch
        self.pid = pid
        self.output = output
        input = commands.fileHandleForWriting
        startedAt = Date()
    }

    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    /// Private libsystem call. Without it macOS counts perl as part of DynamicMac and lends it our
    /// Calendar permission, so whatever perl loads could read your calendars. MediaRemote still works.
    private static let disclaim: Disclaim? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
        .map { unsafeBitCast($0, to: Disclaim.self) }

    /// Starts perl with only stdin, stdout and an empty stderr, and no environment from outside,
    /// so no PERL5OPT, PERL5LIB or DYLD_ variable can add code to it.
    private static func spawn(library: String, stdin: Int32, stdout: Int32) -> pid_t? {
        var attr: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attr) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        guard let disclaim, disclaim(&attr, 1) == 0 else {
            NSLog("DynamicMac: can't keep the now playing helper from sharing our permissions")
            return nil
        }
        posix_spawn_file_actions_adddup2(&actions, stdin, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let args = cStrings(["perl", "-e", script, library]), env = cStrings(["PATH=/usr/bin:/bin"])
        defer { (args + env).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/usr/bin/perl", &actions, &attr, args, env) == 0 else { return nil }
        return pid
    }

    /// NULL-terminated, as posix_spawn wants. The caller frees them.
    private static func cStrings(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] {
        strings.map { strdup($0) } + [nil]
    }

    private static func bundleIsIntact() -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }

    /// Decodes off the main thread, since artwork lines are large.
    private func received(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return } // Lines still in flight from a stopped helper.
            if let error = message["error"] as? String {
                NSLog("DynamicMac: now playing helper: %@", error)
                return
            }
            // `failures` is left alone: the helper always says something at startup, even one about to crash again.
            if self.isUnavailable {
                self.isUnavailable = false
                self.onAvailabilityChange?(true)
            }
            self.onMessage?(message)
        }
    }

    private func ended(_ ended: pid_t) {
        guard ended == pid else { return }
        var status: Int32 = 0
        waitpid(ended, &status, 0) // Reap it, so no zombie is left.
        exitWatch?.cancel()
        exitWatch = nil
        pid = 0
        input = nil
        output = nil
        if ended == stoppedPid {
            stoppedPid = 0
            return launch() // Turned back on before the old one was gone; launch() does nothing if still off.
        }
        guard !stopped else { return }
        NSLog("DynamicMac: now playing helper exited (%d), restarting", status)
        // A helper that ran a good while had just hit a one-off problem.
        if Date().timeIntervalSince(startedAt) > 60 { failures = 0 }
        retryLater()
    }

    /// Waits longer after each quick failure, so a broken helper can't spin.
    private func retryLater() {
        failures += 1
        if failures >= 3, !isUnavailable {
            isUnavailable = true
            onAvailabilityChange?(false)
        }
        let delay = min(300, pow(2, Double(failures - 1)))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.launch() }
    }
}

/// Splits the helper's output into lines. Only used on the pipe's reading queue.
private final class LineReader {
    /// Well above the largest line the helper sends (a 16 MB cover in base64), so only a broken stream hits it.
    private static let maxLine = 24_000_000
    private var pending = Data()

    func lines(adding chunk: Data) -> [Data] {
        // Only the new bytes can hold a newline, so a big artwork line is not rescanned with every chunk.
        var scanFrom = pending.endIndex
        pending.append(chunk)
        var lines: [Data] = []
        var start = pending.startIndex
        while let newline = pending[scanFrom...].firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Data(pending[start..<newline]))
            start = newline + 1
            scanFrom = start
        }
        pending.removeSubrange(pending.startIndex..<start)
        // Drop a runaway line; its tail then fails to parse and is skipped.
        if pending.count > Self.maxLine { pending = Data() }
        return lines
    }
}
