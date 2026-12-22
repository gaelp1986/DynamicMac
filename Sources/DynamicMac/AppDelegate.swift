import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var island: IslandController?
    private var statusItem: NSStatusItem?
    private let updateItem = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        island = IslandController()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.menuBarIcon
        let menu = NSMenu()
        menu.delegate = self
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit DynamicMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let version = UpdateService.shared.available
        updateItem.isHidden = version == nil
        updateItem.title = "Update to \(version?.description ?? "")…"
    }

    /// A screen outline with the notch, matching the app icon. A template image, so macOS tints it for light and dark menu bars.
    private static let menuBarIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let screen = NSBezierPath(roundedRect: NSRect(x: 1.65, y: 3.65, width: 14.7, height: 10.7), xRadius: 2.6, yRadius: 2.6)
            screen.lineWidth = 1.3
            NSColor.black.setStroke()
            screen.stroke()
            let notch = NSBezierPath()
            notch.move(to: NSPoint(x: 6.2, y: 3.4))
            notch.line(to: NSPoint(x: 6.2, y: 5.6))
            notch.appendArc(from: NSPoint(x: 6.2, y: 7.2), to: NSPoint(x: 7.8, y: 7.2), radius: 1.4)
            notch.line(to: NSPoint(x: 10.2, y: 7.2))
            notch.appendArc(from: NSPoint(x: 11.8, y: 7.2), to: NSPoint(x: 11.8, y: 5.6), radius: 1.4)
            notch.line(to: NSPoint(x: 11.8, y: 3.4))
            notch.close()
            NSColor.black.setFill()
            notch.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "DynamicMac"
        return image
    }()

    @objc private func openSettings() { SettingsWindow.shared.show() }
}
