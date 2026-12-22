import AppKit
import CoreAudio

/// What the sound comes out of, worked out from what CoreAudio says about the device.
struct SoundOutput: Equatable {
    var name = ""
    var transport: UInt32 = 0
    var modelUID = ""
    /// Built-in outputs only: 'ispk' for the speakers, 'hdpn' for the headphone jack.
    var source: UInt32?
    /// What a USB device says its output is.
    var terminal: UInt32?

    init(name: String = "", transport: UInt32 = 0, modelUID: String = "", source: UInt32? = nil, terminal: UInt32? = nil) {
        self.name = name
        self.transport = transport
        self.modelUID = modelUID
        self.source = source
        self.terminal = terminal
    }

    init(_ device: AudioObjectID) {
        name = EqualizerService.string(device, kAudioObjectPropertyName) ?? ""
        transport = EqualizerService.uint32(device, kAudioDevicePropertyTransportType) ?? 0
        modelUID = EqualizerService.string(device, kAudioDevicePropertyModelUID) ?? ""
        source = EqualizerService.uint32(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
        terminal = EqualizerService.uint32(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
            .flatMap { EqualizerService.uint32($0, kAudioStreamPropertyTerminalType) }
    }

    private var isBluetooth: Bool { transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE }

    /// Drivers use CoreAudio's own code or the USB standard's numbers for headphones, headsets and the like.
    private var saysHeadphones: Bool {
        guard let terminal else { return false }
        return terminal == kAudioStreamTerminalTypeHeadphones || terminal == 0x0302 || (0x0400...0x0405).contains(terminal)
    }

    /// Whether it goes on or in the ears. macOS doesn't tell Bluetooth speakers from Bluetooth headphones, so both count.
    var isHeadphones: Bool {
        isBluetooth || source == 0x6864_706E /* 'hdpn' */ || saysHeadphones || Self.symbol(named: name).map(Self.wearable) ?? false
    }

    /// The icon for it, or nil for ordinary speakers, which get the usual one with sound waves.
    var symbol: String? {
        if isBluetooth { return AudioDeviceService.symbol(productID: AudioDeviceService.productID(modelUID: modelUID), name: name) }
        if let named = Self.symbol(named: name) { return named }
        if isHeadphones { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeAirPlay: return "airplay.audio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeUSB: return "hifispeaker.fill"
        default: return nil
        }
    }

    /// From the words in the name. Product names come first, since they say more than "headphones" does.
    static func symbol(named name: String) -> String? {
        let name = name.lowercased()
        func has(_ words: String...) -> Bool { words.contains { name.contains($0) } }
        if has("airpods max") { return "airpods.max" }
        if has("airpods pro") { return "airpods.pro" }
        if has("airpods") { return "airpods" }
        if has("beats pill") { return "beats.pill" }
        if has("beats", "powerbeats") { return has("buds") ? "beats.studiobuds" : "beats.headphones" }
        if has("homepod mini") { return "homepodmini.fill" }
        if has("homepod") { return "homepod.fill" }
        if has("apple tv") { return "appletv.fill" }
        if has("earpods") { return "earpods" }
        if has("earbud", "earphone", "in-ear", "buds") { return "earbuds" }
        if has("headphone", "headset") { return "headphones" }
        if has("soundbar", "soundlink", "boombox", "speaker") && !has("macbook", "imac", "mac mini", "mac studio", "mac pro") { return "hifispeaker.fill" }
        return nil
    }

    private static func wearable(_ symbol: String) -> Bool {
        symbol == "headphones" || symbol == "earpods" || symbol == "earbuds" || symbol.hasPrefix("airpods") || (symbol.hasPrefix("beats") && symbol != "beats.pill")
    }
}
