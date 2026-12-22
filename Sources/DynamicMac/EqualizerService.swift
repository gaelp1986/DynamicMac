import AppKit
import CoreAudio
import EQCore

/// Which app a sound belongs to, and its settings.
enum Equalizer {
    static let bands = ["Bass", "Low mids", "Mids", "Highs", "Air"]
    static let range = -12.0...12.0
    static let flat = [Double](repeating: 0, count: bands.count)
    /// The settings of every app without its own.
    static let everythingElse = ""

    /// Bass, low mids, mids, highs, air. Boosts stay moderate, so loud songs rarely reach the limiter.
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", flat),
        ("Bass Boost", [7, 3, 0, 0, 1]),
        ("Bass Cut", [-7, -3, 0, 0, 0]),
        ("Vocal", [-3, -1, 3, 4, 1]),
        ("Podcast", [-6, -2, 3, 3, -2]),
        ("Bright", [0, -1, 0, 3, 6]),
        ("Warm", [3, 2, 0, -2, -3]),
        ("Loudness", [6, 1, -1, 2, 5]),
        ("Night", [-8, -3, 2, 0, -3]),
    ]

    /// Nil when the sliders match none of them.
    static func preset(for gains: [Double]) -> String? {
        presets.first { zip($0.gains, gains).allSatisfy { abs($0 - $1) < 0.05 } }?.name
    }

    static func isFlat(_ gains: [Double]) -> Bool { gains.allSatisfy { abs($0) < 0.05 } }

    /// Saved settings may have been edited by hand, so only sensible ones are kept.
    static func sanitized(_ raw: [String: Any]?) -> [String: [Double]] {
        var result: [String: [Double]] = [:]
        for (app, value) in (raw ?? [:]).prefix(100) {
            guard let gains = value as? [Double], gains.count == bands.count, gains.allSatisfy(\.isFinite) else { continue }
            result[app] = gains.map { min(max($0, range.lowerBound), range.upperBound) }
        }
        return result
    }
}

/// Equalizes apps' sound with CoreAudio process taps: the app is muted, and its sound is played here instead, filtered.
///
/// Nothing exists while the equalizer is off, every setting is flat, or no tuned app is playing. There is no polling:
/// CoreAudio says when an app starts or stops. The sound is never stored and never leaves the audio thread.
///
/// Without the System Audio Recording permission macOS hands over silence, and muting the app then would leave the user
/// with no sound at all. So the first tap only listens, and an app is muted only once real sound has come through.
final class EqualizerService: ObservableObject {
    static let shared = EqualizerService()

    enum Status: Equatable {
        case off
        /// On, but nothing tuned is playing.
        case idle
        /// Waiting to hear sound, which needs the permission.
        case listening
        case working
        case failed
        /// macOS before 14.2 has no process taps.
        case unsupported
    }

    /// For the settings window. Main thread.
    @Published private(set) var status: Status = .off

    /// Whether sound goes to headphones right now: anything Bluetooth, or plugged into the headphone jack.
    static func isUsingHeadphones() -> Bool { defaultOutput().map(isHeadphones) ?? false }

    /// Everything below belongs to this queue: CoreAudio calls can block for a while.
    private let queue = DispatchQueue(label: "dynamicmac.equalizer", qos: .userInitiated)
    private var enabled = false
    private var speakerGains: [String: [Double]] = [:]
    /// Nil when headphones share the speakers' settings.
    private var headphoneGains: [String: [Double]]?
    private var engines: [String: EqualizerEngine] = [:]
    private var watched: Set<AudioObjectID> = []
    private var watchingSystem = false
    private var syncScheduled = false
    private var probe: DispatchSourceTimer?
    /// Set once any tap has delivered sound, which proves the permission is there.
    private var permitted = false
    /// A setup that failed is not tried again until something about it changes.
    private var failed: [String: EqualizerEngine.Setup] = [:]
    private var apps: [AudioObjectID: String] = [:]

    func update(enabled: Bool, gains: [String: [Double]], headphones: [String: [Double]]?) {
        queue.async { [self] in
            if enabled != self.enabled { failed = [:] }
            self.enabled = enabled
            speakerGains = gains
            headphoneGains = headphones
            sync()
        }
    }

    // MARK: Following CoreAudio

