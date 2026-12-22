import AppKit

final class CountdownService: ObservableObject {
    /// In minutes.
    static let presets = [1, 5, 15, 25, 60]

    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var justFinished = false

    var onFinish: (() -> Void)?
    private var timer: Timer?

    init() {
        // Timers stand still while the Mac sleeps, but endDate does not.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            guard let self, self.endDate != nil else { return }
            let left = self.remaining()
            if left > 0 { self.schedule(after: left) } else { self.finish() }
        }
    }

    var isPaused: Bool { pausedRemaining != nil }
    var isActive: Bool { endDate != nil || isPaused }

    func remaining(at date: Date = Date()) -> TimeInterval {
        pausedRemaining ?? max(0, endDate?.timeIntervalSince(date) ?? 0)
    }

    func start(seconds: TimeInterval) {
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
            start(seconds: left)
        } else if endDate != nil {
            let left = remaining()
            timer?.invalidate()
            endDate = nil
            pausedRemaining = left
        }
    }

    func cancel() {
        timer?.invalidate()
        endDate = nil
        pausedRemaining = nil
    }

    private func finish() {
        cancel()
        justFinished = true
        onFinish?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.justFinished = false }
    }
}
