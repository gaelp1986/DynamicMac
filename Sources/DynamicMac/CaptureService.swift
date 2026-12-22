import AppKit
import CoreAudio
import CoreMediaIO
import SwiftUI

/// What is listening or watching right now.
struct Capture: Equatable {
    var mic = false
    var camera = false
    /// The app using the microphone. macOS doesn't say which one uses the camera.
    var appName: String?
    var appIcon: NSImage?

    var isActive: Bool { mic || camera }
    var summary: String {
        let what = mic && camera ? "Microphone and camera in use" : mic ? "Microphone in use" : "Camera in use"
        return appName.map { mic ? (camera ? "Camera in use, microphone in use by \($0)" : "Microphone in use by \($0)") : what } ?? what
    }
}

/// Notices when an app uses the microphone or camera. CoreAudio and CoreMediaIO report each change, so nothing polls.
/// It only reads whether they are running: it never opens either one, so it needs no permission.
final class CaptureService: ObservableObject {
    @Published private(set) var current = Capture()
    /// True for a few seconds after something starts, when it is worth showing over other things.
    @Published private(set) var justStarted = false

    /// Everything private belongs to this queue, as both frameworks can take a while to answer.
    private let queue = DispatchQueue(label: "dynamicmac.capture", qos: .utility)
    private var enabled = false
    private var audioWatches: [Watch<AudioObjectID, AudioObjectPropertySelector>] = []
    private var cameraWatches: [Watch<CMIOObjectID, CMIOObjectPropertySelector>] = []
    private var checkScheduled = false
    private var calm: DispatchWorkItem?

    private struct Watch<ID: Hashable, Selector: Hashable>: Hashable { let id: ID, selector: Selector }

