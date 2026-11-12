//
//  FrameReceiver.swift
//  ARDOPCore
//
//  Streaming frame receiver: the acquisition and decode half of upstream
//  ARDOPprotocol.ProcessNewSamples (ARDOP 1.0.2.9, bc11cb3) plus the
//  DemodulateDecode12K routines it drives.  Audio arrives in blocks of any
//  size; the receiver runs the five-state chain
//
//      SearchingForLeader → AcquireSymbolSync → AcquireFrameSync
//      → AcquireFrameType → AcquireFrame
//
//  and reports what it finds as events.  Protocol decisions upstream takes
//  inside ProcessNewSamples (answering with BREAK, skipping a decode) belong
//  to the ARQ layer, which can call `abandonFrame()` after a
//  `frameTypeAcquired` event.
//
//  Decoders not yet ported (ConReq, ConAck, ID, Ping, PingAck, PSK, 16QAM)
//  are reported as `frameUnsupported`.  Memory ARQ tone averaging is not yet
//  applied.
//

import Foundation

public struct ARDOPFrameReceiver: Sendable {
    public struct Settings: Sendable, Equatable {
        public var leader = ARDOPLeaderSearch.Settings()
        /// `MCB.LeaderLength` in milliseconds; frame sync is abandoned after twice this.
        public var leaderLengthMs = 160
        public init() {}
    }

    public enum State: Sendable, Equatable {
        case searchingForLeader
        case acquireSymbolSync
        case acquireFrameSync
        case acquireFrameType
        case acquireFrame
    }

    public typealias Context = ARDOPFrameTypeDecoder.Context

    public enum Event: Sendable, Equatable {
        case leaderDetected(offsetHz: Double, signalToNoise: Int)
        /// A frame type was accepted; the body (if any) is still being received.
        case frameTypeAcquired(frameType: UInt8, leaderReceivedMs: Int)
        case frameTypeRejected
        case frameDecoded(frameType: UInt8, payload: [UInt8], quality: Int)
        case frameFailed(frameType: UInt8, quality: Int)
        case frameUnsupported(frameType: UInt8)
    }

    public var settings: Settings
    public private(set) var state: State = .searchingForLeader
    /// Current tuning-offset estimate, Hz.
    public var offsetHz: Double { leaderSearch.offsetHz }
    /// Raw samples held while searching; useful to confirm the buffer stays bounded.
    public var bufferedSampleCount: Int { received.count - readPointer }

    private var received: [Int32] = []
    private var readPointer = 0
    private var frontEnd = ARDOPReceiveFrontEnd()
    private var mixed: [Int32] = []
    private var mixedReadPointer = 30
    private var leaderSearch = ARDOPLeaderSearch()
    private var demodulator = ARDOPFSKDemodulator()
    private var frameType: UInt8 = 0
    private var frameTypeTones: [Int32] = []
    private var samplesToComplete = 0
    private var leaderReceivedMs = 1_000
    private var sampleClock = 0

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Feeds one block of raw 12 kHz samples and returns the resulting events.
    public mutating func process(_ samples: [Int32], context: Context = Context()) -> [Event] {
        received.append(contentsOf: samples)
        sampleClock += samples.count
        var events: [Event] = []

        if state == .searchingForLeader {
            while state == .searchingForLeader, readPointer + 1_200 <= received.count {
                if let detection = leaderSearch.search(received, pointer: &readPointer, now: now, settings: settings.leader) {
                    events.append(.leaderDetected(offsetHz: detection.offsetHz, signalToNoise: detection.signalToNoise))
                    beginAcquisition()
                    state = .acquireSymbolSync
                }
            }
            if state == .searchingForLeader {
                discardOldSamples()
                return events
            }
        }

        if state == .acquireSymbolSync {
            mixNewSamples()
            if mixed.count - mixedReadPointer > 720 {
                if ARDOPLeaderFraming.acquireSymbolFraming(mixed, pointer: &mixedReadPointer) {
                    state = .acquireFrameSync
                } else {
                    returnToLeaderSearch()
                    return events
                }
            }
        }

        if state == .acquireFrameSync {
            mixNewSamples()
            if let leaderMs = ARDOPLeaderFraming.acquireFrameSync(mixed, pointer: &mixedReadPointer) {
                leaderReceivedMs = leaderMs
                state = .acquireFrameType
            } else if mixedReadPointer > 24 * settings.leaderLengthMs {
                returnToLeaderSearch()
            }
        }

        if state == .acquireFrameType {
            mixNewSamples()
            guard let tones = ARDOPFSKDemodulator.frameTypeToneMagnitudes(mixed, pointer: mixedReadPointer) else { return events }
            mixedReadPointer += 2_400
            if let decision = ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: tones, context: context) {
                if decision.refreshesTuning { leaderSearch.noteGoodFrameTypeDecode(at: now) }
                frameType = decision.frameType
                frameTypeTones = tones
                samplesToComplete = ARDOPFrameCatalog.samplesToComplete(for: decision.frameType) ?? 0
                state = .acquireFrame
                events.append(.frameTypeAcquired(frameType: frameType, leaderReceivedMs: leaderReceivedMs))
            } else {
                events.append(.frameTypeRejected)
                returnToLeaderSearch()
                return events
            }
        }

