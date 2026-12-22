import AppKit
import CoreAudio
import Foundation
import IOKit.ps
import SwiftUI

/// Battery levels of a pair of earbuds and their case, or of single-battery headphones.
struct HeadphoneBattery: Equatable {
    var left: Int?
    var right: Int?
    var `case`: Int?
    var single: Int?

    var isEmpty: Bool { left == nil && right == nil && `case` == nil && single == nil }
    /// The level beside the notch: the emptier bud, since that one runs out first.
    var headline: Int? {
        switch (left, right) {
        case let (l?, r?): min(l, r)
        case let (l?, nil): l
        case let (nil, r?): r
        default: single
        }
    }
}

/// The few seconds of "your AirPods are here" (or gone) beside the notch.
struct AudioDevicePopup: Equatable {
    enum Kind { case connected, disconnected }
    var kind: Kind
    var name: String
    var symbol: String
    var battery = HeadphoneBattery()
}

/// Notices Bluetooth headphones becoming the sound output, or going away, from CoreAudio's own change
/// notifications. CoreAudio needs no permission, unlike IOBluetooth, which would ask for Bluetooth access.
/// Battery comes from the power-source list, where macOS publishes AirPods buds and case like any accessory.
final class AudioDeviceService: ObservableObject {
    @Published private(set) var popup: AudioDevicePopup?

    static let shownFor: TimeInterval = 4

    private struct Device: Equatable {
        let id: AudioObjectID
        let uid: String
        let name: String
        let modelUID: String
    }

    /// The Bluetooth device that is, or just was, the output.
    private var tracked: Device?
    /// When `tracked` stopped being the output. macOS may switch the output away just before
    /// it removes the device, so a removal shortly after still counts as a disconnect.
    private var trackedLostOutputAt: Date?
    private var started = false
    private var hide: DispatchWorkItem?
    private var batterySource: CFRunLoopSource?
    /// Icons by device name, so a disconnect shows the one the battery list's product ID picked at connect.
    private var symbols: [String: String] = [:]

    func start() {
        guard !started else { return }
        started = true
        let system = AudioObjectID(kAudioObjectSystemObject)
        // Whatever is connected at launch was not "just connected", so only remember it.
        if let device = Self.device(Self.defaultOutput()), device.isBluetooth { tracked = device.device }
        var output = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(system, &output, .main) { [weak self] _, _ in self?.outputChanged() }
        var devices = Self.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(system, &devices, .main) { [weak self] _, _ in self?.devicesChanged() }
    }

    func showDemo() {
        popup = AudioDevicePopup(kind: .connected, name: "AirPods Pro", symbol: "airpods.pro",
                                 battery: HeadphoneBattery(left: 80, right: 75, case: 55))
    }

