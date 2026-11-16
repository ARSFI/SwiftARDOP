//
//  HALUnits.swift
//  ARDOPAudio
//
//  Capture and playback on separate AUHAL units, so input and output may be
//  different devices (a rig's codec, or two BlackHole cables).  Each runs at
//  its device's nominal rate with Float32 interleaved samples on the client
//  side.  Capture takes the first channel; playback writes the same sample
//  to every channel.
//
//  The render callbacks touch only preallocated memory and the lock-free
//  rings.  Context objects are retained for the lifetime of the unit.
//

import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw ARDOPAudioDevices.Error.coreAudio(status, operation) }
}

private func makeHALUnit() throws -> AudioUnit {
    var description = AudioComponentDescription(
        componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    guard let component = AudioComponentFindNext(nil, &description) else { throw ARDOPAudioDevices.Error.coreAudio(-1, "AudioComponentFindNext") }
    var unit: AudioUnit?
    try check(AudioComponentInstanceNew(component, &unit), "AudioComponentInstanceNew")
    guard let unit else { throw ARDOPAudioDevices.Error.coreAudio(-1, "AudioComponentInstanceNew") }
    return unit
}

private func interleavedFloatFormat(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
    AudioStreamBasicDescription(
        mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
}

// MARK: - Capture

/// AUHAL input from one device into a ring of mono Float samples at the device rate.
public final class ARDOPCaptureUnit: @unchecked Sendable {
    final class Context: @unchecked Sendable {
        var unit: AudioUnit?
        let channels: Int
        let maximumFrames: Int
        let interleaved: UnsafeMutablePointer<Float>
        let mono: UnsafeMutablePointer<Float>
        let bufferList: UnsafeMutableAudioBufferListPointer
        let ring: ARDOPAudioRingBuffer
        /// Peak |sample| since last read, as Float bits.
        let peak = Atomic<UInt32>(0)

        init(channels: Int, maximumFrames: Int, ring: ARDOPAudioRingBuffer) {
            self.channels = channels
            self.maximumFrames = maximumFrames
            self.ring = ring
            interleaved = .allocate(capacity: channels * maximumFrames)
            mono = .allocate(capacity: maximumFrames)
            bufferList = AudioBufferList.allocate(maximumBuffers: 1)
            bufferList[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(4 * channels * maximumFrames), mData: interleaved)
        }

        deinit {
            interleaved.deallocate()
            mono.deallocate()
            bufferList.unsafeMutablePointer.deallocate()
        }
    }

    public let device: ARDOPAudioDevice
    public let ring: ARDOPAudioRingBuffer
    private let context: Context
    private let unit: AudioUnit

    public var sampleRate: Double { device.nominalSampleRate }

    public init(device: ARDOPAudioDevice, ringSeconds: Double = 4) throws {
        guard device.hasInput, device.nominalSampleRate > 0 else { throw ARDOPAudioDevices.Error.notFound(device.uid) }
        self.device = device
        ring = ARDOPAudioRingBuffer(capacity: Int(device.nominalSampleRate * ringSeconds))
        unit = try makeHALUnit()
        var enable: UInt32 = 1, disable: UInt32 = 0
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enable, 4), "EnableIO input")
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disable, 4), "DisableIO output")
        var deviceID = device.id
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size)), "CurrentDevice (capture)")
        var format = interleavedFloatFormat(sampleRate: device.nominalSampleRate, channels: device.inputChannels)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "StreamFormat (capture)")
        var maximumFrames: UInt32 = 0
        var size = UInt32(4)
        if AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maximumFrames, &size) != noErr || maximumFrames == 0 {
            maximumFrames = 4_096
        }
        context = Context(channels: device.inputChannels, maximumFrames: Int(maximumFrames), ring: ring)
        context.unit = unit
        var callback = AURenderCallbackStruct(inputProc: captureCallback, inputProcRefCon: Unmanaged.passUnretained(context).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "SetInputCallback")
        try check(AudioUnitInitialize(unit), "AudioUnitInitialize (capture)")
    }

    deinit {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    public func start() throws {
        ring.discardAll()
        try check(AudioOutputUnitStart(unit), "AudioOutputUnitStart (capture)")
    }

    public func stop() {
        AudioOutputUnitStop(unit)
    }

    /// Peak absolute input since the previous call (0…1 full scale).
    public func takePeak() -> Float {
        Float(bitPattern: context.peak.exchange(0, ordering: .relaxed))
    }
}

