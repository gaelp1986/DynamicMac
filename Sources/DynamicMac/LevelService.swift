import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import SwiftUI

/// What the island shows for a moment after the volume or brightness changes.
struct LevelChange: Equatable {
    enum Kind { case volume, brightness }
    var kind: Kind
    /// 0 to 1.
    var level: Double
    var muted = false
    /// The icon of the headphones or speakers in use, or nil for ordinary speakers.
    var output: String?

    var isSilent: Bool { kind == .volume && (muted || level <= 0) }

    var symbol: String {
        switch kind {
        case .brightness: return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .volume:
            if let output { return output }
            if isSilent { return "speaker.slash.fill" }
            return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        }
    }
}

/// A press of one of the special keys at the top of the keyboard.
struct MediaKey: Equatable {
    enum Key: Int { case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7 }
    let key: Key
    let isDown: Bool
    let isRepeat: Bool

    /// The key code, state and repeat flag are packed into one number. Nil for other keys, such as play.
    init?(subtype: Int, data1: Int) {
        guard subtype == 8, let key = Key(rawValue: (data1 >> 16) & 0xFFFF) else { return nil }
        self.key = key
        isDown = (data1 >> 8) & 0xFF == 0x0A
        isRepeat = data1 & 1 == 1
    }

    /// The next step up or down, on the same 16 steps macOS uses, or 64 with Shift-Option.
    static func step(_ level: Double, up: Bool, fine: Bool) -> Double {
        let steps = fine ? 64.0 : 16.0
        let position = level * steps
        // From between two steps, go to the next one and not past it. The slack absorbs rounding by the hardware.
        let next = up ? (position + 0.1).rounded(.down) + 1 : (position - 0.1).rounded(.up) - 1
        return min(max(next / steps, 0), 1)
    }
}

/// Shows volume and brightness in the island instead of macOS's own pop-up.
///
/// The pop-up only stays away if macOS never sees the key press, so with Accessibility access this takes the volume and
/// brightness keys and changes the level itself. It asks macOS for that one kind of event, so typing never passes
/// through here. A key it can't act on, such as volume on an HDMI display, goes on to macOS as usual.
/// Without the access, volume changes still show here, next to macOS's pop-up.
final class LevelService: ObservableObject {
    static let shared = LevelService()
    static let shownFor: TimeInterval = 1.4

    @Published private(set) var change: LevelChange?
    /// Whether the keys are ours. For the settings window.
    @Published private(set) var handlesKeys = false

    private var enabled = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var hide: DispatchWorkItem?
    private var accessObserver: NSObjectProtocol?
    private var device: AudioObjectID?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var outputListener: AudioObjectPropertyListenerBlock?
    /// Switching outputs also reports a new volume, which nobody asked to see.
    private var quietUntil = Date.distantPast
    private var feedback: NSSound?
    private var output: String?

    private static func outputSymbol() -> String? {
        guard let device = EqualizerService.defaultOutput() else { return nil }
        let output = SoundOutput(device)
        // The headphones popup may have learned the exact model from the battery list.
        let symbol = AudioDeviceService.symbols[output.name] ?? output.symbol
        // Older macOS versions lack some of the icons.
        return symbol.map { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? "headphones" : $0 }
    }

