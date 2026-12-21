import AppKit
import EventKit
import SwiftUI

struct CalendarEvent: Identifiable {
    let id: String
    /// nil for the demo event, which Calendar.app can't show.
    let eventIdentifier: String?
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: Color
    let meetingURL: URL?
}

/// Today's remaining events from EventKit, and the next one even if it is tomorrow.
/// Nothing polls: the store, the day change and wake tell us when to fetch again, and one
/// timer fires at the next moment the display changes (an alert starts, an event starts or ends).
final class CalendarService: ObservableObject {
    enum Access { case unknown, granted, denied }

    /// How long before a start the closed island shows the event.
    static let alertLead: TimeInterval = 10 * 60
    /// How long after a start it keeps saying "now".
    static let nowWindow: TimeInterval = 2 * 60

    @Published private(set) var access: Access = .unknown
    @Published private(set) var events: [CalendarEvent] = []

    var onEventStart: (() -> Void)?

    /// Lazy, so demo mode never touches EventKit.
    private lazy var store = EKEventStore()
    private let queue = DispatchQueue(label: "dynamicmac.calendar", qos: .utility)
    /// Everything fetched, including tomorrow; `events` is the part worth showing right now.
    private var fetched: [CalendarEvent] = []
    private var boundary: Timer?
    private var fetchScheduled = false
    private var started = false
    /// Hidden in Settings: nothing is fetched or timed.
    private var paused = false

    /// Turns the calendar on or off. Access is only asked for once it is first on.
    func setEnabled(_ on: Bool) {
        paused = !on
        if !on {
            boundary?.invalidate()
            boundary = nil
            fetched = []
            if !events.isEmpty { events = [] }
        } else if started {
            fetch()
        } else {
            start()
        }
    }