    /// One block for all, so it can be taken off again.
    private lazy var audioListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.checkSoon() }
    private lazy var cameraListener: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.checkSoon() }

    /// macOS services that listen all the time, for "Hey Siri" and for Sound Recognition. macOS doesn't show its own dot for them either.
    static let background: Set<String> = ["corespeechd", "heard"]

    func setEnabled(_ on: Bool) {
        queue.async { [self] in
            guard on != enabled else { return }
            enabled = on
            if on { check(retry: true) } else {
                audioWatches.forEach(unwatch)
                cameraWatches.forEach(unwatchCamera)
                audioWatches = []
                cameraWatches = []
                publish(Capture())
            }
        }
    }

    func showDemo() {
        justStarted = true
        current = Capture(mic: true, camera: true, appName: "FaceTime", appIcon: NSWorkspace.shared.icon(forFile: "/System/Applications/FaceTime.app"))
    }

    // MARK: Checking

    /// Starting a call brings many changes at once.
    private func checkSoon(after delay: TimeInterval = 0.2, retry: Bool = true) {
        guard enabled, !checkScheduled else { return }
        checkScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            checkScheduled = false
            if enabled { check(retry: retry) }
        }
    }

    private func check(retry: Bool) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let processes = EqualizerService.processes(), devices = Self.audioDevices().filter(Self.isMicrophone)
        follow(audio: [.init(id: system, selector: kAudioHardwarePropertyProcessObjectList), .init(id: system, selector: kAudioHardwarePropertyDevices)]
            + processes.map { .init(id: $0, selector: kAudioProcessPropertyIsRunningInput) }
            + devices.map { .init(id: $0, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) })
        let cameras = Self.cameras()
        follow(cameras: [.init(id: CMIOObjectID(kCMIOObjectSystemObject), selector: Self.cameraSelector(kCMIOHardwarePropertyDevices))]
            + cameras.map { .init(id: $0, selector: Self.cameraSelector(kCMIODevicePropertyDeviceIsRunningSomewhere)) })

        var result = Capture()
        result.camera = cameras.contains(where: Self.isRunning)
        // Our own equalizer counts as input to macOS, but it listens to apps and not to a microphone.
        let own = EqualizerService.ownProcess()
        let listening = processes.filter { $0 != own && EqualizerService.uint32($0, kAudioProcessPropertyIsRunningInput) == 1 }
            .filter { !Self.background.contains(Self.processName($0)) }
        if !listening.isEmpty {
            // Recording other apps' sound counts as input too, so a real microphone must also be on.
            result.mic = devices.contains { EqualizerService.uint32($0, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 }
            // The microphone may start a moment after the app asks for it.
            if !result.mic, retry { checkSoon(after: 1, retry: false) }
        }
        if result.mic {
            let apps = listening.compactMap(EqualizerService.runningApp).filter { $0.activationPolicy != .prohibited }
            // With several, naming one would be misleading.
            if Set(apps.map(\.processIdentifier)).count == 1, let app = apps.first {
                result.appName = app.localizedName
                result.appIcon = app.icon
            }
        }
        publish(result)
    }

    private func publish(_ value: Capture) {
        DispatchQueue.main.async { [self] in
            // Icons are new objects every time, so they are left out of the comparison.
            guard (value.mic, value.camera) != (current.mic, current.camera) || value.appName != current.appName else { return }
            let started = value.mic && !current.mic || value.camera && !current.camera
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                current = value
                if started { justStarted = true } else if !value.isActive { justStarted = false }
            }
            guard started else { return }
            calm?.cancel()
            let work = DispatchWorkItem { [weak self] in
                withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { self?.justStarted = false }
            }
            calm = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    // MARK: Following changes

    private func follow(audio wanted: [Watch<AudioObjectID, AudioObjectPropertySelector>]) {
        let old = Set(audioWatches), new = Set(wanted)
        old.subtracting(new).forEach(unwatch)
        for watch in new.subtracting(old) {
            var address = EqualizerService.address(watch.selector)
            AudioObjectAddPropertyListenerBlock(watch.id, &address, queue, audioListener)
        }
        audioWatches = Array(new)
    }

    private func follow(cameras wanted: [Watch<CMIOObjectID, CMIOObjectPropertySelector>]) {
        let old = Set(cameraWatches), new = Set(wanted)
        old.subtracting(new).forEach(unwatchCamera)
        for watch in new.subtracting(old) {
            var address = Self.cameraAddress(watch.selector)
            CMIOObjectAddPropertyListenerBlock(watch.id, &address, queue, cameraListener)
        }
        cameraWatches = Array(new)
    }

    private func unwatch(_ watch: Watch<AudioObjectID, AudioObjectPropertySelector>) {
        var address = EqualizerService.address(watch.selector)
        AudioObjectRemovePropertyListenerBlock(watch.id, &address, queue, audioListener)
    }

    private func unwatchCamera(_ watch: Watch<CMIOObjectID, CMIOObjectPropertySelector>) {
        var address = Self.cameraAddress(watch.selector)
        CMIOObjectRemovePropertyListenerBlock(watch.id, &address, queue, cameraListener)
    }

    // MARK: Microphones

    private static func audioDevices() -> [AudioObjectID] {
        EqualizerService.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
    }

    /// Leaves out devices made by software, such as our equalizer's.
    private static func isMicrophone(_ device: AudioObjectID) -> Bool {
        switch EqualizerService.uint32(device, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate, kAudioDeviceTransportTypeVirtual: false
        default: !EqualizerService.objects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
        }
    }

    private static func processName(_ process: AudioObjectID) -> String {
        guard let pid = EqualizerService.uint32(process, kAudioProcessPropertyPID) else { return "" }
        var name = [CChar](repeating: 0, count: 256)
        proc_name(pid_t(bitPattern: pid), &name, UInt32(name.count))
        return String(cString: name)
    }

    // MARK: Cameras

    private static func cameraSelector(_ value: Int) -> CMIOObjectPropertySelector { CMIOObjectPropertySelector(value) }

    private static func cameraAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector, mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func cameras() -> [CMIOObjectID] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = cameraAddress(cameraSelector(kCMIOHardwarePropertyDevices)), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func isRunning(_ camera: CMIOObjectID) -> Bool {
        var address = cameraAddress(cameraSelector(kCMIODevicePropertyDeviceIsRunningSomewhere)), value: UInt32 = 0, used: UInt32 = 0
        return CMIOObjectGetPropertyData(camera, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr && value != 0
    }
}