    /// The Bluetooth headphones in use right now, with their battery. Read on demand, for the lock screen.
    func headphones() -> AudioDevicePopup? {
        guard started else { return popup } // Only a demo has one without starting.
        guard let tracked, trackedLostOutputAt == nil else { return nil }
        var result = AudioDevicePopup(kind: .connected, name: tracked.name, symbol: symbols[tracked.name]
            ?? Self.symbol(productID: Self.productID(modelUID: tracked.modelUID), name: tracked.name))
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            let sources = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            result.battery = Self.battery(from: sources, address: Self.bluetoothAddress(uid: tracked.uid), name: tracked.name).0
        }
        return result
    }

    // MARK: Events

    private func outputChanged() {
        let current = Self.device(Self.defaultOutput())
        if let current, current.isBluetooth {
            guard current.device.uid != tracked?.uid || trackedLostOutputAt != nil else { return }
            let isNew = current.device.uid != tracked?.uid
            tracked = current.device
            trackedLostOutputAt = nil
            if isNew { show(.connected, current.device) }
            return
        }
        guard let tracked, trackedLostOutputAt == nil else { return }
        if Self.deviceIDs().contains(tracked.id) {
            trackedLostOutputAt = Date() // The user picked other speakers, or a removal is about to follow.
        } else {
            disconnected(tracked)
        }
    }

    private func devicesChanged() {
        guard let tracked, !Self.deviceIDs().contains(tracked.id) else { return }
        // Removed long after the user switched to other speakers: not worth a popup.
        if let lost = trackedLostOutputAt, Date().timeIntervalSince(lost) > 3 {
            self.tracked = nil
            trackedLostOutputAt = nil
            return
        }
        disconnected(tracked)
    }

    private func disconnected(_ device: Device) {
        tracked = nil
        trackedLostOutputAt = nil
        show(.disconnected, device)
    }

    private func show(_ kind: AudioDevicePopup.Kind, _ device: Device) {
        NSLog("DynamicMac: Bluetooth headphones %@", kind == .connected ? "connected" : "disconnected")
        guard Preferences.shared.airPods else { return }
        let symbol = symbols[device.name] ?? Self.symbol(productID: Self.productID(modelUID: device.modelUID), name: device.name)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            popup = AudioDevicePopup(kind: kind, name: device.name, symbol: symbol)
            if kind == .connected { refreshBattery(address: Self.bluetoothAddress(uid: device.uid)) }
        }
        // Buds often report their levels a moment after the audio route appears, so listen while shown.
        if kind == .connected { watchBattery(address: Self.bluetoothAddress(uid: device.uid)) } else { stopWatchingBattery() }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.stopWatchingBattery()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { self?.popup = nil }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.shownFor, execute: work)
    }

    // MARK: Battery

    private final class BatteryContext {
        weak var service: AudioDeviceService?
        let address: String?
        init(_ service: AudioDeviceService, _ address: String?) { self.service = service; self.address = address }
    }

    private var batteryContext: BatteryContext?

    private func watchBattery(address: String?) {
        stopWatchingBattery()
        let context = BatteryContext(self, address)
        batteryContext = context
        guard let source = IOPSNotificationCreateRunLoopSource({ raw in
            guard let raw else { return }
            let context = Unmanaged<BatteryContext>.fromOpaque(raw).takeUnretainedValue()
            context.service?.refreshBattery(address: context.address)
        }, Unmanaged.passUnretained(context).toOpaque())?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        batterySource = source
    }

    private func stopWatchingBattery() {
        if let batterySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), batterySource, .commonModes) }
        batterySource = nil
        batteryContext = nil // Only after the source is gone, as it points at the context.
    }

    private func refreshBattery(address: String?) {
        guard var popup, popup.kind == .connected,
              let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        let sources = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
        let (battery, productID) = Self.battery(from: sources, address: address, name: popup.name)
        if !battery.isEmpty { popup.battery = battery }
        if let productID {
            popup.symbol = Self.symbol(productID: productID, name: popup.name)
            symbols[popup.name] = popup.symbol
        }
        // Publishing redraws the island, and the power-source list changes with every percent of the Mac's own battery.
        if popup != self.popup { self.popup = popup }
    }

    /// The power sources that belong to the headphones, matched by Bluetooth address where macOS gives one, else by name.
    /// AirPods publish one source per bud and one for the case, told apart by "Part Identifier".
    static func battery(from sources: [[String: Any]], address: String?, name: String) -> (HeadphoneBattery, Int?) {
        var battery = HeadphoneBattery()
        var productID: Int?
        let wanted = address.map(normalized)
        for source in sources where source[kIOPSTypeKey] as? String != kIOPSInternalBatteryType {
            let ids = ["Accessory Identifier", "Group Identifier"].compactMap { source[$0] as? String }.map(normalized)
            let sourceName = source[kIOPSNameKey] as? String ?? ""
            let sameAddress = wanted.map { w in !w.isEmpty && ids.contains { $0.contains(w) } } ?? false
            let sameName = !name.isEmpty && (sourceName == name || sourceName.hasPrefix(name + " "))
            guard sameAddress || sameName, let current = source[kIOPSCurrentCapacityKey] as? Int else { continue }
            let maximum = source[kIOPSMaxCapacityKey] as? Int ?? 100
            // Any process can publish a power source, so clamp before multiplying: a huge value would overflow and trap.
            let level = (1..<1_000_000).contains(maximum) ? min(max(current, 0), maximum) * 100 / maximum : min(max(current, 0), 100)
            productID = productID ?? source[kIOPSProductIDKey] as? Int
            let part = (source["Part Identifier"] as? String ?? "").lowercased()
            let category = source["Accessory Category"] as? String ?? ""
            if part.hasPrefix("l") { battery.left = level }
            else if part.hasPrefix("r") { battery.right = level }
            else if part.hasPrefix("c") || category == "Audio Battery Case" { battery.case = level }
            else { battery.single = level }
        }
        return (battery, productID)
    }

    // MARK: Which headphones

    /// Apple's Bluetooth product IDs. Names are no help, since people rename their AirPods.
    static func symbol(productID: Int?, name: String) -> String {
        let byID: String? = switch productID {
        case 0x2002, 0x200F: "airpods"
        case 0x2013: "airpods.gen3"
        case 0x2019, 0x201B: available("airpods.gen4", else: "airpods.gen3")
        case 0x200E, 0x2014, 0x2024, 0x2027: "airpods.pro"
        case 0x200A, 0x201F: "airpods.max"
        case 0x2003, 0x200D: "beats.powerbeats"
        case 0x200B, 0x201D: "beats.powerbeatspro"
        case 0x2012: "beats.fitpro"
        case 0x2011, 0x2016: "beats.studiobuds"
        case 0x2005, 0x2010: "beats.earphones"
        case 0x2006, 0x2009, 0x200C, 0x2017, 0x2025: "beats.headphones"
        default: nil
        }
        if let byID { return byID }
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpods.max" }
        if lower.contains("airpods pro") { return "airpods.pro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") || lower.contains("powerbeats") { return "beats.headphones" }
        return "headphones"
    }

    private static func available(_ symbol: String, else fallback: String) -> String {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil ? fallback : symbol
    }

    /// Bluetooth devices' CoreAudio UIDs start with the address, as in "C0-B2-2F-68-0F-D4:output".
    static func bluetoothAddress(uid: String) -> String? {
        let head = uid.prefix(17)
        let hex = head.filter(\.isHexDigit)
        guard head.count == 17, hex.count == 12, head.allSatisfy({ $0.isHexDigit || $0 == "-" || $0 == ":" }) else { return nil }
        return String(hex).lowercased()
    }

    /// Bluetooth devices' model UID can carry the product and vendor IDs, as in "2014 4c". Apple's vendor ID is 0x4C.
    static func productID(modelUID: String) -> Int? {
        let parts = modelUID.split(separator: " ")
        guard parts.count == 2, parts[1].lowercased() == "4c" else { return nil }
        return Int(parts[0], radix: 16)
    }

    private static func normalized(_ s: String) -> String { s.lowercased().filter(\.isHexDigit) }

    // MARK: CoreAudio

    private struct Info { let device: Device; let isBluetooth: Bool }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutput() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }

    private static func deviceIDs() -> [AudioObjectID] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func device(_ id: AudioObjectID) -> Info? {
        guard id != kAudioObjectUnknown else { return nil }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var a = address(kAudioDevicePropertyTransportType)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &transport) == noErr else { return nil }
        let device = Device(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "",
                            name: string(id, kAudioObjectPropertyName) ?? "Headphones",
                            modelUID: string(id, kAudioDevicePropertyModelUID) ?? "")
        return Info(device: device, isBluetooth: transport == kAudioDeviceTransportTypeBluetooth
                                                 || transport == kAudioDeviceTransportTypeBluetoothLE)
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var a = address(selector)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
