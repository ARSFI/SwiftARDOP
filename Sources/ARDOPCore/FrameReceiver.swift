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
        /// A data frame, DataACK/NAK (empty payload, quality from the type) or
        /// short control frame (empty payload).
        case frameDecoded(frameType: UInt8, payload: [UInt8], quality: Int)
        case frameFailed(frameType: UInt8, quality: Int)
        case frameUnsupported(frameType: UInt8)
        /// ConReq (0x31…0x38).  Whether to answer is the ARQ layer's decision.
        case connectRequest(bandwidth: ARDOPConnectBandwidth, caller: String, target: String, quality: Int, signalToNoise: Int)
        /// Ping (0x3E).  Upstream only decodes it in DISC with LISTEN on; the ARQ layer applies that.
        case ping(caller: String, target: String, quality: Int, signalToNoise: Int)
        /// ID frame (0x30).  The grid square is as sent, trimmed, not re-cased.
        case identification(callsign: String, gridSquare: String, quality: Int)
        /// ConAck (0x39…0x3C) with the leader length the other station measured.
        case connectAcknowledgement(frameType: UInt8, receivedLeaderMs: Int, quality: Int)
        /// PingAck (0x3D) with the S:N and quality the other station measured.
        case pingAcknowledgement(signalToNoise: Int, quality: Int)
    }

    public var settings: Settings
    public private(set) var state: State = .searchingForLeader
    /// Current tuning-offset estimate, Hz.
    public var offsetHz: Double { leaderSearch.offsetHz }
    /// Raw samples held while searching; useful to confirm the buffer stays bounded.
    public var bufferedSampleCount: Int { received.count - readPointer }
    /// Which blocks of the current 600 baud frame type have already passed (bits 0x80, 0x40, 0x20).
    var sixHundredBaudPassedBlocks: UInt8 { memory.fsk600.passedMask }
    /// Which carriers of the current PSK/QAM frame type have already passed (bit 0x80 = first carrier).
    var passedCarriers: UInt8 { max(memory.psk.passedMask, memory.qam.passedMask) }

    private var received: [Int32] = []
    private var readPointer = 0
    private var frontEnd = ARDOPReceiveFrontEnd()
    private var mixed: [Int32] = []
    private var mixedReadPointer = 30
    private var leaderSearch = ARDOPLeaderSearch()
    private var demodulator = ARDOPFSKDemodulator()
    private var memory = ARDOPDataFrameMemory()
    private var frameType: UInt8 = 0
    private var frameTypeTones: [Int32] = []
    private var phaseConstellation: ARDOPConstellation?

    /// The symbols behind the last completed frame's quality figure, for
    /// the monitor's constellation plot (upstream `Update4FSKConstellation`
    /// and `UpdatePhaseConstellation`).  Set with each decoded or failed frame.
    public private(set) var lastConstellation: ARDOPConstellation?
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
                demodulator.lastToneMagnitudes = []
                phaseConstellation = nil
                events.append(decodeCurrentFrame(context: context))
                if let phaseConstellation {
                    lastConstellation = phaseConstellation
                } else if !demodulator.lastToneMagnitudes.isEmpty {
                    lastConstellation = .fsk4(toneMagnitudes: demodulator.lastToneMagnitudes)
                } else if ARDOPFrameCatalog.isShortControlFrame(frameType), !frameTypeTones.isEmpty {
                    // ACK/NAK and short control frames: the frame-type symbols (upstream Acquire4FSKFrameType).
                    lastConstellation = .fsk4(toneMagnitudes: frameTypeTones)
                } else {
                    // Demodulation failed before producing symbols; upstream draws nothing.
                    lastConstellation = nil
                }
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
    /// The next leader search covers the whole tuning range.
    public mutating func reset() {
        received.removeAll()
        readPointer = 0
        leaderSearch.forgetGoodFrameTypeDecode()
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
        let pointer = mixedReadPointer
        if frameType <= 0x1F || frameType >= 0xE0 {
            // DataACK / DataNAK carry quality in their low five bits.
            return .frameDecoded(frameType: frameType, payload: [], quality: 38 + 2 * Int(frameType & 0x1F))
        }
        if ARDOPFrameCatalog.isShortControlFrame(frameType) {
            return .frameDecoded(frameType: frameType, payload: [], quality: ARDOP4FSKQuality.measure(frameTypeTones) ?? 0)
        }
        switch frameType {
        case 0x31 ... 0x38:
            let (frame, quality) = ARDOPControlFrameDecoder.callsignFrame(mixed, pointer: pointer, demodulator: &demodulator, measureSignalToNoise: true)
            guard let frame, let bandwidth = ARDOPConnectBandwidth(frameType: frameType) else { return .frameFailed(frameType: frameType, quality: quality) }
            return .connectRequest(bandwidth: bandwidth, caller: frame.first, target: frame.second, quality: quality, signalToNoise: frame.signalToNoise ?? 0)
        case 0x3E:
            let (frame, quality) = ARDOPControlFrameDecoder.callsignFrame(mixed, pointer: pointer, demodulator: &demodulator, measureSignalToNoise: true)
            guard let frame else { return .frameFailed(frameType: frameType, quality: quality) }
            return .ping(caller: frame.first, target: frame.second, quality: quality, signalToNoise: frame.signalToNoise ?? 0)
        case 0x30:
            let (frame, quality) = ARDOPControlFrameDecoder.callsignFrame(mixed, pointer: pointer, demodulator: &demodulator, measureSignalToNoise: false)
            guard let frame else { return .frameFailed(frameType: frameType, quality: quality) }
            // The second field is a grid square, not a callsign.
            return .identification(callsign: frame.first, gridSquare: Self.gridSquare(from: mixed, pointer: pointer) ?? "", quality: quality)
        case 0x39 ... 0x3C:
            let (timing, quality) = ARDOPControlFrameDecoder.connectAcknowledgement(mixed, pointer: pointer, demodulator: &demodulator)
            guard let timing else { return .frameFailed(frameType: frameType, quality: quality) }
            // Upstream clears the last data frame type here, so the next data frame starts fresh.
            memory.forgetLastFrameType()
            return .connectAcknowledgement(frameType: frameType, receivedLeaderMs: timing, quality: quality)
        case 0x3D:
            let (report, quality) = ARDOPControlFrameDecoder.pingAcknowledgement(mixed, pointer: pointer, demodulator: &demodulator)
            guard let report else { return .frameFailed(frameType: frameType, quality: quality) }
            return .pingAcknowledgement(signalToNoise: report.signalToNoise, quality: report.quality)
        default:
            break
        }

        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.isDataFrame else {
            return .frameUnsupported(frameType: frameType)
        }
        let sessionIdentifier = context.sessionMode.sessionIdentifier

        if descriptor.modulation != .fsk4 {
            // Upstream DemodPSK / Demod16QAM then DecodePSKData / Decode16QAMData.
            let symbolCount = ARDOPPSKDemodulator.symbolsPerCarrier(descriptor)
            var carriers: [ARDOPPSKDemodulator.CarrierOutput] = []
            for frequency in ARDOPPSKDemodulator.carrierFrequencies(carrierCount: descriptor.carrierCount) {
                guard let carrier = ARDOPPSKDemodulator.demodulateCarrier(mixed, pointer: pointer, carrierFrequency: frequency, symbolCount: symbolCount, modulation: descriptor.modulation) else {
                    return .frameFailed(frameType: frameType, quality: 0)
                }
                carriers.append(carrier)
            }
            let quality = ARDOPPSKQuality.measure(phases: carriers.flatMap(\.phases), magnitudes: carriers.flatMap(\.magnitudes), modulation: descriptor.modulation)
            phaseConstellation = .phase(phases: carriers.flatMap(\.phases), magnitudes: carriers.flatMap(\.magnitudes), modulation: descriptor.modulation)
            if let payload = memory.decodePSK(frameType: frameType, descriptor: descriptor, carriers: carriers) {
                return .frameDecoded(frameType: frameType, payload: payload, quality: quality)
            }
            return .frameFailed(frameType: frameType, quality: quality)
        }

        guard descriptor.carrierCount == 1, let byteCount = ARDOPFSKFrameDemodulator.encodedByteCount(for: descriptor) else {
            return .frameUnsupported(frameType: frameType)
        }

        if descriptor.baud == 600 {
            // Deviation: refine symbol timing before the 600 baud tracker starts (see FSKDemodulator).
            let start = pointer + ARDOPFSKDemodulator.refine600BaudTiming(mixed, pointer: pointer)
            guard let output = demodulator.demodulateOneCarrier600Baud(mixed, pointer: start, baud: 600, centreFrequency: 1_500, symbolCount: byteCount * 4) else {
                return .frameFailed(frameType: frameType, quality: 0)
            }
            let quality = ARDOP4FSKQuality.measure(output.toneMagnitudes) ?? 0
            if let payload = memory.decode600Baud(frameType: frameType, descriptor: descriptor, rawData: output.data) {
                return .frameDecoded(frameType: frameType, payload: payload, quality: quality)
            }
            return .frameFailed(frameType: frameType, quality: quality)
        }

        guard let output = demodulator.demodulateOneCarrier(mixed, pointer: pointer, baud: descriptor.baud, centreFrequency: 1_500, symbolCount: byteCount * 4) else {
            return .frameFailed(frameType: frameType, quality: 0)
        }
        let quality = ARDOP4FSKQuality.measure(output.toneMagnitudes) ?? 0
        let encoded = [frameType, frameType ^ sessionIdentifier] + output.data
        if let decoded = try? ARDOPFrameDecoder.decode(encoded, sessionIdentifier: sessionIdentifier) {
            return .frameDecoded(frameType: frameType, payload: decoded.payload, quality: quality)
        }
        return .frameFailed(frameType: frameType, quality: quality)
    }

    /// Re-reads the ID frame body for its grid square (upstream `DemodDecode4FSKID`).
    private static func gridSquare(from mixed: [Int32], pointer: Int) -> String? {
        var scratch = ARDOPFSKDemodulator()
        guard let output = scratch.demodulateOneCarrier(mixed, pointer: pointer, baud: 50, centreFrequency: 1_500, symbolCount: 16 * 4),
              let decoder = try? ARDOPReedSolomonDecoder(corrections: 2),
              case .valid(let data) = decoder.decode(output.data) else { return nil }
        return ARDOPCallsign.decompressGridSquare(Array(data[6 ..< 12]))
    }
}

