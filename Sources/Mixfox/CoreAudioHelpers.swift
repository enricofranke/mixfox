import CoreAudio
import Foundation

let systemObject = AudioObjectID(kAudioObjectSystemObject)
let unknownObject = AudioObjectID(kAudioObjectUnknown)

/// Our private aggregate devices carry this UID prefix so we can keep them out of the device lists.
let mixfoxUIDPrefix = "mixfox-"

/// 'vmvc': the device volume the system volume keys move (kAudioHardwareServiceDeviceProperty_VirtualMainVolume).
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D_7663

let outputScope = kAudioObjectPropertyScopeOutput
let inputScope = kAudioObjectPropertyScopeInput

func addr(_ selector: AudioObjectPropertySelector,
          _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

struct AudioDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

struct AudioProcess {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isRunningOutput: Bool
}

enum CA {
    // MARK: Generic property access

    static func has(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var a = address
        return AudioObjectHasProperty(obj, &a)
    }

    static func settable(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var a = address
        guard AudioObjectHasProperty(obj, &a) else { return false }
        var flag: DarwinBoolean = false
        return AudioObjectIsPropertySettable(obj, &a, &flag) == noErr && flag.boolValue
    }

    static func get<T>(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var a = address
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let err = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0)
        }
        return err == noErr ? value : nil
    }

    @discardableResult
    static func set<T>(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = address
        var v = value
        return withUnsafePointer(to: &v) {
            AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
    }

    static func string(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var a = address
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let err = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0)
        }
        guard err == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func array<T>(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress, _ type: T.Type) -> [T] {
        var a = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let capacity = Int(size) / MemoryLayout<T>.stride
        guard capacity > 0 else { return [] }
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, buffer) == noErr else { return [] }
        let count = min(capacity, Int(size) / MemoryLayout<T>.stride)
        return Array(UnsafeBufferPointer(start: buffer, count: count))
    }

    // MARK: Devices

    static func channelCount(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var channels = 0
        for buffer in list { channels += Int(buffer.mNumberChannels) }
        return channels
    }

    static func deviceUID(_ device: AudioDeviceID) -> String? {
        string(device, addr(kAudioDevicePropertyDeviceUID))
    }

    static func deviceName(_ device: AudioDeviceID) -> String? {
        string(device, addr(kAudioObjectPropertyName))
    }

    static func sampleRate(_ device: AudioDeviceID) -> Double {
        get(device, addr(kAudioDevicePropertyNominalSampleRate), Float64(0)) ?? 0
    }

    /// Devices the user can pick as system input or output.
    static func devices(_ scope: AudioObjectPropertyScope) -> [AudioDevice] {
        array(systemObject, addr(kAudioHardwarePropertyDevices), AudioDeviceID.self).compactMap { id in
            guard channelCount(id, scope) > 0,
                  let uid = deviceUID(id), !uid.hasPrefix(mixfoxUIDPrefix) else { return nil }
            if (get(id, addr(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope), UInt32(1)) ?? 1) == 0 { return nil }
            if (get(id, addr(kAudioDevicePropertyIsHidden), UInt32(0)) ?? 0) != 0 { return nil }
            return AudioDevice(id: id, uid: uid, name: deviceName(id) ?? uid)
        }
    }

    static func defaultDevice(_ scope: AudioObjectPropertyScope) -> AudioDeviceID {
        let selector = scope == inputScope ? kAudioHardwarePropertyDefaultInputDevice
                                           : kAudioHardwarePropertyDefaultOutputDevice
        return get(systemObject, addr(selector), unknownObject) ?? unknownObject
    }

    static func setDefaultDevice(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) {
        if scope == inputScope {
            set(systemObject, addr(kAudioHardwarePropertyDefaultInputDevice), device)
        } else {
            set(systemObject, addr(kAudioHardwarePropertyDefaultOutputDevice), device)
            // Alerts and UI sounds follow, the same way the Sound settings pane does it.
            set(systemObject, addr(kAudioHardwarePropertyDefaultSystemOutputDevice), device)
        }
    }

    static func volume(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Float? {
        let a = addr(virtualMainVolume, scope)
        guard device != unknownObject, has(device, a) else { return nil }
        return get(device, a, Float32(0))
    }

    static func volumeSettable(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Bool {
        device != unknownObject && settable(device, addr(virtualMainVolume, scope))
    }

    static func setVolume(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope, _ value: Float) {
        set(device, addr(virtualMainVolume, scope), Float32(min(1, max(0, value))))
    }

    static func isMuted(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Bool {
        (get(device, addr(kAudioDevicePropertyMute, scope), UInt32(0)) ?? 0) != 0
    }

    static func setMuted(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope, _ muted: Bool) {
        set(device, addr(kAudioDevicePropertyMute, scope), UInt32(muted ? 1 : 0))
    }

    // MARK: Processes

    static func processes() -> [AudioProcess] {
        array(systemObject, addr(kAudioHardwarePropertyProcessObjectList), AudioObjectID.self).compactMap { obj in
            guard let pid = get(obj, addr(kAudioProcessPropertyPID), pid_t(-1)), pid > 0 else { return nil }
            let running = (get(obj, addr(kAudioProcessPropertyIsRunningOutput), UInt32(0)) ?? 0) != 0
            return AudioProcess(objectID: obj,
                                pid: pid,
                                bundleID: string(obj, addr(kAudioProcessPropertyBundleID)),
                                isRunningOutput: running)
        }
    }

    static func processObject(pid: pid_t) -> AudioObjectID? {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var object = unknownObject
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(systemObject, &a, UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object)
        return err == noErr && object != unknownObject ? object : nil
    }

    /// The devices a process currently plays to.
    static func outputDevices(ofProcess object: AudioObjectID) -> [AudioDeviceID] {
        array(object, addr(kAudioProcessPropertyDevices, outputScope), AudioDeviceID.self)
    }
}
