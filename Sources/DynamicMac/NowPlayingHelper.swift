import AppKit

/// Runs the Now Playing helper (Helper/NowPlaying.m) inside /usr/bin/perl and talks to it over pipes.
/// macOS only gives now-playing info to some Apple-signed processes, and perl is one of them.
/// The helper prints a JSON line per change and sleeps otherwise, so this costs nothing while idle.
final class NowPlayingHelper {
    /// Called on the main thread with each message. An empty message means nothing is playing.
    var onMessage: (([String: Any]) -> Void)?
    /// Called on the main thread when the helper keeps failing, and again once it works.
    var onAvailabilityChange: ((Bool) -> Void)?

    private static let script = """
        use DynaLoader;
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $sym = DynaLoader::dl_find_symbol($lib, "dynamicmac_stream") or die DynaLoader::dl_error();
        DynaLoader::dl_install_xsub("main::stream", $sym)->();
        """

    private var process: Process?
    private var input: FileHandle?
    private var failures = 0
    private var isUnavailable = false
    private var startedAt = Date()
    private var stopped = false

    private var library: URL? {
        Bundle.main.privateFrameworksURL?.appendingPathComponent("DynamicMacNowPlaying.dylib")
    }

    func start() {
        stopped = false
        // Writing to a helper that just died must fail, not kill the app.
        signal(SIGPIPE, SIG_IGN)
        // Closing our end of stdin would also stop it, but quitting should not wait for that.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.stop() }
        launch()
    }

    func stop() {
        stopped = true
        process?.terminate()
        process = nil
    }

    func send(_ command: String) {
        guard let input else { return }
        // If the helper just died this fails quietly; the termination handler restarts it.
        try? input.write(contentsOf: Data((command + "\n").utf8))
    }

    private func launch() {
        guard !stopped, process == nil else { return }
        guard let library, FileManager.default.fileExists(atPath: library.path) else {
            NSLog("DynamicMac: now playing helper is missing from the app bundle")
            onAvailabilityChange?(false)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", Self.script, library.path]
        // No PERL5OPT or PERL5LIB from outside: nothing else should run in this process.
        process.environment = ["PATH": "/usr/bin:/bin"]
        let output = Pipe(), commands = Pipe()
        process.standardOutput = output
        process.standardInput = commands
        process.standardError = FileHandle.nullDevice
        // One reader per run, so a line cut off by a crash is never glued to the next run's first line.
        let reader = LineReader()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            for line in reader.lines(adding: chunk) { self?.received(line) }
        }
        process.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { self?.ended(ended) }
        }
        do {
            try process.run()
        } catch {
            NSLog("DynamicMac: could not start the now playing helper: \(error)")
            output.fileHandleForReading.readabilityHandler = nil
            return retryLater()
        }
        self.process = process
        input = commands.fileHandleForWriting
        startedAt = Date()
    }

    /// Decodes off the main thread, since artwork lines are large.
    private func received(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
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

    private func ended(_ ended: Process) {
        guard ended === process else { return }
        process = nil
        input = nil
        guard !stopped else { return }
        NSLog("DynamicMac: now playing helper exited (%d), restarting", ended.terminationStatus)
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