/// The `Static` decode state upstream keeps across repeated data frames,
/// all keyed on one shared `bytLastDataFrameType`: a frame of a different
/// type resets whichever decoder sees it next.
struct ARDOPDataFrameMemory: Sendable {
    private var lastFrameType: UInt8 = 0
    var fsk600 = SixHundredBaudBlockAccumulator()
    var psk = ARDOPPSKFrameMemory()
    var qam = ARDOPPSKFrameMemory()

    /// Upstream sets `bytLastDataFrameType = 0` after a ConAck.
    mutating func forgetLastFrameType() {
        lastFrameType = 0
    }

    private mutating func noteFrameType(_ frameType: UInt8) -> Bool {
        guard lastFrameType != frameType else { return false }
        lastFrameType = frameType
        return true
    }

    mutating func decode600Baud(frameType: UInt8, descriptor: ARDOPFrameDescriptor, rawData: [UInt8]) -> [UInt8]? {
        if noteFrameType(frameType) { fsk600.reset() }
        return fsk600.decode(descriptor: descriptor, rawData: rawData, frameType: frameType)
    }

    mutating func decodePSK(frameType: UInt8, descriptor: ARDOPFrameDescriptor, carriers: [ARDOPPSKDemodulator.CarrierOutput]) -> [UInt8]? {
        let changed = noteFrameType(frameType)
        if descriptor.modulation == .qam16 {
            if changed { qam.reset() }
            return qam.decode(frameType: frameType, descriptor: descriptor, carriers: carriers)
        }
        if changed { psk.reset() }
        return psk.decode(frameType: frameType, descriptor: descriptor, carriers: carriers)
    }
}