    private func watch(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        var address = Self.address(selector, scope: scope)
        AudioObjectAddPropertyListenerBlock(id, &address, queue) { [weak self] _, _ in self?.syncSoon() }
    }

    /// Starting a song brings several changes at once.
    private func syncSoon() {
        guard enabled, !syncScheduled else { return }
        syncScheduled = true
        queue.asyncAfter(deadline: .now() + 0.1) { [self] in
            syncScheduled = false
            sync()
        }
    }

    private func sync() {
        guard #available(macOS 14.2, *) else { return publish(enabled ? .unsupported : .off) }
        // Checked for both outputs, since plugging in headphones must still be noticed.
        let anyTuned = [speakerGains, headphoneGains ?? [:]].contains { $0.values.contains { !Equalizer.isFlat($0) } }
        guard enabled, anyTuned else {
            engines = [:]
            failed = [:]
            stopProbe()
            return publish(enabled ? .idle : .off)
        }
        if !watchingSystem {
            watchingSystem = true
            watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        }

        let processes = Self.processes()
        watched.formIntersection(processes)
        apps = apps.filter { processes.contains($0.key) }
        for id in processes where watched.insert(id).inserted { watch(id, kAudioProcessPropertyIsRunningOutput) }
        let own = Self.ownProcess()
        var byApp: [String: [AudioObjectID]] = [:]
        for id in processes where id != own {
            if apps[id] == nil { apps[id] = Self.app(of: id) }
            byApp[apps[id] ?? "", default: []].append(id)
        }
        let device = Self.defaultOutput()
        guard let device, let uid = Self.string(device, kAudioDevicePropertyDeviceUID) else {
            engines = [:]
            return publish(.idle)
        }
        if watched.insert(device).inserted {
            watch(device, kAudioDevicePropertyNominalSampleRate)
            // Some Macs switch between speakers and jack inside one device.
            watch(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
        }
        let gains = headphoneGains.flatMap { Self.isHeadphones(device) ? $0 : nil } ?? speakerGains
        let tuned = gains.filter { !Equalizer.isFlat($0.value) }
        let rate = Self.double(device, kAudioDevicePropertyNominalSampleRate) ?? 0
        func isPlaying(_ ids: [AudioObjectID]) -> Bool { ids.contains { Self.uint32($0, kAudioProcessPropertyIsRunningOutput) == 1 } }

        // An app with its own entry, even a flat one, is left out of "everything else".
        let separate = byApp.filter { !$0.key.isEmpty && gains[$0.key] != nil }.flatMap(\.value)
        var wanted: [String: EqualizerEngine.Setup] = [:]
        for app in tuned.keys {
            let everything = app == Equalizer.everythingElse
            let ids = everything ? processes.filter { $0 != own && !separate.contains($0) } : byApp[app] ?? []
            guard isPlaying(ids) else { continue }
            let tapped = everything ? separate + (own.map { [$0] } ?? []) : ids
            // Our own sound must never be tapped, or it would feed back.
            if everything, own == nil { continue }
            wanted[app] = .init(processes: tapped.sorted(), isExclusion: everything, deviceUID: uid, sampleRate: rate, plays: permitted)
        }
        engines = engines.filter { wanted[$0.key] == $0.value.setup }
        failed = failed.filter { wanted[$0.key] == $0.value }
        for (app, setup) in wanted where failed[app] == nil {
            if engines[app] == nil {
                engines[app] = EqualizerEngine(setup)
                if engines[app] == nil { failed[app] = setup }
            }
            engines[app]?.set(tuned[app] ?? Equalizer.flat)
        }
        if permitted || engines.isEmpty { stopProbe() } else { startProbe() }
        publish(!failed.isEmpty ? .failed : engines.isEmpty ? .idle : permitted ? .working : .listening)
    }

    /// Only until the first sound: checks whether the listening tap heard anything.
    private func startProbe() {
        guard probe == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.3, repeating: 0.5, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, self.engines.values.contains(where: \.heard) else { return }
            NSLog("DynamicMac: equalizer hears sound")
            self.permitted = true
            self.sync() // Builds the engines again, this time playing.
        }
        timer.resume()
        probe = timer
    }

    private func stopProbe() {
        probe?.cancel()
        probe = nil
    }

