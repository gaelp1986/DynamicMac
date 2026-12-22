import AppKit
import Combine
import SwiftUI

final class IslandModel: ObservableObject {
    static let expandedWidth: CGFloat = 440

    @Published private(set) var expanded = false
    @Published var notchSize = CGSize(width: 185, height: 32)
    /// Briefly true after the charger is connected or removed.
    @Published private(set) var showsPowerChange = false
    /// Files are being dragged over the island, so it shows the drop zones.
    @Published private(set) var dropping = false

    let music = MusicService()
    let countdown = CountdownService()
    let battery = BatteryService()
    let calendar = CalendarService()
    let claude = ClaudeService()
    let drop = DropService()
    let shelf = ShelfService()
    let weather = WeatherService()
    let prefs = Preferences.shared
    let lyrics = LyricsService()
    let swipe = SwipeToSkip()
    let audioDevice = AudioDeviceService()
    let lock = LockScreenModel()
    let levels = LevelService.shared
    let capture = CaptureService()
    let clipboard = ClipboardService.shared
    let downloads = DownloadService()
    let updates = UpdateService.shared

    private var powerChangeHide: DispatchWorkItem?
    private var heldOpenUntil = Date.distantPast
    private var subscriptions: Set<AnyCancellable> = []

    /// DYNAMICMAC_DEMO=expanded|compact|drop|lyrics|airpods|level|shelf|capture|more|update shows sample content, for working on the UI.
    private let demo = ProcessInfo.processInfo.environment["DYNAMICMAC_DEMO"]

    init() {
        countdown.onFinish = { [weak self] in
            NSSound(named: "Glass")?.play()
            Haptics.tap()
            self?.holdOpen(for: 6)
        }
        battery.onPowerSourceChange = { [weak self] in if self?.prefs.showBattery == true { self?.flashPowerChange() } }
        calendar.onEventStart = { [weak self] in self?.holdOpen(for: 6) }
        // Other demos leave lyrics out: their sample song must never be looked up on LRCLIB.
        if demo == nil || demo == "lyrics" { 
            lyrics.start(music: music, expanded: $expanded.combineLatest(lock.$showsLyrics).map { $0 || $1 }.eraseToAnyPublisher())
        }
        swipe.onSkip = { [weak self] in $0 == .next ? self?.music.next() : self?.music.previous() }
        // `size` depends on these, so views observing the model must refresh with them.
        Publishers.Merge5(music.objectWillChange, countdown.objectWillChange, calendar.objectWillChange,
                          claude.objectWillChange, prefs.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        audioDevice.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        shelf.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        clipboard.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        downloads.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        updates.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        capture.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        levels.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)

        if let demo {
            music.showDemo()
            calendar.showDemo()
            claude.showDemo()
            weather.showDemo()
            if demo == "lyrics", let track = music.track { lyrics.showDemo(for: track) }
            if demo == "expanded" || demo == "drop" || demo == "lyrics" || demo == "shelf" || demo == "more" { holdOpen(for: .infinity) }
            if demo == "drop" { setDropping(true) }
            if demo == "airpods" { audioDevice.showDemo() }
            if demo == "shelf" { shelf.add(["/System/Applications/Music.app", "/System/Applications/Notes.app", "/etc/hosts"].map(URL.init(fileURLWithPath:))) }
            if demo == "more" { clipboard.showDemo(); downloads.showDemo(); countdown.startFocus() }
            if demo == "capture" { capture.showDemo(); music.stop() }
            if demo == "update" { updates.showDemo() }
            if demo == "level" { levels.showDemo() }
        } else {
            // The hook runs whatever the island shows, so keep its script in step with this version.
            ClaudeHooks.refreshScriptIfInstalled()
            weather.start() // Does nothing until weather is turned on in Settings.
            audioDevice.start()
            followSettings()
        }
    }

    // MARK: Settings

