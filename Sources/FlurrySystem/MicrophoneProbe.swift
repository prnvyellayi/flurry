import CoreAudio
import Foundation

/// Whether the default audio input device is in use by any process.
public enum MicrophoneStatus: Equatable, Sendable {
    /// Some process is recording from the default input device: a call, most often. Dictation
    /// and voice memos look the same.
    case inUse
    case idle
    /// The Mac has no audio input device.
    case noInputDevice
    /// CoreAudio refused the question, with this error code.
    case failed(Int32)
}

/// Asks CoreAudio whether the default input device is running somewhere. This reads a property
/// of the device; it opens no audio stream, hears nothing and needs no permission.
public enum MicrophoneProbe {
    public static func read() -> MicrophoneStatus {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr else { return .failed(status) }
        guard device != kAudioObjectUnknown else { return .noInputDevice }

        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        guard status == noErr else { return .failed(status) }
        return running != 0 ? .inUse : .idle
    }
}

/// CoreAudio's per-process properties, by their four-character codes. They are spelled out because
/// the SDK the tests build with is older than the one that names them. A macOS without them answers
/// the question with an error, and then nobody is reported as recording.
enum AudioSelector {
    private static func code(_ text: String) -> AudioObjectPropertySelector {
        text.utf8.reduce(0) { ($0 << 8) | AudioObjectPropertySelector($1) }
    }
    /// `kAudioHardwarePropertyProcessObjectList`
    static let processList = code("prs#")
    /// `kAudioProcessPropertyIsRunningInput`
    static let isRunningInput = code("piri")
    /// `kAudioProcessPropertyBundleID`
    static let bundleID = code("pbid")
}

extension MicrophoneProbe {
    /// The bundle identifiers of the processes recording from any input device right now. Like
    /// `read`, this asks CoreAudio about state: it opens no stream, hears nothing and needs no permission.
    public static func recorders() -> Set<String> {
        var address = AudioObjectPropertyAddress(
            mSelector: AudioSelector.processList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes) == noErr else { return [] }
        var found: Set<String> = []
        for process in processes {
            var running: UInt32 = 0
            var one = UInt32(MemoryLayout<UInt32>.size)
            var isRunning = AudioObjectPropertyAddress(
                mSelector: AudioSelector.isRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(process, &isRunning, 0, nil, &one, &running) == noErr, running != 0 else { continue }
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundleID = AudioObjectPropertyAddress(
                mSelector: AudioSelector.bundleID,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(process, &bundleID, 0, nil, &bundleSize, &bundle) == noErr,
                  let name = bundle?.takeRetainedValue() as String?, !name.isEmpty else { continue }
            found.insert(name)
        }
        return found
    }
}

/// Tells its owner when an app starts or stops recording from a microphone, within a fraction of a
/// second: a dictation lasts a few seconds, too short for a slow poll.
///
/// Three things make it look, because no one of them is enough. CoreAudio says when a microphone
/// starts or stops being used at all (every input device is listened to), and when a process's own
/// recording state changes; while anything records it also looks four times a second; and twice a
/// second it looks regardless, which costs a few property reads (a recording as short as one second
/// was seen in use; twice a second catches it). The per-process notice alone was
/// tried first and missed every recording after an app's first. Main thread only.
public final class MicrophoneWatcher {
    public var onStart: ((String) -> Void)?
    public var onStop: ((String) -> Void)?
    /// What made the watcher notice each change: "device", "process", "fast" or "slow". For checking it.
    public var onNotice: ((String) -> Void)?

    private var current: Set<String> = []
    private var fast: Timer?
    private var slow: Timer?
    private var processes: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var devices: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    public init() {}

    /// Starts watching. Safe to call again: it then only catches up on devices and processes that came or went.
    public func refresh() {
        if systemListeners.isEmpty {
            for selector in [AudioSelector.processList, kAudioHardwarePropertyDevices] {
                var address = Self.address(selector)
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.follow() }
                if AudioObjectAddPropertyListenerBlock(Self.system, &address, DispatchQueue.main, block) == noErr {
                    systemListeners.append((address, block))
                }
            }
        }
        if slow == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.look("slow") }
            timer.tolerance = 0.1
            slow = timer
        }
        follow()
    }

    public func stop() {
        for (address, block) in systemListeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(Self.system, &address, DispatchQueue.main, block)
        }
        systemListeners = []
        var running = Self.address(AudioSelector.isRunningInput)
        for (process, block) in processes { AudioObjectRemovePropertyListenerBlock(process, &running, DispatchQueue.main, block) }
        processes = [:]
        var somewhere = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for (device, block) in devices { AudioObjectRemovePropertyListenerBlock(device, &somewhere, DispatchQueue.main, block) }
        devices = [:]
        fast?.invalidate()
        fast = nil
        slow?.invalidate()
        slow = nil
        for name in current.sorted() { onStop?(name) }
        current = []
    }

    /// Listens to every device that can record and every process CoreAudio knows, dropping those that have gone.
    private func follow() {
        var somewhere = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        let inputs = Set(Self.objects(kAudioHardwarePropertyDevices).filter { device in
            var streams = Self.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
            var size: UInt32 = 0
            return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr && size > 0
        })
        for (device, block) in devices where !inputs.contains(device) {
            AudioObjectRemovePropertyListenerBlock(device, &somewhere, DispatchQueue.main, block)
            devices[device] = nil
        }
        for device in inputs where devices[device] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.look("device") }
            if AudioObjectAddPropertyListenerBlock(device, &somewhere, DispatchQueue.main, block) == noErr { devices[device] = block }
        }
        var running = Self.address(AudioSelector.isRunningInput)
        let known = Set(Self.objects(AudioSelector.processList))
        for (process, block) in processes where !known.contains(process) {
            AudioObjectRemovePropertyListenerBlock(process, &running, DispatchQueue.main, block)
            processes[process] = nil
        }
        for process in known where processes[process] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.look("process") }
            if AudioObjectAddPropertyListenerBlock(process, &running, DispatchQueue.main, block) == noErr { processes[process] = block }
        }
        look("process")
    }

    private func look(_ why: String) {
        let now = MicrophoneProbe.recorders()
        if now != current { onNotice?(why) }
        for name in now.subtracting(current).sorted() { onStart?(name) }
        for name in current.subtracting(now).sorted() { onStop?(name) }
        current = now
        if now.isEmpty {
            fast?.invalidate()
            fast = nil
        } else if fast == nil {
            fast = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.look("fast") }
        }
    }
}
