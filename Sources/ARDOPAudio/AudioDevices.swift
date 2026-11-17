//
//  AudioDevices.swift
//  ARDOPAudio
//
//  CoreAudio device enumeration.  Devices are selected by UID, which is
//  stable across reboots and reconnection, unlike AudioDeviceIDs or names.
//

import CoreAudio
import Foundation

public struct ARDOPAudioDevice: Sendable, Hashable, Identifiable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let inputChannels: Int
    public let outputChannels: Int
    public let nominalSampleRate: Double

    public var hasInput: Bool { inputChannels > 0 }
    public var hasOutput: Bool { outputChannels > 0 }
}

public enum ARDOPAudioDevices {
    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case notFound(String)
        case coreAudio(OSStatus, String)

        public var description: String {
            switch self {
            case .notFound(let device): return "Audio device not found: \(device)"
            case .coreAudio(let status, let operation): return "\(operation) failed (OSStatus \(status))"
            }
        }
    }

    /// Every device the system currently reports.
    public static func all() -> [ARDOPAudioDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap(device(for:))
    }

    public static func device(uid: String) -> ARDOPAudioDevice? {
        all().first { $0.uid == uid }
    }

    /// Case-insensitive match on the device name, for hosts that configure by name.
    public static func device(named name: String) -> ARDOPAudioDevice? {
        all().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The system's current default input device.
    public static func defaultInput() -> ARDOPAudioDevice? { systemDefault(kAudioHardwarePropertyDefaultInputDevice) }

    /// The system's current default output device.
    public static func defaultOutput() -> ARDOPAudioDevice? { systemDefault(kAudioHardwarePropertyDefaultOutputDevice) }

    static func systemDefault(_ selector: AudioObjectPropertySelector) -> ARDOPAudioDevice? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return device(for: id)
    }

    static func device(for id: AudioDeviceID) -> ARDOPAudioDevice? {
        guard let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
              let name = stringProperty(id, kAudioObjectPropertyName) else { return nil }
        return ARDOPAudioDevice(
            id: id, uid: uid, name: name,
            inputChannels: channelCount(id, scope: kAudioObjectPropertyScopeInput),
            outputChannels: channelCount(id, scope: kAudioObjectPropertyScopeOutput),
            nominalSampleRate: nominalSampleRate(id))
    }

    static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func nominalSampleRate(_ id: AudioObjectID) -> Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr else { return 0 }
        return rate
    }
}
