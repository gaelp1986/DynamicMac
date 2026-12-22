import AppKit
import SwiftUI

/// Asks GitHub about once a day whether there is a newer release, and says so. It never downloads or installs anything.
/// The request carries nothing about the user or this Mac beyond what any web request does.
/// Used on the main thread only.
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    /// Numbers only, so nothing else from the answer is ever shown.
    struct Version: Comparable, CustomStringConvertible {
        let parts: [Int]

        /// "1.2" or "v1.2.3". Nil for anything else, such as "2.0-beta".
        init?(_ text: String) {
            let pieces = (text.hasPrefix("v") ? String(text.dropFirst()) : text).split(separator: ".", omittingEmptySubsequences: false)
            guard (1...4).contains(pieces.count),
                  pieces.allSatisfy({ (1...5).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
            parts = pieces.compactMap { Int($0) }
        }

        var description: String { parts.map(String.init).joined(separator: ".") }

        /// 1.2 and 1.2.0 are the same.
        private var padded: [Int] { parts + Array(repeating: 0, count: 4 - parts.count) }
        static func == (a: Version, b: Version) -> Bool { a.padded == b.padded }
        static func < (a: Version, b: Version) -> Bool { a.padded.lexicographicallyPrecedes(b.padded) }
    }

    enum Status { case idle, checking, upToDate, failed }

    static let page = URL(string: "https://github.com/gaelp1986/DynamicMac/releases/latest")!
    static let command = "curl -fsSL https://raw.githubusercontent.com/gaelp1986/DynamicMac/main/install.sh | bash"
    private static let api = URL(string: "https://api.github.com/repos/gaelp1986/DynamicMac/releases/latest")!
    static let day: TimeInterval = 24 * 3600
    static let retry: TimeInterval = 3 * 3600

    /// The newer version, if there is one.
    @Published private(set) var available: Version?
    /// What the notch shows for a few seconds, once per version.
    @Published private(set) var notice: Version?
    /// How the last check went, for the settings window.
    @Published private(set) var status = Status.idle

    typealias Load = (URL, @escaping (Data?, Error?) -> Void) -> Void
    private let load: Load
    private let defaults: UserDefaults
    private let current: Version?
    private var enabled = false
    private var timer: DispatchSourceTimer?
    private var hide: DispatchWorkItem?

    init(defaults: UserDefaults = .standard,
         current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         load: @escaping Load = { WeatherDownload.start($0, completion: $1) }) {
        self.defaults = defaults
        self.current = Version(current)
        self.load = load
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            // Found before a restart. Gone once that version is installed.
            found(defaults.string(forKey: "updateLatest").flatMap(Version.init))
            schedule(after: untilNextCheck())
        } else {
            timer?.cancel()
            timer = nil
            hide?.cancel()
            available = nil
            notice = nil
            status = .idle
        }
    }

    /// A day after the last check, however often the app is restarted. Not right at launch, when a Mac starting up is busy.
    func untilNextCheck(now: Date = Date()) -> TimeInterval {
        let since = now.timeIntervalSince1970 - defaults.double(forKey: "updateChecked")
        return since < 0 ? Self.day : max(30, Self.day - since) // Negative if the clock was set back.
    }

    /// One timer, with room for macOS to run it together with others. Wall time, so days asleep count too.
    private func schedule(after delay: TimeInterval) {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + delay, leeway: .seconds(delay > 600 ? 600 : 5))
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
        self.timer = timer
    }

    /// Also for the button in Settings, which works with the daily check off.
    func check() {
        guard status != .checking else { return }
        status = .checking
        load(Self.api) { [weak self] data, _ in
            guard let self else { return }
            struct Release: Decodable { let tag_name: String }
            let latest = data.flatMap { try? JSONDecoder().decode(Release.self, from: $0) }.flatMap { Version($0.tag_name) }
            if let latest {
                self.defaults.set(latest.description, forKey: "updateLatest")
                self.defaults.set(Date().timeIntervalSince1970, forKey: "updateChecked")
                self.found(latest)
            }
            self.status = latest == nil ? .failed : .upToDate
            if self.enabled { self.schedule(after: latest == nil ? Self.retry : Self.day) }
        }
    }

    private func found(_ latest: Version?) {
        guard let latest, let current, latest > current else { return available = nil }
        available = latest
        // Once per version, so it never nags. The menu and Settings keep showing it.
        guard enabled, defaults.string(forKey: "updateNoticed") != latest.description else { return }
        defaults.set(latest.description, forKey: "updateNoticed")
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { notice = latest }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { self?.notice = nil } }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    func openPage() { NSWorkspace.shared.open(Self.page) }

    func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.command, forType: .string)
    }

    func showDemo() {
        available = Version("1.1")
        notice = available
    }
}

/// Either side of the notch, for a few seconds.
struct UpdateCompact: View {
    let version: UpdateService.Version?

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold)).foregroundStyle(.yellow)
                Text("Update")
            }
            Spacer()
            Text(version?.description ?? "").lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 60, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("DynamicMac \(version?.description ?? "") is available")
    }
}

struct UpdateSection: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var updates: UpdateService

    var body: some View {
        Section("Updates") {
            if let version = updates.available {
                VStack(alignment: .leading, spacing: 8) {
                    Text("DynamicMac \(version.description) is available").font(.headline)
                    Text("To update, paste the command into Terminal. Your settings stay as they are.").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Copy Update Command", action: updates.copyCommand)
                        Button("What's New", action: updates.openPage)
                    }
                }
            }
            Toggle(isOn: $prefs.updateCheck) {
                Text("Check for updates")
                Text("Asks GitHub about once a day. Nothing is installed by itself")
            }
            HStack {
                Text(message).foregroundStyle(.secondary)
                Spacer()
                Button("Check Now", action: updates.check).disabled(updates.status == .checking)
            }
        }
    }

    private var message: String {
        switch updates.status {
        case .idle: "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")"
        case .checking: "Checking…"
        case .upToDate: updates.available == nil ? "You have the latest version" : "Update available"
        case .failed: "Couldn't reach GitHub"
        }
    }
}
