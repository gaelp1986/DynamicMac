import Accelerate
import AppKit
import Combine
import SwiftUI

/// What the lock screen views need beyond the shared services.
final class LockScreenModel: ObservableObject {
    /// The cover, large, while the lock screen shows it.
    @Published var art: NSImage?
    @Published var backdrop: NSImage?
    /// Lyrics follow the song only while this is on (or the island is open).
    @Published var showsLyrics = false
    @Published var screenSize = CGSize(width: 1512, height: 982)
}

/// macOS keeps the lock screen above every ordinary window. A window only shows there from a "space" of its own at a
/// higher level, which takes private SkyLight calls; if a macOS update removes them, the lock screen just stays as it is.
enum LockScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    /// Made once and kept: an empty space costs nothing.
    private static let shared: (connection: Int32, space: Int32, add: AddWindows)? = {
        guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) else { return nil }
        func load<T>(_ name: String, _ type: T.Type) -> T? { dlsym(sky, name).map { unsafeBitCast($0, to: type) } }
        guard let main = load("SLSMainConnectionID", MainConnection.self), let create = load("SLSSpaceCreate", Create.self),
              let setLevel = load("SLSSpaceSetAbsoluteLevel", SetLevel.self), let show = load("SLSShowSpaces", Show.self),
              let add = load("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWindows.self) else { return nil }
        let connection = main()
        let space = create(connection, 1, 0)
        guard space != 0 else { return nil }
        _ = setLevel(connection, space, 400) // Just above the lock screen, where its notifications are.
        _ = show(connection, [space] as CFArray)
        return (connection, space, add)
    }()

    static func add(_ window: NSWindow) -> Bool {
        guard let shared, window.windowNumber > 0 else { return false }
        _ = shared.add(shared.connection, shared.space, [window.windowNumber] as CFArray, 7)
        return true
    }
}

/// Shows the clock, cover, lyrics and player on the lock screen. The windows exist only while the screen is locked and lit.
///
/// They never take the keyboard, so typing always goes to macOS's own password field, and nothing is drawn
/// over the bottom of the screen, where that field is. Only the player takes clicks.
final class LockScreenController {
    private let model: IslandModel
    private var windows: [NSWindow] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var whileShown: Set<AnyCancellable> = []
    private var displayAsleep = false
    private var artRequest = 0
    private let isDemo = ProcessInfo.processInfo.environment["DYNAMICMAC_DEMO"] == "lockscreen"

    init(model: IslandModel) {
        self.model = model
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            center.publisher(for: Notification.Name(name)).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.update()
                    // The session's own state can change a moment after the notification.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.update() }
                }.store(in: &subscriptions)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.screensDidSleepNotification)
            .sink { [weak self] _ in self?.displayAsleep = true; self?.update() }.store(in: &subscriptions)
        workspace.publisher(for: NSWorkspace.screensDidWakeNotification)
            .sink { [weak self] _ in self?.displayAsleep = false; self?.update() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self, !self.windows.isEmpty else { return }
                self.hide()
                self.update()
            }.store(in: &subscriptions)
        model.prefs.$lockScreen.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }.store(in: &subscriptions)
    }

    /// Asked of the login session itself: any app can send the notification, and a fake one must not cover the desktop.
    private static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func update() {
        let wanted = isDemo || (model.prefs.lockScreen && !displayAsleep && Self.isLocked)
        if wanted, windows.isEmpty { show() } else if !wanted, !windows.isEmpty { hide() }
    }

    private func show() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else { return }
        let frame = screen.frame
        model.lock.screenSize = frame.size
        let backdrop = panel(LockBackdropView(model: model, lock: model.lock, music: model.music, prefs: model.prefs), frame: frame)
        backdrop.ignoresMouseEvents = true
        let size = LockLayout.playerSize
        let player = panel(LockPlayerView(lock: model.lock, music: model.music, prefs: model.prefs),
                           frame: NSRect(x: frame.midX - size.width / 2,
                                         y: frame.maxY - frame.height * LockLayout.playerCenter - size.height / 2,
                                         width: size.width, height: size.height))
        windows = [backdrop, player]
        for window in windows {
            window.orderFrontRegardless()
            if !isDemo, !LockScreenSpace.add(window) {
                NSLog("DynamicMac: this macOS version doesn't allow lock screen windows")
                return hide()
            }
        }
        // Without music the player's window has nothing in it and must not swallow clicks.
        model.music.$track.map { $0 == nil }.removeDuplicates()
            .sink { [weak player] in player?.ignoresMouseEvents = $0 }.store(in: &whileShown)
        model.music.$cover.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.loadArt() }.store(in: &whileShown)
        model.prefs.$lockArt.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.model.lock.showsLyrics = $0; self?.loadArt() }.store(in: &whileShown)
    }

    private func hide() {
        whileShown = []
        windows.forEach { $0.orderOut(nil); $0.contentView = nil }
        windows = []
        artRequest += 1
        model.lock.showsLyrics = false
        model.lock.art = nil
        model.lock.backdrop = nil
    }

    private func panel<Content: View>(_ view: Content, frame: NSRect) -> NSPanel {
        let panel = IslandPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let host = FirstMouseHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(frame, display: true)
        return panel
    }

    private func loadArt() {
        artRequest += 1
        let request = artRequest
        func set(_ image: CGImage?) {
            model.lock.backdrop = image.flatMap(Self.backdrop).map { NSImage(cgImage: $0, size: .zero) }
            model.lock.art = image.map { NSImage(cgImage: $0, size: .zero) }
        }
        guard model.prefs.lockArt, let cover = model.music.cover else { return set(nil) }
        let small = cover.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        model.music.largeCover(maxSize: 900) { [weak self] large in
            guard let self, self.artRequest == request, !self.windows.isEmpty else { return }
            set(large ?? small)
        }
    }

    /// A blurred copy, made once per song. A live blur the size of the screen would cost far more.
    static func backdrop(_ image: CGImage) -> CGImage? {
        let side = 256
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        var pixels = vImage_Buffer(data: data, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
        var blurred = [UInt8](repeating: 0, count: side * side * 4)
        let done = blurred.withUnsafeMutableBytes { bytes -> Bool in
            var out = vImage_Buffer(data: bytes.baseAddress, height: pixels.height, width: pixels.width, rowBytes: side * 4)
            guard vImageTentConvolve_ARGB8888(&pixels, &out, nil, 0, 0, 51, 51, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError else { return false }
            memcpy(data, bytes.baseAddress!, side * side * 4)
            return true
        }
        return done ? context.makeImage() : nil
    }
}