    private func start() {
        started = true
        let center = NotificationCenter.default
        // A new time zone or clock also moves "today" and every boundary.
        for name: Notification.Name in [.EKEventStoreChanged, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.fetchSoon() }
        }
        // Timers stand still during sleep, and events may have changed on other devices meanwhile.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.fetchSoon() }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
            fetch()
        case .notDetermined:
            requestAccess()
        default:
            access = .denied
            NSLog("DynamicMac: calendar access is off")
        }
    }

    func requestAccess() {
        NSLog("DynamicMac: asking for calendar access")
        store.requestFullAccessToEvents { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                NSLog("DynamicMac: calendar access %@%@", granted ? "granted" : "denied",
                      error.map { " (\($0.localizedDescription))" } ?? "")
                self.access = granted ? .granted : .denied
                if granted { self.fetch() }
            }
        }
    }

    /// Turning access on in System Settings while the app runs posts nothing reliable,
    /// so look again whenever it could matter. One cheap check, and only while access is off.
    func recheckAccess() {
        guard access == .denied, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        NSLog("DynamicMac: calendar access turned on")
        access = .granted
        let store = self.store
        queue.async { store.reset() } // A store made before access was granted can keep answering with nothing.
        fetch()
    }

    /// The event for the expanded row: the next one to start, else the one under way, else an all-day one.
    var next: CalendarEvent? {
        let now = Date()
        return events.first { !$0.isAllDay && $0.start > now - Self.nowWindow }
            ?? events.first { !$0.isAllDay } ?? events.first
    }

    /// An event about to start, or that just started, for the closed island.
    var imminent: CalendarEvent? {
        let now = Date()
        return events.first { !$0.isAllDay && $0.start - Self.alertLead <= now && now < $0.start + Self.nowWindow }
    }

    func open(_ event: CalendarEvent) {
        if let id = event.eventIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(id)?method=show&options=more"), NSWorkspace.shared.open(url) { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    func join(_ event: CalendarEvent) {
        if let url = event.meetingURL { NSWorkspace.shared.open(url) }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func showDemo() {
        access = .granted
        let start = Date().addingTimeInterval(5 * 60)
        fetched = [CalendarEvent(id: "demo", eventIdentifier: nil, title: "Design review", start: start,
                                 end: start.addingTimeInterval(30 * 60), isAllDay: false, color: .blue,
                                 meetingURL: URL(string: "https://zoom.us/j/123456789"))]
        update(fired: false)
    }

    // MARK: Fetching

    /// Saving one event can post several change notifications; fetch once.
    private func fetchSoon() {
        guard !paused else { return }
        if access == .denied { return recheckAccess() }
        guard access == .granted, !fetchScheduled else { return }
        fetchScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.fetchScheduled = false
            self?.fetch()
        }
    }

    private func fetch() {
        guard access == .granted, !paused else { return }
        let store = self.store
        queue.async { [weak self] in
            let loaded = Self.load(from: store)
            DispatchQueue.main.async {
                guard let self, !self.paused else { return }
                self.fetched = loaded
                self.update(fired: false)
                // Counts only: titles are private.
                NSLog("DynamicMac: %d calendar events until tomorrow night, %d shown", loaded.count, self.events.count)
            }
        }
    }

    /// Only now to the end of tomorrow: enough for "next event" and cheap to read.
    private static func load(from store: EKEventStore) -> [CalendarEvent] {
        let calendar = Calendar.current
        let now = Date()
        guard let end = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now)) else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
            .filter { $0.status != .canceled && !isDeclined($0) }
            .sorted { $0.startDate < $1.startDate }
            .map { event in
                CalendarEvent(id: "\(event.eventIdentifier ?? "")@\(event.startDate.timeIntervalSince1970)",
                              eventIdentifier: event.eventIdentifier,
                              title: event.title?.isEmpty == false ? event.title : "Untitled event",
                              start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                              color: event.calendar.map { Color(cgColor: $0.cgColor) } ?? .blue,
                              meetingURL: meetingURL(in: event))
            }
    }

    private static func isDeclined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    private static let meetingPattern = try! NSRegularExpression(
        pattern: #"https://(?:[\w-]+\.)*(?:zoom\.us/(?:j|my|w|s)/|meet\.google\.com/|teams\.microsoft\.com/l/meetup-join/|teams\.live\.com/meet/|facetime\.apple\.com/join)[^\s<>"'()\[\]]*"#,
        options: .caseInsensitive)

    /// The first Zoom, Meet, Teams or FaceTime link in the URL field, then the location, then the notes.
    private static func meetingURL(in event: EKEvent) -> URL? {
        for text in [event.url?.absoluteString, event.location, event.notes].compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            guard let match = meetingPattern.firstMatch(in: text, range: range),
                  let found = Range(match.range, in: text) else { continue }
            // Links written in a sentence often end with punctuation that isn't part of them.
            let link = text[found].trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
            if let url = URL(string: link) { return url }
        }
        return nil
    }

    // MARK: Boundaries

    private func update(fired: Bool) {
        let now = Date()
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let live = fetched.filter { $0.end > now }
        var shown = live.filter { $0.start < tomorrow }
        if !shown.contains(where: { !$0.isAllDay }), let first = live.first(where: { !$0.isAllDay && $0.start >= tomorrow }) {
            shown.append(first)
        }
        events = shown // Also republishes when only the time moved on, so `imminent` is read again.
        // Only a timer firing on time counts: waking up long after a start shouldn't pop the island open.
        if fired, shown.contains(where: { !$0.isAllDay && abs($0.start.timeIntervalSince(now)) < 5 }) {
            onEventStart?()
        }
        scheduleBoundary(after: now)
    }

    /// One timer, for the next moment anything shown changes. Midnight comes from NSCalendarDayChanged.
    private func scheduleBoundary(after now: Date) {
        boundary?.invalidate()
        boundary = nil
        let moments = events.filter { !$0.isAllDay }
            .flatMap { [$0.start - Self.alertLead, $0.start, $0.start + Self.nowWindow, $0.end] }
        guard let next = moments.filter({ $0 > now.addingTimeInterval(0.5) }).min() else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.update(fired: true) }
        timer.tolerance = 1 // Lets macOS batch the wake-up with others.
        RunLoop.main.add(timer, forMode: .common)
        boundary = timer
    }
}