    /// Starts and stops the work behind each switch, now and whenever it changes.
    /// $-publishers send the new value before it is stored, so the sinks use the value they are given.
    private func followSettings() {
        prefs.$showMusic.removeDuplicates().sink { [weak self] in
            if $0 { self?.music.start() } else { self?.music.stop() }
        }.store(in: &subscriptions)
        prefs.$showCalendar.removeDuplicates().sink { [weak self] in self?.calendar.setEnabled($0) }
            .store(in: &subscriptions)
        // Hidden, it would still follow transcripts and count tokens while Claude Code streams.
        prefs.$showClaude.removeDuplicates().sink { [weak self] in self?.claude.setEnabled($0) }
            .store(in: &subscriptions)
        // A hidden timer could not be paused or cancelled, so it should not ring later either.
        prefs.$showTimer.removeDuplicates().sink { [weak self] in if !$0 { self?.countdown.cancel() } }
            .store(in: &subscriptions)
        Publishers.CombineLatest4(prefs.$equalizer.removeDuplicates(), prefs.$equalizerGains.removeDuplicates(),
                                  prefs.$equalizerPerOutput.removeDuplicates(), prefs.$equalizerHeadphoneGains.removeDuplicates())
            .sink { EqualizerService.shared.update(enabled: $0, gains: $1, headphones: $2 ? $3 : nil) }
            .store(in: &subscriptions)
        ShortcutService.shared.onPress = { [weak self] in self?.perform($0) }
        prefs.$shortcuts.removeDuplicates().sink { ShortcutService.shared.update($0) }.store(in: &subscriptions)
        prefs.$clipboard.removeDuplicates().sink { [weak self] in self?.clipboard.setEnabled($0) }
            .store(in: &subscriptions)
        prefs.$downloads.removeDuplicates().sink { [weak self] in self?.downloads.setEnabled($0) }
            .store(in: &subscriptions)
        prefs.$updateCheck.removeDuplicates().sink { [weak self] in self?.updates.setEnabled($0) }
            .store(in: &subscriptions)
        prefs.$capture.removeDuplicates().sink { [weak self] in self?.capture.setEnabled($0) }
            .store(in: &subscriptions)
        prefs.$levels.removeDuplicates().sink { [weak self] in self?.levels.setEnabled($0) }
            .store(in: &subscriptions)
        prefs.$airDrop.combineLatest(prefs.$shelf).map { $0 || $1 }.removeDuplicates()
            .sink { [weak self] in if !$0 { self?.setDropping(false) } }
            .store(in: &subscriptions)
        prefs.$shelf.removeDuplicates().sink { [weak self] in if !$0 { self?.shelf.clear() } }
            .store(in: &subscriptions)
    }

    func perform(_ action: ShortcutAction) {
        switch action {
        case .island:
            if expanded {
                heldOpenUntil = .distantPast
                setExpanded(false)
            } else {
                holdOpen(for: 8) // It closes by itself, since the pointer isn't there to leave it.
            }
        // Hidden parts are switched off, so their shortcuts do nothing.
        case .playPause: if prefs.showMusic { music.playPause() }
        case .next: if prefs.showMusic { music.next() }
        case .previous: if prefs.showMusic { music.previous() }
        case .timer:
            guard prefs.showTimer else { return }
            Haptics.tap()
            if countdown.isActive { countdown.togglePause() } else { countdown.start(seconds: Double(prefs.shortcutMinutes) * 60) }
        }
    }

    /// The open island's rows, top to bottom, under the header.
    enum Row: Hashable { case music, downloads, claude, shelf, clipboard, calendar, timer }

    var rows: [Row] {
        var rows: [Row] = []
        if prefs.showMusic { rows.append(.music) }
        if downloads.isActive { rows.append(.downloads) }
        if prefs.showClaude, claude.shown != nil { rows.append(.claude) }
        if prefs.shelf, !shelf.items.isEmpty { rows.append(.shelf) }
        if !clipboard.items.isEmpty { rows.append(.clipboard) }
        if prefs.showCalendar { rows.append(.calendar) }
        if prefs.showTimer { rows.append(.timer) }
        return rows
    }

