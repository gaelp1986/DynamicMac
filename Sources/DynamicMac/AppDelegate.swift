import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var island: IslandController?
    private var statusItem: NSStatusItem?
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let claudeItem = NSMenuItem(title: "Show Claude Code Activity", action: #selector(toggleClaude), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        island = IslandController()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "DynamicMac")
        let menu = NSMenu()
        menu.delegate = self
        loginItem.target = self
        menu.addItem(loginItem)
        claudeItem.target = self
        claudeItem.toolTip = "Adds a small hook to Claude Code's settings so the notch shows what it is doing"
        menu.addItem(claudeItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit DynamicMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        claudeItem.state = ClaudeHooks.isInstalled ? .on : .off
    }

    @objc private func toggleClaude() {
        do {
            if ClaudeHooks.isInstalled { try ClaudeHooks.uninstall() } else { try ClaudeHooks.install() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Claude Code's settings"
            alert.informativeText = (error as? ClaudeHooks.Failure)?.message ?? error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("DynamicMac: launch at login failed: %@", String(describing: error))
        }
    }
}
