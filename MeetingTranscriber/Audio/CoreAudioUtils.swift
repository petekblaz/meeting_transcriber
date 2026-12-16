import AudioToolbox
import CoreAudio
import Foundation

enum CoreAudioError: LocalizedError {
    case status(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case let .status(what, code): "\(what) failed (OSStatus \(code))"
        }
    }
}

/// One process that has an audio client, as reported by Core Audio.
struct AudioProcess: Hashable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isRunningInput: Bool
    let isRunningOutput: Bool
}

/// One audio input device (microphone) reported by Core Audio.
struct AudioInputDevice: Identifiable, Hashable, Sendable {
    var id: String { uid }
    let deviceID: AudioDeviceID
    let uid: String
    let name: String
    let isDefault: Bool
}

enum AudioSystem {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, default value: T) -> T {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var result = value
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &result)
        return status == noErr ? result : value
    }

    static func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func readArray(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// All processes currently known to Core Audio (macOS 14+).
    static func processes() -> [AudioProcess] {
        readArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).map { id in
            AudioProcess(
                objectID: id,
                pid: read(id, kAudioProcessPropertyPID, default: pid_t(-1)),
                bundleID: readString(id, kAudioProcessPropertyBundleID) ?? "",
                isRunningInput: read(id, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) != 0,
                isRunningOutput: read(id, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0
            )
        }
    }

    static func ownProcessObject() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func defaultOutputDeviceUID() throws -> String {
        let device: AudioDeviceID = read(AudioObjectID(kAudioObjectSystemObject),
                                         kAudioHardwarePropertyDefaultSystemOutputDevice,
                                         default: AudioDeviceID(kAudioObjectUnknown))
        guard device != kAudioObjectUnknown, let uid = readString(device, kAudioDevicePropertyDeviceUID) else {
            throw CoreAudioError.status("Reading default output device", -1)
        }
        return uid
    }

    /// All visible audio input devices (microphones), sorted by name.
    static func inputDevices() -> [AudioInputDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let defaultID: AudioDeviceID = read(system, kAudioHardwarePropertyDefaultInputDevice,
                                            default: AudioDeviceID(kAudioObjectUnknown))
        return readArray(system, kAudioHardwarePropertyDevices).compactMap { id -> AudioInputDevice? in
            guard inputChannelCount(id) > 0 else { return nil }
            let hidden: UInt32 = read(id, kAudioDevicePropertyIsHidden, default: 0)
            guard hidden == 0 else { return nil }
            let transport: UInt32 = read(id, kAudioDevicePropertyTransportType, default: 0)
            guard transport != kAudioDeviceTransportTypeAggregate else { return nil }
            guard let uid = readString(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
            let name = readString(id, kAudioObjectPropertyName) ?? uid
            return AudioInputDevice(deviceID: id, uid: uid, name: name, isDefault: id == defaultID)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func inputDevice(uid: String) -> AudioInputDevice? {
        guard !uid.isEmpty else { return nil }
        return inputDevices().first { $0.uid == uid }
    }

    static func defaultInputDevice() -> AudioInputDevice? {
        inputDevices().first(where: \.isDefault)
    }

    private static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr { throw CoreAudioError.status(what, status) }
    }
}