    private func publish(_ value: Status) {
        DispatchQueue.main.async { if self.status != value { self.status = value } }
    }

    // MARK: Apps

    /// Apps that can play sound now, for the settings window: bundle ID and name.
    static func audibleApps() -> [(id: String, name: String)] {
        let own = Bundle.main.bundleIdentifier
        var names: [String: String] = [:]
        for id in processes() {
            guard let bundle = app(of: id), bundle != own, names[bundle] == nil,
                  let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first,
                  running.activationPolicy == .regular else { continue }
            names[bundle] = running.localizedName ?? bundle
        }
        return names.map { (id: $0.key, name: $0.value) }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// Browsers and web-based apps play from helper processes, so ask macOS which app is behind this one.
    private static func app(of process: AudioObjectID) -> String? {
        guard let raw = uint32(process, kAudioProcessPropertyPID) else { return nil }
        let pid = pid_t(bitPattern: raw)
        let owner = responsiblePID.map { $0(pid) } ?? pid
        return NSRunningApplication(processIdentifier: owner > 0 ? owner : pid)?.bundleIdentifier
            ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    // MARK: CoreAudio

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func processes() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var a = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func ownProcess() -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(), id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    /// macOS doesn't tell Bluetooth speakers from Bluetooth headphones, so both count.
    private static func isHeadphones(_ device: AudioObjectID) -> Bool {
        switch uint32(device, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: true
        default: uint32(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) == 0x6864_706E // 'hdpn'
        }
    }

    static func defaultOutput() -> AudioObjectID? {
        uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice).flatMap { $0 == 0 ? nil : $0 }
    }

    static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = address(selector, scope: scope), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func double(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var a = address(selector), value = 0.0, size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

/// One tap and the private device that plays its filtered sound. Freeing it gives the app its own sound back,
/// and macOS does the same if DynamicMac quits or crashes.
private final class EqualizerEngine {
    struct Setup: Equatable {
        /// The processes to tap, or with `isExclusion` the ones to leave alone.
        let processes: [AudioObjectID]
        let isExclusion: Bool
        let deviceUID: String
        let sampleRate: Double
        /// False only listens: the app keeps playing by itself.
        let plays: Bool
    }

    let setup: Setup
    private let eq: OpaquePointer
    private var tap = AudioObjectID(0)
    private var device = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private var rate = 48_000.0

    var heard: Bool { eq_heard(eq) }

    func set(_ gains: [Double]) { eq_set(eq, rate, gains) }

    init?(_ setup: Setup) {
        guard #available(macOS 14.2, *), let eq = eq_create() else { return nil }
        self.setup = setup
        self.eq = eq
        eq_set_audible(eq, setup.plays)

        let description = setup.isExclusion ? CATapDescription(stereoGlobalTapButExcludeProcesses: setup.processes)
                                            : CATapDescription(stereoMixdownOfProcesses: setup.processes)
        description.name = "DynamicMac equalizer"
        description.isPrivate = true
        description.muteBehavior = setup.plays ? .mutedWhenTapped : .unmuted
        guard check(AudioHardwareCreateProcessTap(description, &tap), "tap") else { return nil }
        let parts: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DynamicMac equalizer",
            kAudioAggregateDeviceUIDKey: "local.dynamicmac.eq." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: setup.deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: setup.deviceUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        guard check(AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device), "device") else { return nil }
        rate = EqualizerService.double(device, kAudioDevicePropertyNominalSampleRate) ?? setup.sampleRate
        guard check(AudioDeviceCreateIOProcID(device, eq_ioproc, UnsafeMutableRawPointer(eq), &proc), "callback"), let proc else { return nil }
        // Not fatal by itself, but going on could switch on a headset's microphone.
        guard check(eq_use_last_input_only(device, proc), "inputs"), check(AudioDeviceStart(device, proc), "start") else { return nil }
    }

    /// Also runs when init fails part way.
    deinit {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc) // Waits for a running callback, so `eq` can be freed below.
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tap) }
        eq_destroy(eq)
    }

    private func check(_ status: OSStatus, _ step: String) -> Bool {
        if status != noErr { NSLog("DynamicMac: equalizer %@ failed (%d)", step, status) }
        return status == noErr
    }
}