    // MARK: On and off

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            // Sent whenever an app gains or loses Accessibility access, so there is no need to keep checking.
            accessObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
                // The new answer is only there a moment later.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.updateTap() }
            }
            watchOutput()
        } else {
            if let accessObserver { DistributedNotificationCenter.default().removeObserver(accessObserver) }
            accessObserver = nil
            stopWatchingOutput()
            hide?.cancel()
            change = nil
            feedback = nil
        }
        updateTap()
    }

    /// Shows macOS's own dialog, which leads to the right place in System Settings.
    static func askForAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func showDemo() { change = LevelChange(kind: .volume, level: 0.625, output: "airpods.pro") }

    private func show(_ value: LevelChange) {
        var value = value
        if value.kind == .volume {
            // Looked up once per appearance, not for every step while a key is held.
            if change?.kind != .volume { output = Self.outputSymbol() }
            value.output = output
        }
        if change != value {
            withAnimation(.spring(response: change == nil ? 0.35 : 0.2, dampingFraction: 0.85)) { change = value }
        }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self?.change = nil }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.shownFor, execute: work)
    }

    // MARK: Keys

    func updateTap() {
        let wanted = enabled && AXIsProcessTrusted()
        if wanted, tap == nil {
            let mask = CGEventMask(1) << CGEventMask(NSEvent.EventType.systemDefined.rawValue)
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                    callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<LevelService>.fromOpaque(info).takeUnretainedValue()
                return service.handle(type, event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) // This object lives as long as the app.
            if let tap {
                tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
                CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                NSLog("DynamicMac: could not listen for the volume and brightness keys")
            }
        } else if !wanted, let tap {
            // Must go when the access does: a tap that is kept without it can hold up those keys.
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
            CFMachPortInvalidate(tap)
            self.tap = nil
            tapSource = nil
        }
        if handlesKeys != (tap != nil) { handlesKeys = tap != nil }
    }

    /// Returns true to keep the event from macOS.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS pauses a tap that answered too slowly.
            if let tap, AXIsProcessTrusted() { CGEvent.tapEnable(tap: tap, enable: true) } else {
                DispatchQueue.main.async { self.updateTap() }
            }
            return false
        }
        guard type.rawValue == UInt32(NSEvent.EventType.systemDefined.rawValue), let press = NSEvent(cgEvent: event),
              let key = MediaKey(subtype: Int(press.subtype.rawValue), data1: press.data1) else { return false }
        let option = press.modifierFlags.contains(.option), shift = press.modifierFlags.contains(.shift)
        if option, !shift { return false } // Opens System Settings.
        return perform(key, fine: option && shift, shift: shift && !option)
    }

    private func perform(_ key: MediaKey, fine: Bool, shift: Bool) -> Bool {
        switch key.key {
        case .brightnessUp, .brightnessDown:
            guard let display = Brightness.display(), let level = Brightness.get(display) else { return false }
            guard key.isDown else { return true }
            let next = MediaKey.step(level, up: key.key == .brightnessUp, fine: fine)
            guard Brightness.set(display, next) else { return false }
            show(LevelChange(kind: .brightness, level: next))
        case .volumeUp, .volumeDown:
            guard let device = EqualizerService.defaultOutput(), let level = Volume.level(device), Volume.canSetLevel(device) else { return false }
            guard key.isDown else {
                playFeedback(inverted: shift)
                return true
            }
            let up = key.key == .volumeUp
            let next = MediaKey.step(level, up: up, fine: fine)
            guard Volume.setLevel(device, next) else { return false }
            if up, Volume.isMuted(device) { Volume.setMuted(device, false) }
            show(LevelChange(kind: .volume, level: next, muted: Volume.isMuted(device)))
        case .mute:
            guard let device = EqualizerService.defaultOutput(), Volume.canMute(device) else { return false }
            guard key.isDown, !key.isRepeat else { return true }
            let muted = !Volume.isMuted(device)
            guard Volume.setMuted(device, muted) else { return false }
            show(LevelChange(kind: .volume, level: Volume.level(device) ?? 0, muted: muted))
        }
        return true
    }

    /// The tick macOS plays when "Play feedback when volume is changed" is on. Shift does the opposite, as in macOS.
    private func playFeedback(inverted: Bool) {
        guard UserDefaults.standard.bool(forKey: "com.apple.sound.beep.feedback") != inverted else { return }
        let path = "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"
        if feedback == nil { feedback = NSSound(contentsOfFile: path, byReference: true) }
        feedback?.stop()
        feedback?.play()
    }

    // MARK: Changes made elsewhere

    /// Control Center, a headset's buttons, or the keys while they aren't ours. Brightness is left out:
    /// macOS changes it by itself with the light in the room.
    private func watchOutput() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.followOutput() }
        var address = EqualizerService.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        outputListener = listener
        followOutput()
    }

    private func stopWatchingOutput() {
        if let outputListener {
            var address = EqualizerService.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, outputListener)
        }
        outputListener = nil
        stopFollowing()
    }

    private func followOutput() {
        stopFollowing()
        quietUntil = Date().addingTimeInterval(1.5)
        output = Self.outputSymbol() // The bar may be showing while the output changes.
        guard let device = EqualizerService.defaultOutput() else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.enabled, Date() > self.quietUntil, let level = Volume.level(device) else { return }
            self.show(LevelChange(kind: .volume, level: level, muted: Volume.isMuted(device)))
        }
        for selector in Volume.selectors {
            var address = EqualizerService.address(selector, scope: kAudioObjectPropertyScopeOutput)
            if AudioObjectHasProperty(device, &address) { AudioObjectAddPropertyListenerBlock(device, &address, .main, listener) }
        }
        self.device = device
        volumeListener = listener
    }

    private func stopFollowing() {
        if let device, let volumeListener {
            for selector in Volume.selectors {
                var address = EqualizerService.address(selector, scope: kAudioObjectPropertyScopeOutput)
                AudioObjectRemovePropertyListenerBlock(device, &address, .main, volumeListener)
            }
        }
        device = nil
        volumeListener = nil
    }
}