        if state == .acquireFrame {
            mixNewSamples()
            if mixed.count - mixedReadPointer >= samplesToComplete + 240 {
                events.append(decodeCurrentFrame(context: context))
                returnToLeaderSearch()
            }
        }
        return events
    }

    /// Drops the frame being received and resumes the leader search.  The
    /// ARQ layer uses this where upstream skips decoding.
    public mutating func abandonFrame() {
        guard state != .searchingForLeader else { return }
        returnToLeaderSearch()
    }

    /// Forgets all buffered audio and state, as on LISTEN or a mode change.
    public mutating func reset() {
        received.removeAll()
        readPointer = 0
        returnToLeaderSearch()
    }

    // MARK: - Buffer management

    private var now: TimeInterval { Double(sampleClock) / Double(ARDOPCore.modemSampleRate) }

    /// Upstream `InitializeMixedSamples`.
    private mutating func beginAcquisition() {
        frontEnd.beginAcquisition()
        mixed.removeAll(keepingCapacity: true)
        mixedReadPointer = 30 // accommodates the filter delay
    }

    /// Upstream `MixNCOFilter`: consumes every unread raw sample.
    private mutating func mixNewSamples() {
        guard !received.isEmpty else { return }
        guard readPointer >= 0, readPointer < received.count else {
            received.removeAll(keepingCapacity: true)
            readPointer = 0
            return
        }
        mixed.append(contentsOf: frontEnd.process(received[readPointer...], offsetHz: leaderSearch.offsetHz))
        received.removeAll(keepingCapacity: true)
        readPointer = 0
    }

    /// Upstream `DiscardOldSamples`.
    private mutating func discardOldSamples() {
        if readPointer >= received.count {
            received.removeAll(keepingCapacity: true)
        } else if readPointer > 0 {
            received.removeFirst(readPointer)
        }
        readPointer = 0
    }

    /// Upstream `ClearAllMixedSamples` + `DiscardOldSamples` + state reset.
    private mutating func returnToLeaderSearch() {
        mixed.removeAll(keepingCapacity: true)
        frontEnd.beginAcquisition()
        discardOldSamples()
        state = .searchingForLeader
    }

    // MARK: - Decoding (upstream DecodeFrame, 4FSK paths)

    private mutating func decodeCurrentFrame(context: Context) -> Event {
        if frameType <= 0x1F || frameType >= 0xE0 {
            // DataACK / DataNAK carry quality in their low five bits.
            return .frameDecoded(frameType: frameType, payload: [], quality: 38 + 2 * Int(frameType & 0x1F))
        }
        if ARDOPFrameCatalog.isShortControlFrame(frameType) {
            return .frameDecoded(frameType: frameType, payload: [], quality: ARDOP4FSKQuality.measure(frameTypeTones) ?? 0)
        }
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.isDataFrame,
              descriptor.modulation == .fsk4, descriptor.carrierCount == 1,
              let byteCount = ARDOPFSKFrameDemodulator.encodedByteCount(for: descriptor) else {
            return .frameUnsupported(frameType: frameType)
        }

        let output: ARDOPFSKDemodulator.Output?
        if descriptor.baud == 600 {
            // Deviation: refine symbol timing before the 600 baud tracker starts (see FSKDemodulator).
            let pointer = mixedReadPointer + ARDOPFSKDemodulator.refine600BaudTiming(mixed, pointer: mixedReadPointer)
            output = demodulator.demodulateOneCarrier600Baud(mixed, pointer: pointer, baud: 600, centreFrequency: 1_500, symbolCount: byteCount * 4)
        } else {
            output = demodulator.demodulateOneCarrier(mixed, pointer: mixedReadPointer, baud: descriptor.baud, centreFrequency: 1_500, symbolCount: byteCount * 4)
        }
        guard let output else { return .frameFailed(frameType: frameType, quality: 0) }
        let quality = ARDOP4FSKQuality.measure(output.toneMagnitudes) ?? 0
        let sessionIdentifier = context.sessionMode.sessionIdentifier
        let encoded = [frameType, frameType ^ sessionIdentifier] + output.data
        if let decoded = try? ARDOPFrameDecoder.decode(encoded, sessionIdentifier: sessionIdentifier) {
            return .frameDecoded(frameType: frameType, payload: decoded.payload, quality: quality)
        }
        return .frameFailed(frameType: frameType, quality: quality)
    }
}
