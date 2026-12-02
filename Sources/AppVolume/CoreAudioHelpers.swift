import AppKit
import CoreAudio
import Foundation

/// Thin wrappers around the Core Audio property API.
enum CA {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       initial: T) -> T? {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let err = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value)
        return err == noErr ? value : nil
    }

    static func getArray<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                            initial: T) -> [T] {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var items = [T](repeating: initial, count: Int(size) / MemoryLayout<T>.stride)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &items) == noErr else { return [] }
        return items
    }

    static func getString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var addr = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let err = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard err == noErr, let str = value?.takeRetainedValue() else { return nil }
        return str as String
    }

    /// Total channel count of a device in one direction.
    static func channelCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(forUID uid: String) -> AudioObjectID? {
        allDeviceIDs().first { getString($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    static func allDeviceIDs() -> [AudioObjectID] {
        getArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, initial: AudioObjectID(0))
    }

    static func defaultOutputDeviceUID() -> String? {
        guard let id = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                           initial: AudioObjectID(0)), id != kAudioObjectUnknown else { return nil }
        return getString(id, kAudioDevicePropertyDeviceUID)
    }
}

struct OutputDevice: Identifiable, Hashable {
    let uid: String
    let name: String
    var id: String { uid }

    static func all() -> [OutputDevice] {
        CA.allDeviceIDs().compactMap { id in
            guard CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput) > 0,
                  let uid = CA.getString(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(AppTap.aggregatePrefix),
                  let name = CA.getString(id, kAudioObjectPropertyName) else { return nil }
            return OutputDevice(uid: uid, name: name)
        }
    }
}

/// One Core Audio "process object": a process that has opened the audio HAL.
struct AudioProcess {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isPlaying: Bool

    static func all() -> [AudioProcess] {
        let ids = CA.getArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList,
                              initial: AudioObjectID(0))
        return ids.compactMap { id in
            guard let pid = CA.get(id, kAudioProcessPropertyPID, initial: pid_t(-1)), pid > 0 else { return nil }
            let playing = (CA.get(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) ?? 0) != 0
            return AudioProcess(objectID: id, pid: pid,
                                bundleID: CA.getString(id, kAudioProcessPropertyBundleID),
                                isPlaying: playing)
        }
    }
}

/// Maps helper processes (Chrome renderers, WebKit GPU process, ...) to the app the user sees.
enum Responsibility {
    private typealias Fn = @convention(c) (pid_t) -> pid_t
    private static let fn: Fn? = {
        guard let handle = dlopen(nil, RTLD_NOW),
              let sym = dlsym(handle, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: Fn.self)
    }()

    static func responsiblePID(for pid: pid_t) -> pid_t {
        guard let fn else { return pid }
        let r = fn(pid)
        return r > 0 ? r : pid
    }
}

/// Audio-capture (TCC) permission, via the private TCC framework.
enum AudioCapturePermission {
    enum State { case granted, denied, unknown }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    static func preflight() -> State {
        guard let handle, let sym = dlsym(handle, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: PreflightFn.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ done: @escaping (Bool) -> Void) {
        guard let handle, let sym = dlsym(handle, "TCCAccessRequest") else { done(true); return }
        unsafeBitCast(sym, to: RequestFn.self)(service, nil) { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
