import Foundation
import SwiftUI

/// Follows downloads into the Downloads folder. Browsers report their progress to macOS, which draws it on the file in
/// Finder, and this listens to the same reports. No file is opened and nothing polls.
/// Used on the main thread only.
final class DownloadService: ObservableObject, @unchecked Sendable {
    struct Item: Identifiable, Equatable {
        let id: UUID
        var name: String
        /// 0 to 1, or nil while the size is unknown.
        var fraction: Double?
    }

    @Published private(set) var items: [Item] = []
    /// The name of a download that just ended well, for a few seconds.
    @Published private(set) var finished: String?

    var isActive: Bool { !items.isEmpty || finished != nil }
    /// All of them together. Nil if none has a known size.
    var overall: Double? {
        let known = items.compactMap(\.fraction)
        return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
    }

    private var subscriber: Any?
    private var observers: [UUID: NSKeyValueObservation] = [:]
    private var hide: DispatchWorkItem?

    func setEnabled(_ on: Bool, folder: URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first) {
        if on, subscriber == nil, let folder {
            subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in self?.started(progress) }
        } else if !on, let subscriber {
            Progress.removeSubscriber(subscriber)
            self.subscriber = nil
            observers = [:]
            items = []
            finished = nil
        }
    }

    func showDemo() { items = [Item(id: UUID(), name: "Holiday photos.zip", fraction: 0.62)] }

    /// Called on the main thread, as is everything about a progress. The result runs when the report ends.
    private func started(_ progress: Progress) -> (@Sendable () -> Void)? {
        // Copies and unzipping are reported the same way.
        let kind = progress.userInfo[.fileOperationKindKey].map { ($0 as? Progress.FileOperationKind)?.rawValue ?? "\($0)" }
        guard kind == Progress.FileOperationKind.downloading.rawValue || kind == Progress.FileOperationKind.receiving.rawValue,
              items.count < 20 else { return nil }
        let id = UUID()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            items.append(Item(id: id, name: Self.name(progress.userInfo[.fileURLKey] as? URL), fraction: Self.fraction(progress)))
        }
        observers[id] = progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            guard let self, let i = self.items.firstIndex(where: { $0.id == id }) else { return }
            var item = self.items[i]
            item.fraction = Self.fraction(progress)
            item.name = Self.name(progress.userInfo[.fileURLKey] as? URL) // Chrome settles on the real name later.
            if item != self.items[i] { self.items[i] = item }
        }
        return { [weak self] in
            DispatchQueue.main.async { self?.ended(id, done: !progress.isCancelled && (progress.isFinished || progress.fractionCompleted >= 1)) }
        }
    }

    private func ended(_ id: UUID, done: Bool) {
        observers[id] = nil
        guard let item = items.first(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            items.removeAll { $0.id == id }
            if done { finished = item.name }
        }
        guard done else { return }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { self?.finished = nil } }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    /// In whole percents, so a fast download redraws at most 100 times. Any app can send odd numbers.
    static func fraction(_ progress: Progress) -> Double? {
        let value = progress.fractionCompleted
        guard !progress.isIndeterminate, progress.totalUnitCount > 0, value.isFinite else { return nil }
        return (min(max(value, 0), 1) * 100).rounded(.down) / 100
    }

    /// Without the ending browsers add to unfinished files.
    static func name(_ url: URL?) -> String {
        guard var url else { return "Download" }
        if ["crdownload", "download", "part", "opdownload"].contains(url.pathExtension.lowercased()) { url.deletePathExtension() }
        let name = String(url.lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init).prefix(120))
        return name.isEmpty || name.hasPrefix("Unconfirmed ") ? "Download" : name
    }
}

/// A ring that fills up, with the percentage inside.
private struct DownloadRing: View {
    let fraction: Double?

    var body: some View {
        ZStack {
            Circle().stroke(.blue.opacity(0.3), lineWidth: 2.5)
            Circle().trim(from: 0, to: fraction ?? 0.25)
                .stroke(.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let fraction { Text("\(Int((fraction * 100).rounded()))").font(.system(size: 8, weight: .bold).monospacedDigit()) }
        }
        .frame(width: 20, height: 20)
    }
}

struct DownloadCompact: View {
    @ObservedObject var downloads: DownloadService

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 14)).foregroundStyle(.blue)
            Spacer()
            if downloads.items.isEmpty { Image(systemName: "checkmark.circle.fill").font(.system(size: 14)).foregroundStyle(.green) } else {
                DownloadRing(fraction: downloads.overall)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(downloads.items.isEmpty ? "Download finished" : "Downloading")
        .accessibilityValue(downloads.items.isEmpty ? "" : downloads.overall.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}

struct DownloadRow: View {
    @ObservedObject var downloads: DownloadService

    var body: some View {
        let item = downloads.items.first
        HStack(spacing: 10) {
            Image(systemName: item == nil ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                .font(.system(size: 16)).foregroundStyle(item == nil ? .green : .blue)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(downloads.items.count > 1 ? "\(downloads.items.count) downloads" : item?.name ?? downloads.finished ?? "")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(item == nil ? "Downloaded" : downloads.overall.map { "\(Int(($0 * 100).rounded()))%" } ?? "Downloading")
                        .foregroundStyle(.white.opacity(0.6))
                }
                if item != nil {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.2))
                            Capsule().fill(.blue).frame(width: geo.size.width * (downloads.overall ?? 0))
                        }
                    }
                    .frame(height: 3)
                }
            }
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}
