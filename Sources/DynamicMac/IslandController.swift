import AppKit
import Combine
import SwiftUI

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // AppKit normally pushes windows below the menu bar; the island must overlap it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Lets buttons react to the first click even though the panel is never key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the window: where it sits, when it expands, and when it takes clicks.
final class IslandController {
    private let model = IslandModel()
    private let lockScreen: LockScreenController
    private let panel: IslandPanel
    private var screenFrame: NSRect = .zero
    private var monitors: [Any] = []
    private var pendingHover: DispatchWorkItem?
    private var pendingDropEnd: DispatchWorkItem?
    private var pointerPoll: Timer?
    private var subscriptions: Set<AnyCancellable> = []

    init() {
        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        lockScreen = LockScreenController(model: model)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let host = FirstMouseHostingView(rootView: IslandView(model: model, music: model.music,
                                                              countdown: model.countdown, battery: model.battery,
                                                              calendar: model.calendar, claude: model.claude))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host

        reposition()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.reposition() }

        // Mouse monitors need no permission, unlike keyboard ones.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.mouseEvent(e) }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.mouseEvent(e); return e }) {
            monitors.append(m)
        }
        // Two-finger swipes over the music row. The panel only gets these while the pointer is over it.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in self?.scrolled(e); return e }) {
            monitors.append(m)
        }

        model.$expanded.removeDuplicates().sink { [weak self] in self?.expansionChanged($0) }.store(in: &subscriptions)
        Preferences.shared.$display.removeDuplicates().dropFirst()
            .sink { [weak self] in self?.reposition(display: $0) }.store(in: &subscriptions)
    }

    /// "notch": the built-in display with the notch, else the menu bar's. "main": always the menu bar's,
    /// which is the first screen. `display` is passed in because $display sends before the value is stored.
    private func reposition(display: String = Preferences.shared.display) {
        let screens = NSScreen.screens
        let notched = display == "notch" ? screens.first(where: { $0.safeAreaInsets.top > 0 }) : nil
        guard let screen = notched ?? screens.first else { return }
        screenFrame = screen.frame
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            model.notchSize = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        } else {
            model.notchSize = CGSize(width: 170, height: max(24, screen.frame.maxY - screen.visibleFrame.maxY))
        }
        // Room for the tallest open island (every row showing) plus its shadow, which reaches about 16 pt below.
        let size = CGSize(width: IslandModel.expandedWidth + 80,
                          height: IslandModel.tallestHeight(notchHeight: model.notchSize.height) + 34)
        panel.setFrame(NSRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
    }

    private var pointerInside: Bool {
        let size = model.size
        // One extra point on top so a pointer pinned to the screen edge still counts.
        let rect = NSRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height,
                          width: size.width, height: size.height + 1)
        return rect.contains(NSEvent.mouseLocation)
    }

    private func checkWantsExpanded() -> Bool {
        let inside = pointerInside || model.music.scrub != nil // A drag may stray outside.
        // Everything outside the visible shape must stay clickable for the apps below.
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        return inside || model.isHeldOpen
    }

    private func mouseEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown: if model.acceptsDrops { model.drop.mouseDown() }
        case .leftMouseUp: dragEnded()
        case .leftMouseDragged: dragMoved()
        default: break
        }
        pointerMoved()
    }

    /// Files dragged to the notch open the drop zones. The panel must take mouse events to receive the drop.
    private func dragMoved() {
        guard model.acceptsDrops, !model.dropping, !model.shelf.isDragging, model.music.scrub == nil else { return }
        let p = NSEvent.mouseLocation
        // Same cheap exit as hovering: the pasteboard is only looked at near the notch,
        // or anywhere over the island once it is open, since it has no other drop target.
        let near = model.expanded ? pointerInside
            : p.y >= screenFrame.maxY - model.notchSize.height - 40 && abs(p.x - screenFrame.midX) <= IslandModel.expandedWidth / 2
        guard near, model.drop.isDraggingFiles else { return }
        pendingHover?.cancel()
        pendingHover = nil
        pendingDropEnd?.cancel()
        pendingDropEnd = nil
        panel.ignoresMouseEvents = false
        Haptics.tap(.alignment)
        model.setDropping(true)
    }

    /// The drop itself arrives around the same time, so wait a moment before leaving the drop state.
    private func dragEnded() {
        // Other clicks leave it alone, which also keeps DYNAMICMAC_DEMO=drop up.
        guard model.drop.mouseUp(), model.dropping else { return }
        // Cancellable, so a quick second drag isn't closed by the end of the first.
        let work = DispatchWorkItem { [weak self] in
            self?.pendingDropEnd = nil
            self?.model.setDropping(false)
        }
        pendingDropEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func pointerMoved() {
        // Most mouse movement is nowhere near the notch, so get out early, without working out the size.
        // The headphones popup hangs below the notch, so while it shows the island reaches further down.
        let below = model.audioDevice.popup == nil ? 0 : AudioDeviceCompact.extraHeight
        if !model.expanded, pendingHover == nil, panel.ignoresMouseEvents, !model.isHeldOpen,
           NSEvent.mouseLocation.y < screenFrame.maxY - model.notchSize.height - below - 2 { return }
        let wantsExpanded = checkWantsExpanded()
        guard wantsExpanded != model.expanded else {
            pendingHover?.cancel()
            pendingHover = nil
            return
        }
        guard pendingHover == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingHover = nil
            // The pointer may have left, or an alert opened, without another mouse event.
            guard self.checkWantsExpanded() == wantsExpanded else { return }
            if wantsExpanded { Haptics.tap(.alignment) }
            self.model.setExpanded(wantsExpanded)
        }
        pendingHover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (wantsExpanded ? 0.1 : 0.25), execute: work)
    }

    private func scrolled(_ event: NSEvent) {
        // The music row sits right under the header, which is as tall as the notch.
        let top = screenFrame.maxY - model.notchSize.height
        let row = NSRect(x: screenFrame.midX - IslandModel.expandedWidth / 2, y: top - 76,
                         width: IslandModel.expandedWidth, height: 76)
        // The music row is the first row whenever it is shown.
        let canSkip = model.expanded && !model.dropping && model.prefs.showMusic && model.music.track != nil
        model.swipe.handle(event, startsInRow: canSkip && row.contains(NSEvent.mouseLocation))
    }

    /// While open, poll too: a still pointer sends no events, and the panel may auto-close.
    private func expansionChanged(_ expanded: Bool) {
        pointerPoll?.invalidate()
        pointerPoll = nil
        // A swipe still under way never gets its end once the pointer has left, so drop it here.
        guard expanded else { return model.swipe.cancel() }
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.pointerMoved() }
        timer.tolerance = 0.05 // Lets macOS group these wake-ups with others.
        RunLoop.main.add(timer, forMode: .common)
        pointerPoll = timer
    }
}