/// The output's volume, as in Control Center.
enum Volume {
    static let selectors = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute]

    static func level(_ device: AudioObjectID) -> Double? {
        var a = EqualizerService.address(selectors[0], scope: kAudioObjectPropertyScopeOutput)
        var value: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr, value.isFinite else { return nil }
        return Double(min(max(value, 0), 1))
    }

    static func canSetLevel(_ device: AudioObjectID) -> Bool { isSettable(device, selectors[0]) }
    static func canMute(_ device: AudioObjectID) -> Bool { isSettable(device, selectors[1]) }

    static func setLevel(_ device: AudioObjectID, _ level: Double) -> Bool {
        var a = EqualizerService.address(selectors[0], scope: kAudioObjectPropertyScopeOutput), value = Float32(level)
        return AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        EqualizerService.uint32(device, selectors[1], scope: kAudioObjectPropertyScopeOutput) == 1
    }

    @discardableResult static func setMuted(_ device: AudioObjectID, _ muted: Bool) -> Bool {
        var a = EqualizerService.address(selectors[1], scope: kAudioObjectPropertyScopeOutput), value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func isSettable(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var a = EqualizerService.address(selector, scope: kAudioObjectPropertyScopeOutput), settable = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &a) && AudioObjectIsPropertySettable(device, &a, &settable) == noErr && settable.boolValue
    }
}

/// Apple has no public way to set a display's brightness, so this uses the private DisplayServices.
/// If a macOS update removes it, the keys simply go back to macOS.
enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool

    private static let calls: (get: Get, set: Set, canChange: CanChange)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let get = dlsym(library, "DisplayServicesGetBrightness"), let set = dlsym(library, "DisplayServicesSetBrightness"),
              let can = dlsym(library, "DisplayServicesCanChangeBrightness") else { return nil }
        return (unsafeBitCast(get, to: Get.self), unsafeBitCast(set, to: Set.self), unsafeBitCast(can, to: CanChange.self))
    }()

    /// The display the pointer is on if its brightness can change, else the built-in one.
    static func display() -> CGDirectDisplayID? {
        guard let calls else { return nil }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let ids = NSScreen.screens.compactMap { screen in (screen.deviceDescription[key] as? CGDirectDisplayID).map { (screen, $0) } }
        let underPointer = ids.first { NSMouseInRect(NSEvent.mouseLocation, $0.0.frame, false) }?.1
        return [underPointer, ids.first { CGDisplayIsBuiltin($0.1) != 0 }?.1].compactMap { $0 }.first(where: calls.canChange)
    }

    static func get(_ display: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        guard let calls, calls.get(display, &value) == 0, value.isFinite else { return nil }
        return Double(min(max(value, 0), 1))
    }

    static func set(_ display: CGDirectDisplayID, _ level: Double) -> Bool { calls?.set(display, Float(level)) == 0 }
}