/// Upstream `Decode4FSK600bdData`'s `Static` state: blocks of a 600 baud
/// frame that already passed RS and CRC are kept while the same frame type
/// repeats, so a retransmission only has to deliver the blocks that failed.
///
/// Upstream's 50/100 baud path (`DemodDecode4FSKData`) has the equivalent
/// state too, but in a production install it is reset on every call, so no
/// memory is kept there.  See PORTING.md.
struct SixHundredBaudBlockAccumulator: Sendable {
    private var passed: UInt8 = 0
    private var blocks: [[UInt8]] = [[], [], []]

    var passedMask: UInt8 { passed }

    mutating func reset() {
        passed = 0
        blocks = [[], [], []]
    }

    mutating func decode(descriptor: ARDOPFrameDescriptor, rawData: [UInt8], frameType: UInt8) -> [UInt8]? {
        let blockCount = descriptor.dataLength > 200 ? 3 : 1
        let dataLength = descriptor.dataLength / blockCount
        let parityLength = descriptor.reedSolomonLength / blockCount
        let blockLength = dataLength + 3 + parityLength
        let masks: [UInt8] = [0x80, 0x40, 0x20]
        for block in 0 ..< blockCount where passed & masks[block] == 0 {
            let codeword = Array(rawData[(block * blockLength) ..< ((block + 1) * blockLength)])
            if let payload = ARDOPPSKDecoder.correct(codeword, dataLength: dataLength, parityLength: parityLength, frameType: frameType) {
                blocks[block] = payload
                passed |= masks[block]
            }
        }
        let complete: UInt8 = blockCount == 1 ? 0x80 : 0xE0
        return passed == complete ? Array(blocks[0 ..< blockCount].joined()) : nil
    }
}
