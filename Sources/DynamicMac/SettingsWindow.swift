import AppKit
import SwiftUI

/// The settings window. There is no SwiftUI App lifecycle here, so it is a plain NSWindow hosting SwiftUI.
/// Nothing of it exists until it is opened, and closing it frees it all again.
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()

    private var window: NSWindow?
    private var model: SettingsModel?

    func show() {
        if window == nil {
            let model = SettingsModel()
            let window = CloseableWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 640),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                         backing: .buffered, defer: false)
            window.title = "DynamicMac Settings"
            window.isReleasedWhenClosed = false // This object owns it.
            window.contentView = NSHostingView(rootView: SettingsView(prefs: .shared, model: model))
            window.delegate = self
            window.center()
            self.window = window
            self.model = model
        }
        // An accessory app is never frontmost by itself.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { model?.refresh() }
    func windowDidResignKey(_ notification: Notification) { model?.stopRecording() }

    func windowWillClose(_ notification: Notification) {
        model?.stopRecording()
        // Let AppKit finish closing before the window and its views go.
        DispatchQueue.main.async { [weak self] in
            // Reopened meanwhile: keep it.
            guard let self, self.window?.isVisible == false else { return }
            self.window?.contentView = nil
            self.window = nil
            self.model = nil
        }
    }
}

/// An accessory app has no menu bar to carry ⌘W, so the window handles it itself.
private final class CloseableWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
