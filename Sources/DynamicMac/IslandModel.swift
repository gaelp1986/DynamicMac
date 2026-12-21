import AppKit
import Combine
import SwiftUI

final class IslandModel: ObservableObject {
    static let expandedWidth: CGFloat = 440

    @Published private(set) var expanded = false
    @Published var notchSize = CGSize(width: 185, height: 32)
    /// Briefly true after the charger is connected or removed.
    @Published private(set) var showsPowerChange = false
    /// Files are being dragged over the island, so it shows the AirDrop zone.
    @Published private(set) var dropping = false

    let music = MusicService()
    let countdown = CountdownService()
    let battery = BatteryService()
    let calendar = CalendarService()
    let claude = ClaudeService()
    let drop = DropService()
    let lyrics = LyricsService()
    let swipe = SwipeToSkip()

    private var powerChangeHide: DispatchWorkItem?
    private var heldOpenUntil = Date.distantPast
    private var subscriptions: Set<AnyCancellable> = []

    /// DYNAMICMAC_DEMO=expanded|compact|drop|lyrics shows sample content, for working on the UI.
    private let demo = ProcessInfo.processInfo.environment["DYNAMICMAC_DEMO"]

    init() {
        countdown.onFinish = { [weak self] in
            NSSound(named: "Glass")?.play()
            Haptics.tap()
            self?.holdOpen(for: 6)
        }
        battery.onPowerSourceChange = { [weak self] in self?.flashPowerChange() }
        calendar.onEventStart = { [weak self] in self?.holdOpen(for: 6) }
        lyrics.start(music: music, expanded: $expanded.eraseToAnyPublisher())
        swipe.onSkip = { [weak self] in $0 == .next ? self?.music.next() : self?.music.previous() }
        // `size` depends on these, so views observing the model must refresh with them.
        Publishers.Merge4(music.objectWillChange, countdown.objectWillChange, calendar.objectWillChange,
                          claude.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &subscriptions)

        if let demo {
            music.showDemo()
            calendar.showDemo()
            claude.showDemo()
            if demo == "lyrics", let track = music.track { lyrics.showDemo(for: track) }
            if demo == "expanded" || demo == "drop" || demo == "lyrics" { holdOpen(for: .infinity) }
            if demo == "drop" { setDropping(true) }
        } else {
            music.start()
            calendar.start()
            claude.start()
        }
    }

    /// Calendar sits below the timer, which the user just set on purpose, and above music,
    /// which can play all day while a meeting alert matters for only a few minutes.
    /// Claude Code comes next: its work is something the user is waiting on, unlike background music.
    enum Compact { case none, power, countdown, calendar, claude, music }

    var compact: Compact {
        if showsPowerChange { return .power }
        if countdown.isActive { return .countdown }
        if calendar.imminent != nil { return .calendar }
        if claude.shown != nil { return .claude }
        if music.track?.isPlaying == true { return .music }
        return .none
    }

    var size: CGSize {
        if expanded {
            // The Claude Code row (32 pt plus its 13 pt divider) is only there while a session is shown.
            let claudeRow: CGFloat = claude.shown == nil ? 0 : 45
            return CGSize(width: Self.expandedWidth, height: notchSize.height + 183 + claudeRow)
        }
        let wing: CGFloat = switch compact {
        case .none: 0
        case .music: 40
        case .power, .countdown, .calendar, .claude: 58
        }
        return CGSize(width: notchSize.width + wing * 2, height: notchSize.height)
    }

    var isHeldOpen: Bool { Date() < heldOpenUntil || music.scrub != nil }

    func setExpanded(_ value: Bool) {
        if value {
            music.refreshIfStale()
            if demo == nil { calendar.recheckAccess() }
        }
        withAnimation(value ? .spring(response: 0.38, dampingFraction: 0.74)
                            : .spring(response: 0.34, dampingFraction: 0.9)) {
            expanded = value
            if !value { dropping = false }
        }
    }

    /// Dropping always opens the island; closing it ends the drop state.
    func setDropping(_ value: Bool) {
        if value { setExpanded(true) }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dropping = value }
    }

    private func holdOpen(for seconds: TimeInterval) {
        // Never shortens a longer hold, such as the endless one in demo mode.
        heldOpenUntil = max(heldOpenUntil, Date().addingTimeInterval(seconds))
        setExpanded(true)
    }

    private func flashPowerChange() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { showsPowerChange = true }
        powerChangeHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { self?.showsPowerChange = false }
        }
        powerChangeHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}