    static func height(of row: Row) -> CGFloat {
        switch row {
        case .music: 76
        case .claude, .calendar, .downloads: 32
        case .clipboard: 28
        case .shelf: 54
        case .timer: 30
        }
    }

    /// The divider between two rows, with its padding.
    static let dividerHeight: CGFloat = 13

    /// The open island's height: the header (as tall as the notch), the rows and the room below them.
    static func expandedHeight(_ rows: [Row], notchHeight: CGFloat) -> CGFloat {
        let content = rows.reduce(0) { $0 + height(of: $1) } + dividerHeight * CGFloat(max(0, rows.count - 1))
        // With every row hidden, just the header and a little black.
        return notchHeight + content + (rows.isEmpty ? 8 : 19)
    }

    /// The tallest the island can be, with every row showing. The window must have room for it.
    static func tallestHeight(notchHeight: CGFloat) -> CGFloat {
        expandedHeight([.music, .downloads, .claude, .shelf, .clipboard, .calendar, .timer], notchHeight: notchHeight)
    }

    /// The drop zones need this much below the header whatever rows are hidden, or their icons and text are cut off.
    static let dropZoneHeight: CGFloat = 120

    /// Calendar sits below the timer, which the user just set on purpose, and above music,
    /// which can play all day while a meeting alert matters for only a few minutes.
    /// Claude Code comes next: its work is something the user is waiting on, unlike background music.
    /// Headphones connecting tops all but the power flash: the user just put them in and looks for the
    /// answer, and it is gone in 4 seconds, while the rest are still there afterwards.
    /// Volume and brightness top everything: they answer a key being pressed right now.
    /// The microphone or camera shows over the rest for a moment when it starts, then only above music,
    /// since a call can go on for an hour.
    enum Compact { case none, level, power, audioDevice, capture, update, countdown, calendar, download, claude, music }

    var compact: Compact {
        if levels.change != nil { return .level }
        if showsPowerChange, prefs.showBattery { return .power }
        if prefs.airPods, audioDevice.popup != nil { return .audioDevice }
        if prefs.capture, capture.justStarted, capture.current.isActive { return .capture }
        if updates.notice != nil { return .update } // A few seconds, once per version.
        if countdown.isActive, prefs.showTimer { return .countdown }
        if prefs.showCalendar, calendar.imminent != nil { return .calendar }
        if downloads.isActive { return .download }
        if prefs.showClaude, claude.shown != nil { return .claude }
        if prefs.capture, capture.current.isActive { return .capture }
        if prefs.showMusic, music.track?.isPlaying == true { return .music }
        return .none
    }

    var size: CGSize {
        if expanded {
            let height = Self.expandedHeight(rows, notchHeight: notchSize.height)
            return CGSize(width: Self.expandedWidth,
                          height: dropping ? max(height, notchSize.height + Self.dropZoneHeight) : height)
        }
        let wing: CGFloat = switch compact {
        case .none: 0
        case .music, .download: 40
        case .capture: capture.current.mic && capture.current.camera ? 54 : 40
        case .power, .countdown, .calendar, .claude: 58
        case .audioDevice: 64
        case .level, .update: 82
        }
        let below: CGFloat = compact == .audioDevice ? AudioDeviceCompact.extraHeight : 0
        return CGSize(width: notchSize.width + wing * 2, height: notchSize.height + below)
    }

    var acceptsDrops: Bool { prefs.airDrop || prefs.shelf }

    var isHeldOpen: Bool { Date() < heldOpenUntil || music.scrub != nil }

    func setExpanded(_ value: Bool) {
        if value {
            music.refreshIfStale()
            shelf.dropMissing()
            countdown.refreshToday()
            if demo == nil, prefs.showCalendar { calendar.recheckAccess() }
            if demo == nil { weather.refreshIfStale() }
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
