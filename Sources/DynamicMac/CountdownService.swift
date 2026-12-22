import AppKit

final class CountdownService: ObservableObject {
    /// In minutes.
    static let presets = [1, 5, 15, 25, 60]

    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var justFinished = false

    // Pomodoro: focus, a short break, and a long one after every fourth round.
    enum Phase { case focus, shortBreak, longBreak }
    static let rounds = 4
    static let focusChoices = [15, 20, 25, 30, 45, 50, 60], breakChoices = [3, 5, 10, 15]
    static let longBreakMinutes = 15

    /// Nil for a plain timer.
    @Published private(set) var phase: Phase?
    /// Focus rounds finished since the last long break.
    @Published private(set) var roundsDone = 0
    /// Focus finished today, in minutes.
    @Published private(set) var focusedToday = 0
    private var phaseMinutes = 0
    private var lastRoundEnded = Date.distantPast
    private let defaults: UserDefaults

    var onFinish: (() -> Void)?
    private var timer: Timer?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        refreshToday()
        // Timers stand still while the Mac sleeps, but endDate does not.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            guard let self, let end = self.endDate else { return }
            let left = self.remaining()
            if left > 0 { self.schedule(after: left) }
            // Nobody was focusing, or on a break, with the lid closed.
            else if self.phase != nil, Date().timeIntervalSince(end) > 60 { self.cancel() }
            else { self.finish() }
        }
    }

    var isPaused: Bool { pausedRemaining != nil }
    var isActive: Bool { endDate != nil || isPaused }

    func remaining(at date: Date = Date()) -> TimeInterval {
        pausedRemaining ?? max(0, endDate?.timeIntervalSince(date) ?? 0)
    }

    /// A plain timer, which ends any focus session.
    func start(seconds: TimeInterval) {
        phase = nil
        run(seconds)
    }

    private func run(_ seconds: TimeInterval) {
        justFinished = false
        pausedRemaining = nil
        endDate = Date().addingTimeInterval(seconds)
        schedule(after: seconds)
    }

    private func schedule(after seconds: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in self?.finish() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func togglePause() {
        if let left = pausedRemaining {
            run(left)
        } else if endDate != nil {
            let left = remaining()
            timer?.invalidate()
            endDate = nil
            pausedRemaining = left
        }
    }

    func startFocus() {
        // After a long time away it is a new session.
        if Date().timeIntervalSince(lastRoundEnded) > 2 * 3600 { roundsDone = 0 }
        begin(.focus, minutes: Preferences.shared.focusMinutes)
    }

    private func begin(_ phase: Phase, minutes: Int) {
        self.phase = phase
        phaseMinutes = minutes
        run(Double(minutes) * 60)
    }

    /// Ends this part early. A skipped focus round doesn't count.
    func skip() {
        guard let phase else { return }
        if phase == .longBreak { roundsDone = 0 }
        if phase == .focus { beginBreak(long: false) } else { stop() }
    }

    private func beginBreak(long: Bool) {
        begin(long ? .longBreak : .shortBreak, minutes: long ? Self.longBreakMinutes : Preferences.shared.breakMinutes)
    }

    func cancel() {
        roundsDone = 0
        stop()
    }

    private func stop() {
        timer?.invalidate()
        phase = nil
        endDate = nil
        pausedRemaining = nil
    }

    private func finish() {
        let ended = phase
        stop()
        if ended == .focus {
            addFocus(phaseMinutes)
            lastRoundEnded = Date()
            roundsDone += 1
            // The break starts by itself. The next round waits for a click, in case nobody is there.
            beginBreak(long: roundsDone >= Self.rounds)
        } else if ended == .longBreak {
            roundsDone = 0
        }
        justFinished = true
        onFinish?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.justFinished = false }
    }

    // MARK: Today

    private static func day(_ date: Date = Date()) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// Only today's total is kept.
    func refreshToday() {
        let saved = defaults.string(forKey: "focusDay") == Self.day() ? min(max(defaults.integer(forKey: "focusMinutesToday"), 0), 24 * 60) : 0
        if saved != focusedToday { focusedToday = saved }
    }

    private func addFocus(_ minutes: Int) {
        refreshToday()
        focusedToday += minutes
        defaults.set(Self.day(), forKey: "focusDay")
        defaults.set(focusedToday, forKey: "focusMinutesToday")
    }

    static func duration(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}
