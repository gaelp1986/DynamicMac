import SwiftUI

/// The calendar row of the open island: the next event, or why there is none.
struct CalendarRow: View {
    @ObservedObject var calendar: CalendarService

    var body: some View {
        HStack(spacing: 10) {
            if calendar.access == .granted, let event = calendar.next {
                eventRow(event)
            } else {
                Image(systemName: calendar.access == .denied ? "calendar.badge.exclamationmark" : "calendar")
                    .foregroundStyle(.red)
                    .frame(width: 16)
                switch calendar.access {
                case .granted:
                    Text("No more events today").foregroundStyle(.white.opacity(0.6))
                    Spacer()
                case .denied:
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Calendar access is off")
                        Text("Turn on DynamicMac in Privacy & Security › Calendars")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button("Open Settings", action: calendar.openSettings).buttonStyle(IslandButtonStyle(pill: true))
                case .unknown:
                    Text("Calendar")
                    Spacer()
                    Button("Allow Access", action: calendar.requestAccess).buttonStyle(IslandButtonStyle(pill: true))
                }
            }
        }
        .font(.system(size: 12, weight: .semibold))
    }

    @ViewBuilder private func eventRow(_ event: CalendarEvent) -> some View {
        Button { calendar.open(event) } label: {
            HStack(spacing: 10) {
                Circle().fill(event.color).frame(width: 8, height: 8).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title).lineLimit(1)
                    EventTime(event: event).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .help("Open in Calendar")
        if event.meetingURL != nil {
            Button { calendar.join(event) } label: { Label("Join", systemImage: "video.fill") }
                .buttonStyle(IslandButtonStyle(pill: true))
                .help(event.meetingURL?.host ?? "Join")
        }
    }
}

/// The closed island's "in 5m" beside the notch.
struct CalendarCompact: View {
    @ObservedObject var calendar: CalendarService

    var body: some View {
        if let event = calendar.imminent {
            HStack(spacing: 0) {
                Image(systemName: "calendar").foregroundStyle(event.color)
                Spacer()
                // Steps fall on whole minutes before the start, so "in 5m" turns into "in 4m" on time.
                TimelineView(.periodic(from: event.start.addingTimeInterval(-86_400), by: 60)) { context in
                    let minutes = Int((event.start.timeIntervalSince(context.date) / 60).rounded(.up))
                    Text(minutes > 0 ? "in \(minutes)m" : "now")
                }
            }
        }
    }
}

/// "in 12 min · 14:30 – 15:00", "Now · until 15:00", "Tomorrow · 09:00" and so on.
struct EventTime: View {
    let event: CalendarEvent

    var body: some View {
        // Only changes once a minute; while the island is closed it isn't drawn at all.
        TimelineView(.periodic(from: event.start.addingTimeInterval(-86_400), by: 60)) { context in
            Text(Self.describe(event, at: context.date)).lineLimit(1)
        }
    }

    static func describe(_ event: CalendarEvent, at now: Date) -> String {
        let calendar = Calendar.current
        let day = calendar.isDateInToday(event.start) || event.start <= now ? ""
            : calendar.isDateInTomorrow(event.start) ? "Tomorrow" : event.start.formatted(.dateTime.weekday(.wide))
        if event.isAllDay { return day.isEmpty ? "All day" : "\(day) · all day" }
        let start = event.start.formatted(date: .omitted, time: .shortened)
        let end = event.end.formatted(date: .omitted, time: .shortened)
        if event.start <= now { return "Now · until \(end)" }
        if !day.isEmpty { return "\(day) · \(start)" }
        let minutes = Int((event.start.timeIntervalSince(now) / 60).rounded(.up))
        return minutes <= 60 ? "in \(minutes) min · \(start) – \(end)" : "\(start) – \(end)"
    }
}