private let captureCallback: AURenderCallback = { refCon, flags, timestamp, _, frames, _ in
    let context = Unmanaged<ARDOPCaptureUnit.Context>.fromOpaque(refCon).takeUnretainedValue()
    guard let unit = context.unit else { return noErr }
    let count = min(Int(frames), context.maximumFrames)
    context.bufferList[0].mDataByteSize = UInt32(4 * context.channels * count)
    let status = AudioUnitRender(unit, flags, timestamp, 1, UInt32(count), context.bufferList.unsafeMutablePointer)
    guard status == noErr else { return status }
    var peak = Float(bitPattern: context.peak.load(ordering: .relaxed))
    for frame in 0 ..< count {
        let sample = context.interleaved[frame * context.channels]
        context.mono[frame] = sample
        peak = max(peak, abs(sample))
    }
    context.peak.store(peak.bitPattern, ordering: .relaxed)
    context.ring.write(context.mono, count: count)
    return noErr
}

// MARK: - Playback

/// AUHAL output to one device from a ring of mono Float samples at the device rate.
public final class ARDOPPlaybackUnit: @unchecked Sendable {
    final class Context: @unchecked Sendable {
        let channels: Int
        let ring: ARDOPAudioRingBuffer
        let scratch: UnsafeMutablePointer<Float>
        let scratchCapacity: Int
        /// Frames delivered from the ring (excludes silence filled when it is empty).
        let framesPlayed = Atomic<Int>(0)

        init(channels: Int, ring: ARDOPAudioRingBuffer, scratchCapacity: Int) {
            self.channels = channels
            self.ring = ring
            self.scratchCapacity = scratchCapacity
            scratch = .allocate(capacity: scratchCapacity)
        }

        deinit { scratch.deallocate() }
    }

    public let device: ARDOPAudioDevice
    public let ring: ARDOPAudioRingBuffer
    private let context: Context
    private let unit: AudioUnit

    public var sampleRate: Double { device.nominalSampleRate }
    /// Frames the device has taken from the ring since start.
    public var framesPlayed: Int { context.framesPlayed.load(ordering: .acquiring) }

    public init(device: ARDOPAudioDevice, ringSeconds: Double = 30) throws {
        guard device.hasOutput, device.nominalSampleRate > 0 else { throw ARDOPAudioDevices.Error.notFound(device.uid) }
        self.device = device
        ring = ARDOPAudioRingBuffer(capacity: Int(device.nominalSampleRate * ringSeconds))
        unit = try makeHALUnit()
        var deviceID = device.id
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size)), "CurrentDevice (playback)")
        var format = interleavedFloatFormat(sampleRate: device.nominalSampleRate, channels: device.outputChannels)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "StreamFormat (playback)")
        context = Context(channels: device.outputChannels, ring: ring, scratchCapacity: 8_192)
        var callback = AURenderCallbackStruct(inputProc: playbackCallback, inputProcRefCon: Unmanaged.passUnretained(context).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "SetRenderCallback")
        try check(AudioUnitInitialize(unit), "AudioUnitInitialize (playback)")
    }

    deinit {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    public func start() throws {
        try check(AudioOutputUnitStart(unit), "AudioOutputUnitStart (playback)")
    }

    public func stop() {
        AudioOutputUnitStop(unit)
    }
}

private let playbackCallback: AURenderCallback = { refCon, _, _, _, frames, ioData in
    let context = Unmanaged<ARDOPPlaybackUnit.Context>.fromOpaque(refCon).takeUnretainedValue()
    guard let ioData else { return noErr }
    let buffers = UnsafeMutableAudioBufferListPointer(ioData)
    guard let output = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
    let count = min(Int(frames), context.scratchCapacity)
    let delivered = context.ring.read(into: context.scratch, count: count)
    if delivered > 0 { context.framesPlayed.add(delivered, ordering: .releasing) }
    for frame in 0 ..< Int(frames) {
        let sample = frame < delivered ? context.scratch[frame] : 0
        for channel in 0 ..< context.channels { output[frame * context.channels + channel] = sample }
    }
    return noErr
}
