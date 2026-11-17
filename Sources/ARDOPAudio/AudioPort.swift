//
//  AudioPort.swift
//  ARDOPAudio
//
//  What the modem needs from a sound device: 12 kHz mono capture and
//  playback in ARDOP's 16-bit range.  `ARDOPModemAudio` (CoreAudio) is the
//  production port; `ARDOPLoopbackChannel` joins ports in memory so tests
//  and host apps can run complete sessions between modems without hardware.
//

import Foundation
import Synchronization

public protocol ARDOPAudioPort: AnyObject, Sendable {
    /// ARDOP_Win drive level, 0…100 (logarithmic: attenuation = 50 − 0.5·level dB).
    var driveLevel: Int { get set }
    /// True from `play` until `playbackCompleted()` has reported completion.
    var isPlaying: Bool { get }
    func start() throws
    func stop()
    /// Everything captured since the last call, as 12 kHz samples.
    func readCaptured() -> [Int32]
    /// Queues one complete transmission at the current drive level.
    func play(_ samples: [Int32])
    /// True once, when the last transmission has finished playing.
    func playbackCompleted() -> Bool
    /// Peak capture level since the last call, 0…1 of full scale.
    func takeInputPeak() -> Float
}

extension ARDOPModemAudio: ARDOPAudioPort {}

/// A shared in-memory "frequency": every port hears what the other ports
/// transmit, summed, in real time at 12 kHz (a station does not hear
/// itself, as with separate radios).  Optional white noise is added at each
/// receiver.  Create one channel, then one `port()` per modem.
public final class ARDOPLoopbackChannel: Sendable {
    struct Transmission {
        let from: Int
        let start: Int
        let samples: [Int32]
        var end: Int { start + samples.count }
    }

    struct State {
        var transmissions: [Transmission] = []
        var nextPort = 0
        var noiseState: UInt64 = 0x9E37_79B9_7F4A_7C15
    }

    private let state = Mutex(State())
    private let origin = ContinuousClock.now
    /// Peak amplitude of white noise added at each receiver (0 = clean).
    public let noiseAmplitude: Int32

    public init(noiseAmplitude: Int32 = 0) {
        self.noiseAmplitude = noiseAmplitude
    }

    /// The channel's sample clock.
    var now: Int {
        let elapsed = origin.duration(to: .now)
        return Int(Double(elapsed.components.seconds) * 12_000 + Double(elapsed.components.attoseconds) * 12_000 / 1e18)
    }

    /// A new station on the channel.
    public func port() -> ARDOPLoopbackPort {
        let id = state.withLock { state in
            defer { state.nextPort += 1 }
            return state.nextPort
        }
        return ARDOPLoopbackPort(channel: self, id: id)
    }

    func transmit(_ samples: [Int32], from id: Int) -> Int {
        let start = now
        state.withLock { state in
            // Forget transmissions everyone has had time to hear.
            state.transmissions.removeAll { $0.end < start - 120_000 }
            state.transmissions.append(Transmission(from: id, start: start, samples: samples))
        }
        return start + samples.count
    }

    /// What port `id` hears over [from, to).
    func heard(by id: Int, from: Int, to: Int) -> [Int32] {
        guard to > from else { return [] }
        return state.withLock { state in
            var mix = [Int64](repeating: 0, count: to - from)
            for transmission in state.transmissions where transmission.from != id {
                let lower = max(from, transmission.start), upper = min(to, transmission.end)
                guard lower < upper else { continue }
                for index in lower ..< upper {
                    mix[index - from] += Int64(transmission.samples[index - transmission.start])
                }
            }
            if noiseAmplitude > 0 {
                let span = UInt64(2 * Int64(noiseAmplitude) + 1)
                for index in mix.indices {
                    state.noiseState = state.noiseState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    mix[index] += Int64((state.noiseState >> 33) % span) - Int64(noiseAmplitude)
                }
            }
            return mix.map { Int32(clamping: max(-32_768, min(32_767, $0))) }
        }
    }
}

/// One station's sound device on an `ARDOPLoopbackChannel`.
public final class ARDOPLoopbackPort: ARDOPAudioPort, @unchecked Sendable {
    private let channel: ARDOPLoopbackChannel
    private let id: Int
    private let lock = NSLock()
    private var _driveLevel = ARDOPAudio.defaultDriveLevel
    private var _isPlaying = false
    private var running = false
    private var readPosition = 0
    private var playbackEnd = 0
    private var peak: Int32 = 0

    init(channel: ARDOPLoopbackChannel, id: Int) {
        self.channel = channel
        self.id = id
    }

    public var driveLevel: Int {
        get { lock.withLock { _driveLevel } }
        set { lock.withLock { _driveLevel = max(0, min(100, newValue)) } }
    }

    public var isPlaying: Bool { lock.withLock { _isPlaying } }

    public func start() throws {
        let now = channel.now
        lock.withLock {
            running = true
            readPosition = now
        }
    }

    public func stop() {
        lock.withLock {
            running = false
            _isPlaying = false
        }
    }

    public func readCaptured() -> [Int32] {
        let now = channel.now
        let from: Int? = lock.withLock {
            guard running else { return nil }
            defer { readPosition = now }
            return readPosition
        }
        guard let from else { return [] }
        let samples = channel.heard(by: id, from: from, to: now)
        let blockPeak = samples.map { $0.magnitude }.max().map { Int32(clamping: $0) } ?? 0
        lock.withLock { peak = max(peak, blockPeak) }
        return samples
    }

    public func play(_ samples: [Int32]) {
        let gain = ARDOPAudio.driveGain(level: driveLevel)
        let scaled = samples.map { Int32(clamping: Int((Float($0) * gain).rounded())) }
        let end = channel.transmit(scaled, from: id)
        lock.withLock {
            playbackEnd = end
            _isPlaying = !scaled.isEmpty
        }
    }

    public func playbackCompleted() -> Bool {
        let now = channel.now
        return lock.withLock {
            guard _isPlaying, now >= playbackEnd else { return false }
            _isPlaying = false
            return true
        }
    }

    public func takeInputPeak() -> Float {
        lock.withLock {
            defer { peak = 0 }
            return Float(peak) / 32_768
        }
    }
}
