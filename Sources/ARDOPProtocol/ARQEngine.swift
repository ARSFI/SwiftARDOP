//
//  ARQEngine.swift
//  ARDOPProtocol
//
//  The ARDOP protocol engine ported from ARDOP_Win/ARDOPprotocol.vb at
//  ARDOP 1.0.2.9 (bc11cb3): connection set-up, bandwidth negotiation, the
//  ISS/IRS/IDLE/IRStoISS data exchange, BREAK turnovers, gear shifting,
//  disconnect and timeout, PING, DISC-state monitoring and FEC send and
//  receive.  The parts of Main.vb that drive it are included: frame
//  repeats (MainPoll), the half-duplex capture gate, and SendFrame.
//
//  Deterministic value type.  Upstream's timers, sleeps and Now() become
//  deadlines on the caller's clock (`now`, seconds), so two engines can be
//  joined in memory and tested without audio or wall-clock time.  The
//  engine owns the streaming receiver; the layer above supplies audio,
//  host commands and a playback-finished signal, and carries out the
//  returned actions.
//

import ARDOPCore
import Foundation

// MARK: - Public types

/// A frame the engine wants on the air.  Upstream modulates at this point;
/// the audio layer does it here (`ARDOPTransmitter.prepare(encodedFrame:)`).
public struct ARDOPOutgoingFrame: Sendable, Equatable {
    /// Frame type, type XOR session ID, then the body (empty for the two-tone test).
    public let encoded: [UInt8]
    /// Leader length in milliseconds (a multiple of 20).
    public let leaderMs: Int
    /// SENDID with CWID on: the text keyed in FSK Morse after the ID frame.
    public var cwIdentification: String?
    /// TWOTONETEST: 5 s of leader tones instead of a frame.
    public var isTwoToneTest = false

    public init(encoded: [UInt8], leaderMs: Int, cwIdentification: String? = nil, isTwoToneTest: Bool = false) {
        self.encoded = encoded
        self.leaderMs = leaderMs
        self.cwIdentification = cwIdentification
        self.isTwoToneTest = isTwoToneTest
    }

    public var frameType: UInt8 { encoded.first ?? 0 }
    public var leaderSymbols: Int { leaderMs / 20 }
}

/// Upstream's asynchronous host reports (`SendCommandToHost`).
public enum ARDOPHostEvent: Sendable, Equatable {
    case newState(ARDOPProtocolState)
    case connected(remoteCallsign: String, bandwidth: Int)
    case disconnected
    case buffer(Int)
    case pending
    case cancelPending
    case rejectedBusy(String)
    case rejectedBandwidth(String)
    case target(String)
    case pingReply
    case pingAcknowledgement(signalToNoise: Int, quality: Int)
    case ping(caller: String, target: String, signalToNoise: Int, quality: Int)
    case busy(Bool)
    case status(String)

    /// The line upstream sends to a TCP host.
    public var hostText: String {
        switch self {
        case .newState(let state): return "NEWSTATE " + state.hostName
        case .connected(let call, let bandwidth): return "CONNECTED \(call) \(bandwidth)"
        case .disconnected: return "DISCONNECTED"
        case .buffer(let count): return "BUFFER \(count)"
        case .pending: return "PENDING"
        case .cancelPending: return "CANCELPENDING"
        case .rejectedBusy(let call): return "REJECTEDBUSY " + call
        case .rejectedBandwidth(let call): return "REJECTEDBW " + call
        case .target(let call): return "TARGET " + call
        case .pingReply: return "PINGREPLY"
        case .pingAcknowledgement(let sn, let quality): return "PINGACK \(sn) \(quality)"
        case .ping(let caller, let target, let sn, let quality): return "PING \(caller)>\(target) \(sn) \(quality)"
        case .busy(let busy): return busy ? "BUSY TRUE" : "BUSY FALSE"
        case .status(let text): return "STATUS " + text
        }
    }
}

/// Tags upstream puts on data passed to the host.
public enum ARDOPDataTag: String, Sendable {
    case arq = "ARQ", fec = "FEC", error = "ERR", identification = "IDF"
}

public enum ARDOPEngineAction: Sendable, Equatable {
    /// Key the transmitter and play this frame; call `playbackFinished` when done.
    case transmit(ARDOPOutgoingFrame)
    case host(ARDOPHostEvent)
    case data(ARDOPDataTag, [UInt8])
    /// What ARDOP_Win's main window would show (emitted only while `monitorEnabled`).
    case monitor(ARDOPMonitorEvent)
}

/// Busy-detector history the engine consults before accepting a call
/// (upstream `objBusy.LastBusyTrip` etc.).  Times on the engine clock.
public struct ARDOPBusyHistory: Sendable, Equatable {
    public var lastBusyTrip: TimeInterval = -3_600
    public var priorLastBusyTrip: TimeInterval = -3_600
    public var lastBusyClear: TimeInterval = -3_600
    public init() {}
}

public enum ARDOPProtocolMode: String, Sendable { case arq = "ARQ", fec = "FEC" }

/// ARQ bandwidth setting (`ARQBW`), e.g. 500MAX or 2000FORCED.
public typealias ARDOPARQBandwidth = ARDOPConnectBandwidth

public struct ARDOPEngineSettings: Sendable, Equatable {
    public var callsign = ""
    public var auxiliaryCallsigns: [String] = []
    public var gridSquare: String?
    public var arqBandwidth = ARDOPARQBandwidth(hertz: 500, mode: .maximum)
    /// Seconds without progress before a connected session is abandoned (30…600).
    public var arqTimeout = 120
    /// ConReq attempts (`ARQCALL target n`, 2…15).
    public var connectRequestRepeats = 5
    public var leaderLengthMs = 160
    public var busyBlock = false
    public var autoBreak = true
    public var enablePingAcknowledgement = true
    public var protocolMode = ARDOPProtocolMode.arq
    public var fecMode = "4PSK.500.100"
    public var fecRepeats = 2
    public var fecIdentification = true
    /// `MCB.TuningRange` (0, 50, 100, 150, 200 Hz); 0 selects the FM-only 600 baud ladder.
    public var tuningRange = 100
    /// `MCB.Squelch`, 1…10 dB.
    public var squelch = 5
    /// `MCB.SlowCPU`: leader search advances two symbols per attempt.
    public var slowCPU = false
    /// `MCB.TrailerLength`, 0…200 ms in 20 ms steps.
    public var trailerLengthMs = 0
    /// `MCB.CWID`: SENDID adds FSK Morse after the ID frame.
    public var cwIdentification = true
    public init() {}
}

// MARK: - Engine

public struct ARDOPARQEngine: Sendable {
    enum SubState: Sendable { case issConReq, issConAck, issData, issID, irsConAck, irsData, irsFromISS, none }

    struct Connection: Sendable {
        var remoteCallsign = ""
        var localCallsign = ""
        var bytesSent = 0
        var bytesReceived = 0
        var receivedLeaderMs = 0
        var calculatedLeaderMs = 160
        var sessionIdentifier: UInt8 = 0xFF
        var sessionBandwidth = 0
        var measuredRoundTripMs = 0
    }

    public var settings: ARDOPEngineSettings {
        didSet { applyReceiverSettings() }
    }
    /// Upstream `objBusy`; fed with capture in DISC.
    public var busyDetector = ARDOPBusyDetector()
    private var busyHistory: ARDOPBusyHistory { busyDetector.history }
    private var lastBusyStatusReport: TimeInterval = -3_600
    public private(set) var state: ARDOPProtocolState = .offline
    public var listen = true
    /// Emit `.monitor` actions (a UI is watching).
    public var monitorEnabled = false
    public var monitor = true

    var receiver = ARDOPFrameReceiver()
    var connection = Connection()
    var subState: SubState = .issConReq
    private var actions: [ARDOPEngineAction] = []
    private var random: UInt64

    // Outbound queue (upstream bytDataToSend, bytARQDataBeingSent, bytPurgedOBQueue).
    private var dataToSend: [UInt8] = []
    private var dataBeingSent: [UInt8] = []
    private var purgedQueue: [UInt8] = []
    private var dataInProcess: [UInt8] = []

    // Protocol flags and counters.
    private var frameRepeatIntervalMs = 2_000
    private let defaultDelayMs = 100
    private var nakCount = 0, ackCount = 0
    private var repeatCount = 0
    private var pingRepeats = 0
    private var pingRepeating = false
    private var lastARQDataFrameToHost = -1
    private var averageQuality = 0
    private var shiftUpDown = 0
    private var frameTypePointer = 0
    private var remoteLeaderMeasureMs = 0
    private var disconnectRequested = false
    private var aborting = false
    private var repeatEnabled = false
    private var timeoutTriggered = false
    private var lastFrameSentData = false
    private var discRepeating = false
    private var connected = false
    private var pending = false
    private var breakCommand = false
    private var lastDataFrameSent: UInt8 = 0
    private var lastARQDataFrameACKed: UInt8 = 0
    private var lastACKedDataFrameType: UInt8 = 0
    private var currentFrameType: UInt8 = 0
    private var frameTypesForBandwidth: [UInt8] = []
    private var shiftUpThresholds: [UInt8] = []
    private var pendingSessionIdentifier: UInt8 = 0
    public private(set) var lastARQSessionIdentifier: UInt8 = 0
    private var finalIDCallsign = ""
    private var lastReceivedQuality = 0

    // FEC.
    private var fecFramesSent = 0
    private var fecFrameType: UInt8 = 0
    private var fecDataPerFrame = 0
    private var lastFECDataToHost: [UInt8] = []
    private var lastFrameIDToHost = 0
    private var lastFailedFrameID = 0
    private var failedData: [UInt8] = []

    // Timing (engine clock, seconds).
    private var timeoutTrip: TimeInterval = 0
    private var lastIDSent: TimeInterval = 0
    private var lastPingSent: TimeInterval = -3_600
    private var lastLeaderDetect: TimeInterval = -3_600
    private var pttRelease: TimeInterval = 0
    private var leaderDetectedAt: TimeInterval = 0
    private var leaderReceivedMs = 1_000
    private var roundTripMeasuredMs = 0

    // Main.vb playback model.
    private var currentFrame: ARDOPOutgoingFrame?
    private var framePending = false
    private var nextPlay: TimeInterval = 0
    public private(set) var isPlaying = false
    private var mustPlayPending = false
    private var deferred: (frame: ARDOPOutgoingFrame, delayMs: Int)?

    // Upstream timers as deadlines.
    private var sendTimeoutAt: TimeInterval?
    private var sendTimeoutSecondStageAt: TimeInterval?
    private var sendTimeoutStartedAt: TimeInterval = 0
    private var irsPendingTimeoutAt: TimeInterval?
    private var irsPendingSecondStageAt: TimeInterval?
    private var finalIDAt: TimeInterval?

    public init(settings: ARDOPEngineSettings = ARDOPEngineSettings(), randomSeed: UInt64 = 0x5EED) {
        self.settings = settings
        self.random = randomSeed
        connection.calculatedLeaderMs = settings.leaderLengthMs
        applyReceiverSettings()
    }

    /// Pushes the MCB values the receiver reads (squelch, tuning range,
    /// slow CPU, leader length).
    private mutating func applyReceiverSettings() {
        receiver.settings.leader.squelch = settings.squelch
        receiver.settings.leader.tuningRange = settings.tuningRange
        receiver.settings.leader.slowCPU = settings.slowCPU
        receiver.settings.leaderLengthMs = settings.leaderLengthMs
    }

    public var isConnected: Bool { connected }
    public var isPending: Bool { pending }
    public var bufferedOutbound: Int { dataToSend.count }
    public var receiverState: ARDOPFrameReceiver.State { receiver.state }

    // MARK: Driving the engine

    /// Upstream start-up: from OFFLINE to DISC.
    public mutating func start(now: TimeInterval) -> [ARDOPEngineAction] {
        busyDetector.start(now: now)
        lastIDSent = now
        timeoutTrip = now
        setState(.disc)
        return drain()
    }

    /// Captured audio (upstream `ProcessNewSamples`).  Ignored while
    /// transmitting, as upstream's capture handler does.
    public mutating func receive(_ samples: [Int32], now: TimeInterval) -> [ARDOPEngineAction] {
        guard !isPlaying, state != .offline else { return drain() }
        if state == .fecSend { return drain() }
        updateBusyDetector(samples, now: now)
        for event in receiver.process(samples, context: receiverContext) {
            handle(event, now: now)
        }
        return drain()
    }

    /// Upstream's 100 ms main poll: timers, ARQ timeout and frame repeats.
    public mutating func tick(now: TimeInterval) -> [ARDOPEngineAction] {
        runTimers(now: now)
        if connected, now - timeoutTrip > Double(settings.arqTimeout), !timeoutTriggered {
            repeatEnabled = false
            timeoutTriggered = true
            sendTimeoutAt = now + 0.1
        }
        if framePending, !isPlaying, now >= nextPlay, let frame = currentFrame {
            let repeating = discRepeating || state != .irsToISS
            if repeating || (state == .irsToISS && receiver.state == .searchingForLeader) {
                if !repeating { frameRepeatIntervalMs = 1_000 + Int(randomUnit() * 2_000) }
                isPlaying = true
                framePending = false
                mustPlayPending = false
                actions.append(.transmit(frame))
                monitor(.transmittedFrame(ARDOPTransmitLabel.label(for: frame)))
            }
        }
        return drain()
    }

    /// The audio layer finished playing the last `.transmit` frame (upstream
    /// `CompletePlaybackIfStopped` then `GetNextFrame`).
    public mutating func playbackFinished(now: TimeInterval) -> [ARDOPEngineAction] {
        isPlaying = false
        pttRelease = now
        // Upstream clears both frame labels when playback completes.
        monitor(.transmittedFrame(nil))
        monitor(.receivedFrame(nil))
        if nextFrame(now: now) {
            if state == .irsToISS { frameRepeatIntervalMs = 1_000 + Int(randomUnit() * 1_000) }
            nextPlay = now + Double(frameRepeatIntervalMs) / 1_000
            framePending = true
        } else {
            framePending = false
        }
        if let deferred {
            self.deferred = nil
            sendFrame(deferred.frame, delayMs: deferred.delayMs, now: now)
        }
        return drain()
    }

    // MARK: Host commands

    /// `ARQCALL target repeats`.
    public mutating func connect(to target: String, repeats: Int, now: TimeInterval) -> [ARDOPEngineAction] {
        guard settings.protocolMode == .arq, (2 ... 15).contains(repeats) else { return drain() }
        settings.connectRequestRepeats = repeats
        sendConnectRequest(myCallsign: settings.callsign, target: target.uppercased().trimmingCharacters(in: .whitespaces), now: now)
        return drain()
    }

    /// `DISCONNECT`: only acted on in connected states.
    @discardableResult
    public mutating func disconnect() -> Bool {
        guard [.idle, .irs, .iss, .irsToISS].contains(state) else { return false }
        disconnectRequested = true
        return true
    }

    /// `ABORT`: dirty disconnect.  Upstream fix adopted from 1.0.3.x
    /// (2026-11-02): in ISS a frame that has not started playing is retired
    /// at once instead of being sent after the abort.
    public mutating func abort(now: TimeInterval) -> [ARDOPEngineAction] {
        aborting = true
        if state == .idle || state == .irs || state == .irsToISS || (state == .iss && !isPlaying) { _ = nextARQFrame(now: now) }
        return drain()
    }

    /// `BREAK`: request the link turnover from IRS.
    public mutating func requestBreak() {
        guard state == .irs else { return }
        breakCommand = true
    }

    /// Data from the host for transmission (upstream `AddDataToDataToSend`).
    public mutating func send(_ data: [UInt8]) -> [ARDOPEngineAction] {
        guard !data.isEmpty else { return drain() }
        dataToSend += data
        host(.buffer(dataToSend.count + dataBeingSent.count))
        return drain()
    }

    /// `PURGEBUFFER`.
    public mutating func purgeBuffer() -> [ARDOPEngineAction] {
        clearDataToSend()
        return drain()
    }

    /// `RESTOREBUFFER`.
    public mutating func restoreBuffer() -> [ARDOPEngineAction] {
        if !purgedQueue.isEmpty { return send(purgedQueue) }
        return drain()
    }

    /// `LISTEN TRUE|FALSE`.
    public mutating func setListen(_ value: Bool, now: TimeInterval = 0) -> [ARDOPEngineAction] {
        listen = value
        if value {
            receiver.reset()
            busyDetector.clear(now: now)
        }
        setState(.disc)
        return drain()
    }

    /// `PING target repeats` (DISC only).
    public mutating func ping(_ target: String, repeats: Int, now: TimeInterval) -> [ARDOPEngineAction] {
        guard state == .disc, (1 ... 15).contains(repeats),
              let encoded = try? ARDOPControlFrameEncoder.ping(from: settings.callsign, to: target.uppercased().trimmingCharacters(in: .whitespaces)) else { return drain() }
        aborting = false
        timeoutTrip = now
        frameRepeatIntervalMs = 2_000
        sendFrame(frame(encoded, leaderMs: settings.leaderLengthMs), delayMs: defaultDelayMs, now: now)
        repeatCount = 1
        pingRepeats = repeats
        pingRepeating = true
        monitor(.activity("Pinging " + target.uppercased().trimmingCharacters(in: .whitespaces)))
        return drain()
    }

    /// `PROTOCOLMODE ARQ|FEC`: upstream sets DISC on any mode change.
    public mutating func setProtocolMode(_ mode: ARDOPProtocolMode) -> [ARDOPEngineAction] {
        settings.protocolMode = mode
        setState(.disc)
        return drain()
    }

    /// `SENDID` (DISC only; upstream `Main.SendID`): the ID frame, optionally
    /// followed by CW, and an IDF report to the host.  Upstream substitutes
    /// "NO-GS" when no grid square is set.
    public mutating func sendIdentification(now: TimeInterval) -> [ARDOPEngineAction] {
        guard state == .disc, !isPlaying,
              let encoded = try? ARDOPControlFrameEncoder.identification(callsign: settings.callsign, gridSquare: settings.gridSquare ?? "NO-GS") else { return drain() }
        actions.append(.data(.identification, Array(" \(settings.callsign):[\(settings.gridSquare ?? "NO-GS")] ".utf8)))
        var outgoing = frame(encoded, leaderMs: 0)
        if settings.cwIdentification { outgoing.cwIdentification = "DE " + settings.callsign }
        sendFrame(outgoing, delayMs: 0, now: now)
        return drain()
    }

    /// `TWOTONETEST` (DISC only): five seconds of leader tones for setting drive level.
    public mutating func twoToneTest(now: TimeInterval) -> [ARDOPEngineAction] {
        guard state == .disc, !isPlaying else { return drain() }
        sendFrame(ARDOPOutgoingFrame(encoded: [], leaderMs: 0, isTwoToneTest: true), delayMs: 0, now: now)
        return drain()
    }

    /// `FECSEND TRUE` (upstream `StartFEC` with the current FEC settings).
    public mutating func startFEC(_ data: [UInt8] = [], now: TimeInterval) -> [ARDOPEngineAction] {
        if state == .fecSend { return send(data) }
        guard !(data.isEmpty && dataToSend.isEmpty), (0 ... 5).contains(settings.fecRepeats),
              ARDOPCallsign.isValidSyntax(settings.callsign),
              ARDOPFrameCatalog.allDataModeNames.contains(settings.fecMode.uppercased()),
              let evenType = ARDOPFrameCatalog.identifier(named: settings.fecMode.uppercased() + ".E") else { return drain() }
        aborting = false
        frameRepeatIntervalMs = 400
        if !data.isEmpty { dataToSend += data; host(.buffer(dataToSend.count + dataBeingSent.count)) }
        setState(.fecSend)
        fecFrameType = evenType
        if fecFrameType & 1 == lastDataFrameSent & 1 { fecFrameType ^= 1 }
        if settings.fecIdentification, let id = try? ARDOPControlFrameEncoder.identification(callsign: settings.callsign, gridSquare: settings.gridSquare) {
            sendFrame(frame(id, leaderMs: settings.leaderLengthMs), delayMs: 0, now: now)
            fecFramesSent = 0
            lastIDSent = now
        } else {
            sendFECDataFrame(now: now)
            fecFramesSent = 1
        }
        return drain()
    }

    // MARK: Receive path (ProcessNewSamples / DecodeFrame dispatch)

    var receiverContextForTesting: ARDOPFrameReceiver.Context { receiverContext }

    private var receiverContext: ARDOPFrameReceiver.Context {
        let mode: ARDOPFrameTypeDecoder.SessionMode
        if pending {
            mode = .pending(pendingSessionIdentifier)
        } else if connected {
            mode = .connected(connection.sessionIdentifier)
        } else {
            mode = .unconnected
        }
        return .init(sessionMode: mode, lastARQSessionIdentifier: lastARQSessionIdentifier, restrictToISSFrames: state == .iss || state == .idle,
                     awaitingConnectionAcknowledgement: state == .irs && subState == .irsConAck)
    }

    private mutating func handle(_ event: ARDOPFrameReceiver.Event, now: TimeInterval) {
        if monitorEnabled { monitorReceiverEvent(event) }
        switch event {
        case .leaderDetected:
            lastLeaderDetect = now
            leaderDetectedAt = now
            roundTripMeasuredMs = min(2_000, Int((now - pttRelease) * 1_000))
            return
        case .frameTypeAcquired(let frameType, let leaderMs):
            leaderReceivedMs = leaderMs
            remoteLeaderMeasureNow = Int((now - leaderDetectedAt) * 1_000)
            if (frameType > 0x30 && frameType < 0x39) || frameType == 0x3E { host(.pending) }
            if settings.protocolMode == .fec, ARDOPFrameCatalog.isDataFrame(frameType), state != .fecSend { setState(.fecReceive) }
            return
        case .frameTypeRejected:
            return
        default:
            break
        }

        guard let (frameType, decodedOK, data) = interpret(event, now: now) else { return }

        // Decisions upstream takes before decoding a completed frame.
        if state == .irs, subState == .irsData, checkForDisconnect(now: now) { return }
        if breakCommand, state == .irs, subState == .irsData, frameType != lastACKedDataFrameType {
            sendBreak(now: now)
            setState(.irsToISS)
            host(.status("QUEUE BREAK new Protocol State IRStoISS"))
            repeatEnabled = true
            breakCommand = false
            return
        }
        if state == .irsToISS, ARDOPFrameCatalog.isDataFrame(frameType) {
            sendBreak(now: now)
            repeatEnabled = true
            return
        }
        if state == .irsToISS, frameType >= 0xE0 {
            repeatEnabled = false
            lastARQDataFrameToHost = -1
            if currentFrameType == 0 { initializeFrameData() }
            setState(.iss)
            subState = .issData
            sendData(restoreQueue: false, now: now)
            return
        }

        switch settings.protocolMode {
        case .fec:
            if decodedOK {
                if ARDOPFrameCatalog.isDataFrame(frameType) {
                    processReceivedFECData(frameType: frameType, data: data, decodedOK: true)
                } else if frameType == 0x30 {
                    actions.append(.data(.identification, data))
                } else if (0x31 ... 0x38).contains(frameType) {
                    processUnconnectedConnectRequest(frameType: frameType, data: data)
                } else if frameType == 0x3E {
                    processPing(data, now: now)
                }
            } else if ARDOPFrameCatalog.isDataFrame(frameType) {
                processReceivedFECData(frameType: frameType, data: data, decodedOK: false)
            } else if frameType == 0x30 {
                actions.append(.data(.error, data))
            }
            if state != .fecSend {
                setState(.disc)
                initializeConnection(now: now)
            }
        case .arq:
            if decodedOK {
                if !timeoutTriggered {
                    processARQFrame(frameType: frameType, data: data, decodedOK: true, now: now)
                } else if state == .disc, monitor {
                    if frameType == 0x30 {
                        actions.append(.data(.identification, data))
                    } else if (0x31 ... 0x38).contains(frameType) {
                        processUnconnectedConnectRequest(frameType: frameType, data: data)
                    } else if ARDOPFrameCatalog.isDataFrame(frameType) {
                        processReceivedFECData(frameType: frameType, data: data, decodedOK: true)
                    }
                }
            } else {
                if state == .disc {
                    if ARDOPFrameCatalog.isDataFrame(frameType) { processReceivedFECData(frameType: frameType, data: data, decodedOK: false) }
                    if frameType == 0x30 { actions.append(.data(.error, data)) }
                }
                if !timeoutTriggered { processARQFrame(frameType: frameType, data: data, decodedOK: false, now: now) }
            }
        }
    }

    private var remoteLeaderMeasureNow = 0

    /// Maps a completed-frame event to upstream's (frame type, decode OK,
    /// bytData), including `DecodeFrame`'s state gating and side effects.
    private mutating func interpret(_ event: ARDOPFrameReceiver.Event, now: TimeInterval) -> (UInt8, Bool, [UInt8])? {
        switch event {
        case .frameDecoded(let frameType, let payload, let quality):
            if !(frameType <= 0x1F || frameType >= 0xE0) { lastReceivedQuality = quality }
            return (frameType, true, payload)
        case .frameFailed(let frameType, let quality):
            if quality > 0 { lastReceivedQuality = quality }
            return (frameType, false, [])
        case .frameUnsupported(let frameType):
            return (frameType, false, [])
        case .connectRequest(let bandwidth, let caller, let target, let quality, _):
            lastReceivedQuality = quality
            return (bandwidth.frameType, true, Array("\(caller) \(target)".utf8))
        case .ping(let caller, let target, let quality, let sn):
            lastReceivedQuality = quality
            guard state == .disc, listen else { return (0x3E, false, []) }
            host(.ping(caller: caller, target: target, signalToNoise: sn, quality: quality))
            return (0x3E, true, Array("\(caller) \(target) \(sn) \(quality)".utf8))
        case .identification(let callsign, let grid, let quality):
            lastReceivedQuality = quality
            return (0x30, true, Array("ID:\(callsign) \(Self.formatGridSquare(grid)): ".utf8))
        case .connectAcknowledgement(let frameType, let leaderMs, let quality):
            lastReceivedQuality = quality
            connectionReportedLeaderMs = leaderMs
            return (frameType, true, [UInt8(clamping: leaderMs / 10)])
        case .pingAcknowledgement(let sn, let quality):
            guard state == .disc else { return (0x3D, false, []) }
            if now - lastPingSent < 5 { host(.pingAcknowledgement(signalToNoise: sn, quality: quality)) }
            pingRepeating = false
            framePending = false
            return (0x3D, true, [])
        default:
            return nil
        }
    }

    private var connectionReportedLeaderMs = 0

    /// Upstream `DemodDecode4FSKID`'s grid-square presentation.
    static func formatGridSquare(_ grid: String) -> String {
        let grid = grid.trimmingCharacters(in: .whitespaces)
        let characters = Array(grid)
        if characters.count == 6 {
            return "[" + String(characters[0 ..< 4]).uppercased() + String(characters[4 ..< 6]).lowercased() + "]"
        }
        if characters.count == 8 {
            return "[" + String(characters[0 ..< 4]).uppercased() + String(characters[4 ..< 6]).lowercased() + String(characters[6 ..< 8]) + "]"
        }
        return "[" + grid.uppercased() + "]"
    }

    // MARK: ProcessRcvdARQFrame

    private mutating func processARQFrame(frameType: UInt8, data: [UInt8], decodedOK: Bool, now: TimeInterval) {
        switch state {
        case .disc:
            processInDisc(frameType: frameType, data: data, decodedOK: decodedOK, now: now)
        case .irs:
            processInIRS(frameType: frameType, data: data, decodedOK: decodedOK, now: now)
        case .irsToISS:
            // Handled before decode in `handle`; upstream repeats the same tests here.
            break
        case .idle:
            processInIdle(frameType: frameType, decodedOK: decodedOK, now: now)
        case .iss:
            processInISS(frameType: frameType, data: data, decodedOK: decodedOK, now: now)
        default:
            break
        }
    }

    private mutating func processInDisc(frameType: UInt8, data: [UInt8], decodedOK: Bool, now: TimeInterval) {
        if decodedOK, frameType == 0x29 {
            // DISC from the previous session: its END was lost (rule 1.5).
            sendControl(0x2C, session: lastARQSessionIdentifier, leaderMs: settings.leaderLengthMs, now: now)
            finalIDAt = now + 5
            repeatEnabled = false
            return
        }
        guard decodedOK, listen else { return }
        if frameType == 0x3E {
            processPing(data, now: now)
            return
        }
        if (0x31 ... 0x38).contains(frameType) {
            let callsigns = String(decoding: data, as: UTF8.self).split(separator: " ").map(String.init)
            if callsigns.count >= 2, let session = callToMe(callsigns) {
                pendingSessionIdentifier = session
                let leaderTrippedBusy = (lastLeaderDetect - busyHistory.lastBusyTrip) * 1_000 < 300
                if settings.busyBlock,
                   (leaderTrippedBusy && (busyHistory.lastBusyClear - busyHistory.priorLastBusyTrip) * 1_000 < 600)
                    || (!leaderTrippedBusy && (busyHistory.lastBusyClear - busyHistory.lastBusyTrip) * 1_000 < 600) {
                    busyDetector.clear(now: now)
                    repeatEnabled = false
                    sendControl(0x2D, session: pendingSessionIdentifier, leaderMs: settings.leaderLengthMs, now: now)
                    host(.rejectedBusy(callsigns[0]))
                    host(.status("ARQ CONNECTION REQUEST FROM \(callsigns[0]) REJECTED, CHANNEL BUSY."))
                    return
                }
                initializeConnection(now: now)
                let reply = negotiateBandwidth(frameType)
                if reply != 0x2E {
                    host(.target(callsigns[1]))
                    pending = true
                    irsPendingTimeoutAt = now + 15
                    timeoutTrip = now
                    setState(.irs)
                    subState = .irsConAck
                    lastARQDataFrameToHost = -1
                    connection.remoteCallsign = callsigns[0]
                    connection.localCallsign = callsigns[1]
                    finalIDCallsign = connection.localCallsign
                    averageQuality = 0
                    connection.receivedLeaderMs = leaderReceivedMs
                    sendConAck(reply, session: pendingSessionIdentifier, delayMs: defaultDelayMs, now: now)
                } else {
                    sendControl(0x2E, session: pendingSessionIdentifier, leaderMs: settings.leaderLengthMs, now: now)
                    host(.rejectedBandwidth(callsigns[0]))
                    host(.status("ARQ CONNECTION FROM \(callsigns[0]) REJECTED, INCOMPATIBLE BANDWIDTHS."))
                }
            } else {
                host(.cancelPending)
                if monitor { processUnconnectedConnectRequest(frameType: frameType, data: data) }
            }
            repeatEnabled = false
        } else if monitor {
            if frameType == 0x30 {
                actions.append(.data(.identification, data))
            } else if ARDOPFrameCatalog.isDataFrame(frameType) {
                processReceivedFECData(frameType: frameType, data: data, decodedOK: decodedOK)
            }
        }
    }

    private mutating func processInIRS(frameType: UInt8, data: [UInt8], decodedOK: Bool, now: TimeInterval) {
        if subState == .irsConAck {
            guard decodedOK else { return }
            if (0x31 ... 0x38).contains(frameType) {
                // The ISS missed our ConAck and repeated its ConReq.
                guard listen else { return }
                let callsigns = String(decoding: data, as: UTF8.self).split(separator: " ").map(String.init)
                guard callsigns.count >= 2, let session = callToMe(callsigns) else { return }
                pendingSessionIdentifier = session
                remoteLeaderMeasureMs = 0
                let reply = negotiateBandwidth(frameType)
                if reply != 0x2E {
                    setState(.irs)
                    subState = .irsConAck
                    lastARQDataFrameToHost = -1
                    // Upstream reinitialises after negotiating, which clears the
                    // session bandwidth until the ISS's ConAck sets it again.
                    initializeConnection(now: now)
                    timeoutTrip = now
                    irsPendingTimeoutAt = now + 15
                    connection.remoteCallsign = callsigns[0]
                    connection.localCallsign = callsigns[1]
                    finalIDCallsign = connection.localCallsign
                    connection.receivedLeaderMs = leaderReceivedMs
                    sendConAck(reply, session: pendingSessionIdentifier, delayMs: 0, now: now)
                } else {
                    sendControl(0x2E, session: pendingSessionIdentifier, leaderMs: settings.leaderLengthMs, now: now)
                    host(.rejectedBandwidth(callsigns[0]))
                    host(.status("ARQ CONNECTION FROM \(callsigns[0]) REJECTED, INCOMPATIBLE BANDWIDTHS."))
                }
            } else if (0x39 ... 0x3C).contains(frameType) {
                // ConAck from the ISS: bandwidth confirmed, leader timing reported.
                if connection.measuredRoundTripMs == 0 { connection.measuredRoundTripMs = roundTripMeasuredMs }
                connection.sessionBandwidth = Self.bandwidth(ofConAck: frameType)
                calculateOptimumLeader(reportedReceivedMs: 10 * Int(data.first ?? 0))
                connection.sessionIdentifier = pendingSessionIdentifier
                // Upstream fix adopted from 1.0.3.0 (8f6ebc5, 2026-10-10): initialise the
                // data modes *before* queuing the ACK.  Initialising clears the pending
                // frame, and in 1.0.2.9 it came after the ACK, cancelling it and forcing
                // the caller to repeat its ConAck on every incoming call.
                initializeFrameData()
                sendACK(quality: lastReceivedQuality, now: now)
                connected = true
                pending = false
                irsPendingTimeoutAt = nil
                host(.connected(remoteCallsign: connection.remoteCallsign, bandwidth: connection.sessionBandwidth))
                host(.status("ARQ CONNECTION FROM \(connection.remoteCallsign): SESSION BW = \(connection.sessionBandwidth) HZ"))
                timeoutTrip = now
                subState = .irsData
                lastARQDataFrameToHost = -1
                nakCount = 0
                ackCount = 0
            }
            repeatEnabled = false
            return
        }
        guard subState == .irsData || subState == .irsFromISS else { return }

        if decodedOK, (0x39 ... 0x3C).contains(frameType) {
            // The ISS missed our ACK and repeated its ConAck.
            connection.sessionBandwidth = Self.bandwidth(ofConAck: frameType)
            sendACK(quality: lastReceivedQuality, now: now)
            timeoutTrip = now
            return
        }
        if decodedOK, frameType == 0x29 {
            host(.disconnected)
            host(.status("ARQ CONNECTION ENDED WITH \(connection.remoteCallsign)"))
            sendControl(0x2C, session: connection.sessionIdentifier, leaderMs: connection.calculatedLeaderMs, now: now)
            lastARQSessionIdentifier = connection.sessionIdentifier
            clearDataToSend()
            finalIDAt = now + 5
            discRepeating = false
            setState(.disc)
            repeatEnabled = false
            return
        }
        if decodedOK, frameType == 0x2C {
            host(.disconnected)
            host(.status("ARQ CONNECTION ENDED WITH \(connection.remoteCallsign)"))
            discRepeating = false
            clearDataToSend()
            sendIdentification(callsign: connection.localCallsign, leaderMs: settings.leaderLengthMs, delayMs: defaultDelayMs, now: now)
            setState(.disc)
            repeatEnabled = false
            return
        }
        if frameType == 0x23 {
            repeatEnabled = false
            sendACK(quality: 100, now: now)
            timeoutTrip = now
            return
        }
        if frameType == 0x24 {
            repeatEnabled = false
            if (settings.autoBreak && !dataToSend.isEmpty) || breakCommand {
                sendBreak(now: now)
                setState(.irsToISS)
                host(.status("QUEUE BREAK new Protocol State IRStoISS"))
                repeatEnabled = true
                breakCommand = false
            } else {
                sendACK(quality: 100, now: now)
                timeoutTrip = now
                repeatEnabled = false
            }
            return
        }
        if checkForDisconnect(now: now) { return }
        if decodedOK, ARDOPFrameCatalog.isDataFrame(frameType) {
            if remoteLeaderMeasureMs == 0 { remoteLeaderMeasureMs = remoteLeaderMeasureNow }
            if subState == .irsData, breakCommand, frameType != lastACKedDataFrameType {
                timeoutTrip = now
                sendBreak(now: now)
                repeatEnabled = true
                breakCommand = false
                setState(.irsToISS)
                return
            }
            if Int(frameType) != lastARQDataFrameToHost {
                // Odd/even toggling suppresses duplicates when the ISS missed our ACK.
                connection.bytesReceived += data.count
                actions.append(.data(.arq, data))
                lastARQDataFrameToHost = Int(frameType)
                timeoutTrip = now
            }
            if subState == .irsFromISS { subState = .irsData }
            sendACK(quality: lastReceivedQuality, now: now)
            repeatEnabled = false
            lastACKedDataFrameType = frameType
            return
        }
        if !decodedOK, frameType == lastACKedDataFrameType {
            // A repeat of a frame we already ACKed: ACK again so the ISS does not shift.
            sendACK(quality: lastReceivedQuality, now: now)
            repeatEnabled = false
        } else if !decodedOK, ARDOPFrameCatalog.isDataFrame(frameType) {
            if subState == .irsFromISS { subState = .irsData }
            sendNAK(quality: lastReceivedQuality, now: now)
            repeatEnabled = false
        }
    }

    private mutating func processInIdle(frameType: UInt8, decodedOK: Bool, now: TimeInterval) {
        guard decodedOK else { return }
        if checkForDisconnect(now: now) { return }
        if frameType == 0x23 {
            timeoutTrip = now
            repeatEnabled = false
            sendACK(quality: 100, now: now)
            host(.status("BREAK received from Protocol State IDLE, new state IRS"))
            setState(.irs)
            subState = .irsFromISS
            lastARQDataFrameToHost = -1
        } else if frameType >= 0xE0, !dataToSend.isEmpty {
            setState(.iss)
            subState = .issData
            sendData(restoreQueue: false, now: now)
        } else if frameType == 0x29 {
            host(.disconnected)
            host(.status("ARQ CONNECTION ENDED WITH \(connection.remoteCallsign)"))
            sendControl(0x2C, session: connection.sessionIdentifier, leaderMs: connection.calculatedLeaderMs, now: now)
            lastARQSessionIdentifier = connection.sessionIdentifier
            finalIDAt = now + 5
            discRepeating = false
            clearDataToSend()
            setState(.disc)
            repeatEnabled = false
        } else if frameType == 0x2C {
            host(.disconnected)
            host(.status("ARQ CONNECTION ENDED WITH \(connection.remoteCallsign)"))
            clearDataToSend()
            sendIdentification(callsign: connection.localCallsign, leaderMs: connection.calculatedLeaderMs, delayMs: defaultDelayMs, now: now)
            setState(.disc)
            repeatEnabled = false
            discRepeating = false
        }
    }

    private mutating func processInISS(frameType: UInt8, data: [UInt8], decodedOK: Bool, now: TimeInterval) {
        switch subState {
        case .issConReq:
            if decodedOK, (0x39 ... 0x3C).contains(frameType) {
                if connection.measuredRoundTripMs == 0 { connection.measuredRoundTripMs = roundTripMeasuredMs }
                connection.sessionBandwidth = Self.bandwidth(ofConAck: frameType)
                calculateOptimumLeader(reportedReceivedMs: 10 * Int(data.first ?? 0))
                subState = .issConAck
                initializeFrameData()
                connection.receivedLeaderMs = leaderReceivedMs
                sendConAck(frameType, session: connection.sessionIdentifier, delayMs: 0, now: now)
                frameRepeatIntervalMs = interFrameInterval(1_500)
                repeatEnabled = true
                lastIDSent = now
            } else if decodedOK, frameType == 0x2D {
                host(.rejectedBusy(connection.remoteCallsign))
                host(.status("ARQ CONNECTION REJECTED BY \(connection.remoteCallsign), REMOTE STATION BUSY."))
                _ = abortInternal(now: now)
            } else if decodedOK, frameType == 0x2E {
                host(.rejectedBandwidth(connection.remoteCallsign))
                host(.status("ARQ CONNECTION REJECTED BY \(connection.remoteCallsign), INCOMPATIBLE BW."))
                _ = abortInternal(now: now)
            }
        case .issConAck:
            if decodedOK, frameType >= 0xE0 {
                if remoteLeaderMeasureMs == 0 { remoteLeaderMeasureMs = remoteLeaderMeasureNow }
                averageQuality = 0
                repeatEnabled = false
                sendData(restoreQueue: false, now: now)
                connected = true
                lastARQDataFrameACKed = 0
                pending = false
                host(.connected(remoteCallsign: connection.remoteCallsign, bandwidth: connection.sessionBandwidth))
                host(.status("ARQ CONNECTION ESTABLISHED WITH \(connection.remoteCallsign), SESSION BW = \(connection.sessionBandwidth) HZ"))
                subState = .issData
                nakCount = 0
                ackCount = 0
            } else if decodedOK, frameType == 0x2D {
                host(.rejectedBusy(connection.remoteCallsign))
                host(.status("ARQ CONNECTION REJECTED BY \(connection.remoteCallsign), REMOTE STATION BUSY."))
                _ = abortInternal(now: now)
            } else if decodedOK, frameType == 0x2E {
                host(.rejectedBandwidth(connection.remoteCallsign))
                host(.status("ARQ CONNECTION REJECTED BY \(connection.remoteCallsign), INCOMPATIBLE BW."))
                _ = abortInternal(now: now)
            } else if frameType == 0x23 {
                // The IRS has data and BREAKs before we send any.
                if remoteLeaderMeasureMs == 0 { remoteLeaderMeasureMs = remoteLeaderMeasureNow }
                clearDataToSend()
                if !connected {
                    host(.connected(remoteCallsign: connection.remoteCallsign, bandwidth: connection.sessionBandwidth))
                    host(.status("ARQ CONNECTION ESTABLISHED WITH \(connection.remoteCallsign), SESSION BW = \(connection.sessionBandwidth) HZ"))
                    connected = true
                }
                nakCount = 0
                ackCount = 0
                repeatEnabled = false
                sendACK(quality: 100, now: now)
                timeoutTrip = now
                setState(.irs)
                subState = .irsFromISS
                lastARQDataFrameToHost = -1
            }
        case .issData:
            if checkForDisconnect(now: now) { return }
            guard decodedOK else { return }
            if frameType >= 0xE0 {
                dataBeingSent = []
                timeoutTrip = now
                if lastFrameSentData {
                    ackCount += 1
                    lastARQDataFrameACKed = lastDataFrameSent
                    computeQualityAverage(38 + 2 * Int(frameType - 0xE0))
                    gearShift()
                }
                nakCount = 0
                repeatEnabled = false
                sendData(restoreQueue: false, now: now)
            } else if frameType <= 0x1F {
                if lastFrameSentData {
                    nakCount += 1
                    computeQualityAverage(38 + 2 * Int(frameType))
                    gearShift()
                    if shiftUpDown != 0 {
                        timeoutTrip = now
                        nakCount = 0
                        sendData(restoreQueue: true, now: now)
                    }
                    ackCount = 0
                }
            } else if frameType == 0x29 {
                host(.disconnected)
                host(.status("ARQ CONNECTION ENDED WITH \(connection.remoteCallsign)"))
                sendControl(0x2C, session: connection.sessionIdentifier, leaderMs: connection.calculatedLeaderMs, now: now)
                lastARQSessionIdentifier = connection.sessionIdentifier
                discRepeating = false
                finalIDAt = now + 5
                clearDataToSend()
                setState(.disc)
                repeatEnabled = false
            } else if frameType == 0x2C {
                host(.disconnected)
                host(.status("ARQ CONNECTION ENDED WITH \(connection.remoteCallsign)"))
                clearDataToSend()
                discRepeating = false
                sendIdentification(callsign: connection.localCallsign, leaderMs: connection.calculatedLeaderMs, delayMs: defaultDelayMs, now: now)
                setState(.disc)
            } else if frameType == 0x23 {
                nakCount = 0
                ackCount = 0
                host(.status("BREAK received from Protocol State ISS substate ISSData, new state IRS substate IRSfromISS"))
                clearDataToSend()
                repeatEnabled = false
                sendACK(quality: 100, now: now)
                timeoutTrip = now
                setState(.irs)
                subState = .irsFromISS
                lastARQDataFrameToHost = -1
            }
        default:
            break
        }
    }

    // MARK: Sending

    private func frame(_ encoded: [UInt8], leaderMs: Int) -> ARDOPOutgoingFrame {
        ARDOPOutgoingFrame(encoded: encoded, leaderMs: leaderMs == 0 ? settings.leaderLengthMs : leaderMs)
    }

    /// Upstream `Main.SendFrame`: replaces whatever is waiting to play.
    private mutating func sendFrame(_ outgoing: ARDOPOutgoingFrame, delayMs: Int, now: TimeInterval, mustPlay: Bool = false) {
        if isPlaying || mustPlayPending {
            deferred = (outgoing, delayMs)
            return
        }
        currentFrame = outgoing
        nextPlay = now + Double(delayMs) / 1_000
        framePending = true
        mustPlayPending = mustPlay
    }

    private mutating func sendControl(_ frameType: UInt8, session: UInt8, leaderMs: Int, now: TimeInterval) {
        guard let encoded = try? ARDOPControlFrameEncoder.control(frameType, sessionIdentifier: session) else { return }
        sendFrame(frame(encoded, leaderMs: leaderMs), delayMs: defaultDelayMs, now: now)
    }

    private mutating func sendBreak(now: TimeInterval) {
        sendControl(0x23, session: connection.sessionIdentifier, leaderMs: connection.calculatedLeaderMs, now: now)
        frameRepeatIntervalMs = interFrameInterval(1_000 + Int(randomUnit() * 2_000))
    }

    private mutating func sendACK(quality: Int, now: TimeInterval) {
        let encoded = ARDOPControlFrameEncoder.dataAcknowledgement(quality: quality, sessionIdentifier: connection.sessionIdentifier)
        sendFrame(frame(encoded, leaderMs: connection.calculatedLeaderMs), delayMs: defaultDelayMs, now: now)
    }

    private mutating func sendNAK(quality: Int, now: TimeInterval) {
        let encoded = ARDOPControlFrameEncoder.dataNegativeAcknowledgement(quality: quality, sessionIdentifier: connection.sessionIdentifier)
        sendFrame(frame(encoded, leaderMs: connection.calculatedLeaderMs), delayMs: defaultDelayMs, now: now)
    }

    private mutating func sendConAck(_ frameType: UInt8, session: UInt8, delayMs: Int, now: TimeInterval) {
        guard let encoded = try? ARDOPControlFrameEncoder.connectAcknowledgement(frameType, receivedLeaderMs: leaderReceivedMs, sessionIdentifier: session) else { return }
        sendFrame(frame(encoded, leaderMs: settings.leaderLengthMs), delayMs: delayMs, now: now)
    }

    private mutating func sendIdentification(callsign: String, leaderMs: Int, delayMs: Int, now: TimeInterval, mustPlay: Bool = false) {
        guard ARDOPCallsign.isValidSyntax(callsign),
              let encoded = try? ARDOPControlFrameEncoder.identification(callsign: callsign, gridSquare: settings.gridSquare) else { return }
        sendFrame(frame(encoded, leaderMs: leaderMs), delayMs: delayMs, now: now, mustPlay: mustPlay)
        lastIDSent = now
    }

    private mutating func sendConnectRequest(myCallsign: String, target: String, now: TimeInterval) {
        initializeConnection(now: now)
        remoteLeaderMeasureMs = 0
        connection.remoteCallsign = target
        monitor(.activity("Calling " + target))
        connection.localCallsign = myCallsign.uppercased().trimmingCharacters(in: .whitespaces)
        finalIDCallsign = connection.localCallsign
        guard let encoded = try? ARDOPControlFrameEncoder.connectRequest(from: myCallsign, to: target, bandwidth: settings.arqBandwidth) else { return }
        aborting = false
        timeoutTrip = now
        setState(.iss)
        subState = .issConReq
        pending = true
        connected = false
        frameRepeatIntervalMs = 2_000
        sendFrame(frame(encoded, leaderMs: settings.leaderLengthMs), delayMs: defaultDelayMs, now: now)
        repeatCount = 1
        connection.sessionIdentifier = ARDOPCRC8.sessionIdentifier(calling: myCallsign, target: target)
        pendingSessionIdentifier = connection.sessionIdentifier
    }

    /// Upstream `SendData`.
    private mutating func sendData(restoreQueue: Bool, now: TimeInterval) {
        if discRepeating { return }
        if restoreQueue {
            restoreDataToQueue(dataInProcess)
            connection.bytesSent -= dataInProcess.count
            dataInProcess = []
        }
        guard state == .iss else { return }
        if checkForDisconnect(now: now) { return }
        send10MinuteIdentification(now: now)
        if !dataToSend.isEmpty {
            let (payload, frameType) = nextFrameData()
            dataInProcess = payload
            // Upstream's parity re-check `bytFrameToSend And &H1 = bytLastDataFrameSent And &H1`
            // parses as a bitwise And with a Boolean and is never true; no toggle here.
            guard let encoded = try? ARDOPFrameEncoder.encode(frameType: frameType, payload: payload, sessionIdentifier: connection.sessionIdentifier) else { return }
            sendFrame(frame(encoded, leaderMs: connection.calculatedLeaderMs), delayMs: defaultDelayMs, now: now)
            lastFrameSentData = true
            switch ARDOPFrameCatalog.descriptor(for: frameType)?.carrierCount ?? 1 {
            case 1: frameRepeatIntervalMs = interFrameInterval(1_500)
            case 2: frameRepeatIntervalMs = interFrameInterval(1_700)
            case 4: frameRepeatIntervalMs = interFrameInterval(1_900)
            default: frameRepeatIntervalMs = interFrameInterval(2_100)
            }
            subState = .issData
            timeoutTrip = now
            repeatEnabled = true
        } else {
            lastFrameSentData = false
            timeoutTrip = now
            if let encoded = try? ARDOPControlFrameEncoder.control(0x24, sessionIdentifier: connection.sessionIdentifier) {
                setState(.idle)
                repeatEnabled = true
                sendFrame(frame(encoded, leaderMs: connection.calculatedLeaderMs), delayMs: defaultDelayMs, now: now)
            }
            frameRepeatIntervalMs = interFrameInterval(2_000)
            clearDataToSend()
        }
    }

    /// Upstream `Send10MinID`: an ID frame played before the data frame that follows.
    private mutating func send10MinuteIdentification(now: TimeInterval) {
        guard now - lastIDSent > 600, !discRepeating else { return }
        repeatEnabled = false
        sendIdentification(callsign: connection.localCallsign, leaderMs: 0, delayMs: defaultDelayMs, now: now, mustPlay: true)
    }

    // MARK: Frame selection and gear shifting

    /// `GetNextFrameData(..., blnInitialize:=True)`.
    private mutating func initializeFrameData() {
        frameTypesForBandwidth = ARDOPFrameCatalog.dataModes(for: connection.sessionBandwidth, tuningRange: settings.tuningRange) ?? []
        shiftUpThresholds = ARDOPFrameCatalog.shiftUpThresholds(for: connection.sessionBandwidth, tuningRange: settings.tuningRange) ?? []
        guard frameTypesForBandwidth.count > 2 else { return }
        frameTypePointer = 2
        currentFrameType = frameTypesForBandwidth[frameTypePointer]
        shiftUpDown = 0
        framePending = false
    }

    /// `GetNextFrameData`: applies any pending shift, chooses the odd/even
    /// type and takes a frame's worth of data from the queue.
    private mutating func nextFrameData() -> (payload: [UInt8], frameType: UInt8) {
        if shiftUpDown < 0, frameTypePointer > 0 {
            frameTypePointer = max(0, frameTypePointer + shiftUpDown)
            currentFrameType = frameTypesForBandwidth[frameTypePointer]
        } else if shiftUpDown > 0, frameTypePointer < frameTypesForBandwidth.count - 1 {
            frameTypePointer = min(frameTypesForBandwidth.count - 1, frameTypePointer + shiftUpDown)
            currentFrameType = frameTypesForBandwidth[frameTypePointer]
        }
        shiftUpDown = 0
        let frameType: UInt8
        if lastARQDataFrameACKed > 0 {
            frameType = lastARQDataFrameACKed & 1 > 0 ? currentFrameType & 0xFE : currentFrameType | 1
        } else {
            frameType = lastDataFrameSent & 1 > 0 ? currentFrameType & 0xFE : currentFrameType | 1
        }
        lastDataFrameSent = frameType
        let descriptor = ARDOPFrameCatalog.descriptor(for: currentFrameType)
        let payload = takeFromQueue((descriptor?.dataLength ?? 0) * (descriptor?.carrierCount ?? 1))
        return (payload, frameType)
    }

    private mutating func computeQualityAverage(_ reported: Int) {
        if averageQuality == 0 {
            averageQuality = reported
        } else {
            averageQuality = Int((Double(averageQuality) * 0.4 + 0.6 * Double(reported)).rounded(.toNearestOrEven))
        }
    }

    /// Upstream `Gearshift_9`.  Its 1000 and 2000 Hz "cancel the shift if the
    /// rest fits in one or two frames" checks hang off the outer If, so they
    /// never cancel a shift up; mirrored.
    private mutating func gearShift() {
        guard !frameTypesForBandwidth.isEmpty else { return }
        let remaining = dataToSend.count
        if frameTypePointer > 0, nakCount >= 2 {
            shiftUpDown = -1
            averageQuality = 0
            nakCount = 0
            ackCount = 0
        } else if frameTypePointer < shiftUpThresholds.count, averageQuality > Int(shiftUpThresholds[frameTypePointer]),
                  frameTypePointer < frameTypesForBandwidth.count - 1, ackCount >= 2 {
            shiftUpDown = 1
            let limits: [Int]
            if settings.tuningRange == 0 {
                limits = [64, 128, 400]
            } else if connection.sessionBandwidth == 200 {
                limits = [32, 32, 64, 216]
            } else if connection.sessionBandwidth == 500 {
                limits = [32, 32, 64, 128, 432]
            } else {
                limits = []
            }
            if frameTypePointer < limits.count, remaining <= limits[frameTypePointer] { shiftUpDown = 0 }
        } else if connection.sessionBandwidth == 1_000 || connection.sessionBandwidth == 2_000 {
            // Upstream's misplaced branch: only ever sets an already-zero shift to zero.
        }
        if shiftUpDown != 0 {
            averageQuality = 0
            nakCount = 0
            ackCount = 0
        }
    }

    private mutating func calculateOptimumLeader(reportedReceivedMs: Int) {
        connection.calculatedLeaderMs = max(160, 120 + settings.leaderLengthMs - reportedReceivedMs)
    }

    private func interFrameInterval(_ requestedMs: Int) -> Int {
        max(1_000, requestedMs + remoteLeaderMeasureMs)
    }

    /// Upstream `IRSNegotiateBW`: the ConAck to send, or ConRejBW (0x2E).
    /// Mirrors upstream's table exactly; FORCED and MAX differ only in the
    /// narrower ConReq types a MAX station will step down to.
    private mutating func negotiateBandwidth(_ conReq: UInt8) -> UInt8 {
        func accept(_ hertz: Int) -> UInt8 {
            connection.sessionBandwidth = hertz
            return [200: 0x39, 500: 0x3A, 1_000: 0x3B, 2_000: 0x3C][hertz]!
        }
        let mine = settings.arqBandwidth
        switch mine.hertz {
        case 200:
            if (0x31 ... 0x35).contains(conReq) { return accept(200) }
        case 500:
            if (0x32 ... 0x34).contains(conReq) || conReq == 0x36 { return accept(500) }
            if mine.mode == .maximum, conReq == 0x31 { return accept(200) }
        case 1_000:
            if (0x33 ... 0x34).contains(conReq) || conReq == 0x37 { return accept(1_000) }
            if mine.mode == .maximum, conReq == 0x31 { return accept(200) }
            if mine.mode == .maximum, conReq == 0x32 { return accept(500) }
        case 2_000:
            if conReq == 0x34 || conReq == 0x38 { return accept(2_000) }
            if mine.mode == .maximum, conReq == 0x31 { return accept(200) }
            if mine.mode == .maximum, conReq == 0x32 { return accept(500) }
            if mine.mode == .maximum, conReq == 0x33 { return accept(1_000) }
        default:
            break
        }
        return 0x2E
    }

    static func bandwidth(ofConAck frameType: UInt8) -> Int {
        [0x39: 200, 0x3A: 500, 0x3B: 1_000, 0x3C: 2_000][frameType] ?? 0
    }

    // MARK: Repeats (GetNextFrame / GetNextARQFrame / GetNextFECFrame)

    private mutating func nextFrame(now: TimeInterval) -> Bool {
        if settings.protocolMode == .fec || state == .fecSend {
            if state == .fecSend || state == .fecReceive || state == .disc { return nextFECFrame(now: now) }
            return false
        }
        return nextARQFrame(now: now)
    }

    private mutating func abortInternal(now: TimeInterval) -> Bool {
        aborting = true
        if state == .idle || state == .irs || state == .irsToISS { return nextARQFrame(now: now) }
        return true
    }

    private mutating func nextARQFrame(now: TimeInterval) -> Bool {
        if aborting {
            // Retire any unsent frame too (upstream 2026-11-02): clearing the
            // data alone left a control frame pending that could play in DISC.
            framePending = false
            deferred = nil
            clearDataToSend()
            setState(.disc)
            aborting = false
            repeatEnabled = false
            discRepeating = false
            return false
        }
        if cancelPendingConnection(now: now) { return false }
        if discRepeating {
            repeatCount += 1
            if repeatCount > 5 {
                host(.status("END NOT RECEIVED CLOSING ARQ SESSION WITH \(connection.remoteCallsign)"))
                discRepeating = false
                repeatEnabled = false
                clearDataToSend()
                setState(.disc)
                repeatCount = 0
                return false
            }
            return true
        }
        if state == .iss, subState == .issConReq {
            repeatCount += 1
            if repeatCount > settings.connectRequestRepeats {
                clearDataToSend()
                setState(.disc)
                repeatCount = 0
                if !connection.remoteCallsign.trimmingCharacters(in: .whitespaces).isEmpty {
                    host(.status("CONNECT TO \(connection.remoteCallsign) FAILED!"))
                    initializeConnection(now: now)
                } else {
                    host(.status("END ARQ CALL"))
                }
                return false
            }
            return true
        }
        if [.iss, .idle, .irs, .irsToISS].contains(state), now - timeoutTrip > Double(settings.arqTimeout) {
            if !timeoutTriggered {
                repeatEnabled = false
                timeoutTriggered = true
                sendTimeoutAt = now + 0.1
            }
            return false
        }
        if state == .disc, pingRepeats > 0 {
            repeatCount += 1
            if repeatCount <= pingRepeats, pingRepeating {
                lastPingSent = now
                return true
            }
            pingRepeats = 0
            pingRepeating = false
            monitor(.activity(nil))
            return false
        }
        if state == .disc {
            disconnectRequested = false
            return false
        }
        return repeatEnabled
    }

    /// Upstream `CancelPendingARQConnection` (1.0.2.9): DISCONNECT while a call is being set up.
    private mutating func cancelPendingConnection(now: TimeInterval) -> Bool {
        guard disconnectRequested, subState == .issConReq || subState == .irsConAck else { return false }
        framePending = false
        repeatEnabled = false
        discRepeating = false
        repeatCount = 0
        clearDataToSend()
        setState(.disc)
        initializeConnection(now: now)
        return true
    }

    /// Upstream `CheckForDisconnect`: starts the repeated DISC.
    private mutating func checkForDisconnect(now: TimeInterval) -> Bool {
        guard disconnectRequested else { return false }
        host(.status("INITIATING ARQ DISCONNECT"))
        sendControl(0x29, session: connection.sessionIdentifier, leaderMs: connection.calculatedLeaderMs, now: now)
        frameRepeatIntervalMs = interFrameInterval(2_000)
        repeatCount = 1
        disconnectRequested = false
        discRepeating = true
        repeatEnabled = false
        return true
    }

    private mutating func nextFECFrame(now: TimeInterval) -> Bool {
        if aborting {
            clearDataToSend()
            pingRepeats = 0
            setState(.disc)
            return false
        }
        if fecFramesSent == -1 {
            clearDataToSend()
            setState(.disc)
            return false
        }
        if dataToSend.isEmpty, fecFramesSent % (settings.fecRepeats + 1) == 0, state == .fecSend {
            fecFramesSent = 0
            clearDataToSend()
            setState(.disc)
            return false
        }
        if pingRepeats > 0, state == .disc {
            if fecFramesSent >= pingRepeats - 1 || !pingRepeating {
                fecFramesSent = 0
                pingRepeats = 0
                pingRepeating = false
                monitor(.activity(nil))
                return false
            }
            fecFramesSent += 1
            return true
        }
        guard state == .fecSend else { return false }
        if fecFramesSent == 0 {
            sendFECDataFrame(now: now, delayMs: 0)
            fecFramesSent = 1
            return framePending
        }
        if fecFramesSent % (settings.fecRepeats + 1) == 0 {
            fecFrameType ^= 1
            sendFECDataFrame(now: now, delayMs: 0)
            fecFramesSent += 1
            return framePending
        }
        if now - lastIDSent > 600 {
            sendIdentification(callsign: settings.callsign, leaderMs: 0, delayMs: 0, now: now)
            return true
        }
        fecFramesSent += 1
        return true
    }

    private mutating func sendFECDataFrame(now: TimeInterval, delayMs: Int = 0) {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: fecFrameType) else { return }
        let payload = takeFromQueue(descriptor.dataLength * descriptor.carrierCount)
        guard let encoded = try? ARDOPFrameEncoder.encode(frameType: fecFrameType, payload: payload, sessionIdentifier: connection.sessionIdentifier) else { return }
        lastDataFrameSent = fecFrameType
        sendFrame(frame(encoded, leaderMs: 0), delayMs: delayMs, now: now)
    }

    // MARK: FEC receive, monitoring, ping

    private mutating func processReceivedFECData(frameType: UInt8, data: [UInt8], decodedOK: Bool) {
        if decodedOK {
            if Int(frameType) == lastFrameIDToHost, data == lastFECDataToHost { return }
            if !failedData.isEmpty, lastFailedFrameID != Int(frameType) {
                actions.append(.data(.error, failedData))
                failedData = []
                lastFailedFrameID = -1
            }
            actions.append(.data(.fec, data))
            lastFECDataToHost = data
            lastFrameIDToHost = Int(frameType)
            if lastFailedFrameID == Int(frameType) {
                failedData = []
                lastFailedFrameID = -1
            }
        } else {
            if !failedData.isEmpty, lastFailedFrameID >= 0, lastFailedFrameID != Int(frameType) {
                actions.append(.data(.error, failedData))
                lastFrameIDToHost = lastFailedFrameID
            }
            failedData = data
            lastFailedFrameID = Int(frameType)
        }
    }

    private var lastUnconnectedConReqText = ""

    private mutating func processUnconnectedConnectRequest(frameType: UInt8, data: [UInt8]) {
        let callsigns = String(decoding: data, as: UTF8.self).split(separator: " ").map(String.init)
        guard callsigns.count >= 2, let name = ARDOPFrameCatalog.name(for: frameType) else { return }
        let display = " [\(name): \(callsigns[0]) > \(callsigns[1])] "
        if display != lastUnconnectedConReqText {
            actions.append(.data(.arq, Array(display.utf8)))
            lastUnconnectedConReqText = display
        }
    }

    private mutating func processPing(_ data: [UInt8], now: TimeInterval) {
        let fields = String(decoding: data, as: UTF8.self).split(separator: " ").map(String.init)
        guard state == .disc, fields.count >= 4 else { return }
        if isAddressedToMe(fields[1]), settings.enablePingAcknowledgement, listen {
            let encoded = ARDOPControlFrameEncoder.pingAcknowledgement(signalToNoise: Int(fields[2]) ?? 0, quality: Int(fields[3]) ?? 0)
            sendFrame(frame(encoded, leaderMs: settings.leaderLengthMs), delayMs: 0, now: now)
            host(.pingReply)
        } else {
            host(.cancelPending)
        }
    }

    private func isAddressedToMe(_ target: String) -> Bool {
        target == settings.callsign || settings.auxiliaryCallsigns.contains(target)
    }

    /// Upstream `IsCallToMe`: the session ID for a ConReq addressed to us.
    private func callToMe(_ callsigns: [String]) -> UInt8? {
        guard isAddressedToMe(callsigns[1]) else { return nil }
        return ARDOPCRC8.sessionIdentifier(calling: callsigns[0], target: callsigns[1])
    }

    // MARK: Outbound queue

    private mutating func takeFromQueue(_ count: Int) -> [UInt8] {
        guard count > 0 else {
            dataBeingSent = []
            return []
        }
        let taken = Array(dataToSend.prefix(count))
        dataToSend.removeFirst(taken.count)
        connection.bytesSent += taken.count
        dataBeingSent = taken
        host(.buffer(dataToSend.count + dataBeingSent.count))
        return taken
    }

    private mutating func restoreDataToQueue(_ data: [UInt8]) {
        guard !data.isEmpty else { return }
        dataBeingSent = []
        dataToSend = data + dataToSend
        host(.buffer(dataToSend.count))
    }

    private mutating func clearDataToSend() {
        purgedQueue = dataBeingSent.isEmpty ? dataToSend : dataBeingSent + dataToSend
        dataToSend = []
        dataBeingSent = []
        host(.buffer(0))
    }

    // MARK: State and connection

    private mutating func setState(_ newState: ARDOPProtocolState) {
        guard state != newState else { return }
        // Upstream fix adopted from 1.0.3.x (2026-10-30/31): every active ARQ
        // session ends with an empty outbound queue.  Some paths (LISTEN, the
        // pending-call timeout, a protocol-mode change) reached DISC without a
        // purge, so old data could be sent on the next connection.  Purge only
        // a non-empty queue so data already saved for RESTOREBUFFER survives.
        if newState == .disc || newState == .offline, [.iss, .irs, .irsToISS, .idle].contains(state),
           !dataToSend.isEmpty || !dataBeingSent.isEmpty {
            clearDataToSend()
        }
        state = newState
        switch newState {
        case .disc:
            disconnectRequested = false
            connected = false
            pending = false
        case .fecSend:
            initializeConnectionFields()
            lastFrameIDToHost = -1
            lastFailedFrameID = -1
            failedData = []
        case .iss, .idle:
            framePending = false
            repeatEnabled = false
        default:
            break
        }
        host(.newState(newState))
    }

    private mutating func initializeConnection(now: TimeInterval) {
        initializeConnectionFields()
    }

    private mutating func initializeConnectionFields() {
        connection = Connection()
        connection.calculatedLeaderMs = settings.leaderLengthMs
    }

    // MARK: Timers

    private mutating func runTimers(now: TimeInterval) {
        // Upstream waits up to 10 s for PTT to drop before identifying.  Fix
        // adopted from 1.0.3.x (2026-10-13): a valid reply can arrive during
        // that wait, so recheck that the timeout still applies before acting.
        if let at = sendTimeoutAt, now >= at, !isPlaying || now - at >= 10,
           !connected || now - timeoutTrip <= Double(settings.arqTimeout) {
            sendTimeoutAt = nil
            timeoutTriggered = false
        }
        if let at = sendTimeoutAt, now >= at, !isPlaying || now - at >= 10 {
            sendTimeoutAt = nil
            sendIdentification(callsign: connection.localCallsign, leaderMs: connection.calculatedLeaderMs, delayMs: defaultDelayMs, now: now)
            host(.disconnected)
            repeatEnabled = false
            sendTimeoutSecondStageAt = now + 2
        }
        if let at = sendTimeoutSecondStageAt, now >= at {
            sendTimeoutSecondStageAt = nil
            clearDataToSend()
            sendControl(0x29, session: connection.sessionIdentifier, leaderMs: connection.calculatedLeaderMs, now: now)
            frameRepeatIntervalMs = interFrameInterval(1_500)
            setState(.disc)
            timeoutTriggered = false
        }
        if let at = irsPendingTimeoutAt, now >= at {
            irsPendingTimeoutAt = nil
            host(.disconnected)
            host(.status("ARQ CONNECT REQUEST TIMEOUT FROM PROTOCOL STATE: \(state.rawValue)"))
            repeatEnabled = false
            irsPendingSecondStageAt = now + 2
        }
        if let at = irsPendingSecondStageAt, now >= at {
            irsPendingSecondStageAt = nil
            setState(.disc)
        }
        if let at = finalIDAt, now >= at {
            finalIDAt = nil
            sendIdentification(callsign: finalIDCallsign, leaderMs: 0, delayMs: 1_000, now: now)
        }
    }

    /// Upstream `Main.UpdateBusyDetector`: only in DISC; `BusyDet 0`
    /// disables it and reports BUSY FALSE every 10 s instead.
    private mutating func updateBusyDetector(_ samples: [Int32], now: TimeInterval) {
        guard state == .disc else { return }
        if busyDetector.threshold == 0 {
            if now - lastBusyStatusReport > 10 {
                monitor(.activity("Busy Det Disabled"))
                host(.busy(false))
                lastBusyStatusReport = now
            }
            return
        }
        if let busy = busyDetector.process(samples, bandwidthHz: settings.arqBandwidth.hertz, tuningRange: settings.tuningRange, now: now) {
            host(.busy(busy))
        }
    }

    // MARK: Utilities

    private mutating func host(_ event: ARDOPHostEvent) {
        actions.append(.host(event))
        switch event {
        case .newState(let newState):
            monitor(.state(newState))
            // Upstream sends "FALSE" to the status item on entering DISC, hiding it.
            if newState == .disc { monitor(.activity(nil)) }
        case .connected(let remoteCallsign, _):
            monitor(.activity("Connected " + remoteCallsign))
        case .busy(let busy):
            monitor(.busy(busy))
        default:
            break
        }
    }

    // MARK: Monitor (upstream queTNCStatus)

    private mutating func monitor(_ event: ARDOPMonitorEvent) {
        if monitorEnabled { actions.append(.monitor(event)) }
    }

    /// `lblOffset`, `lblRcvFrame`, `lblQuality` and the constellation, from
    /// the receiver's events as ProcessNewSamples and DecodeFrame set them.
    private mutating func monitorReceiverEvent(_ event: ARDOPFrameReceiver.Event) {
        let completed: (frameType: UInt8, decoded: Bool)
        switch event {
        case .leaderDetected(let offsetHz, let signalToNoise):
            monitor(.leader(offsetHz: offsetHz, signalToNoise: signalToNoise))
            return
        case .frameTypeAcquired(let frameType, _):
            if !ARDOPFrameCatalog.isShortControlFrame(frameType), let name = ARDOPFrameCatalog.name(for: frameType) {
                monitor(.receivedFrame(ARDOPMonitorFrame(name: name, phase: .receiving)))
            }
            return
        case .frameTypeRejected:
            monitor(.receivedFrame(nil))
            return
        case .frameDecoded(let frameType, _, _): completed = (frameType, true)
        case .frameFailed(let frameType, _), .frameUnsupported(let frameType): completed = (frameType, false)
        case .connectRequest(let bandwidth, _, _, _, _): completed = (bandwidth.frameType, true)
        case .ping: completed = (0x3E, true)
        case .identification: completed = (0x30, true)
        case .connectAcknowledgement(let frameType, _, _): completed = (frameType, true)
        case .pingAcknowledgement: completed = (0x3D, true)
        }
        // Upstream plots the constellation (and sets lblQuality) while
        // demodulating, before DecodeFrame posts the frame label.
        if let constellation = receiver.lastConstellation {
            monitor(.quality(Self.constellationQuality(constellation), constellation: constellation))
        }
        let name = (ARDOPFrameCatalog.name(for: completed.frameType) ?? "") + (completed.decoded ? ARDOPTransmitLabel.receivedTag(for: event) : "")
        monitor(.receivedFrame(ARDOPMonitorFrame(name: name, phase: completed.decoded ? .decoded : .failed)))
    }

    /// The figure upstream's plot routines compute from the symbols.
    static func constellationQuality(_ constellation: ARDOPConstellation) -> Int {
        switch constellation {
        case .fsk4(let tones):
            return ARDOP4FSKQuality.measure(tones) ?? 0
        case .phase(let phases, let magnitudes, let modulation):
            return ARDOPPSKQuality.measure(phases: phases, magnitudes: magnitudes, modulation: modulation)
        }
    }

    private mutating func drain() -> [ARDOPEngineAction] {
        defer { actions.removeAll(keepingCapacity: true) }
        return actions
    }

    /// Upstream `Rnd(1)`: uniform in [0, 1).  A seeded generator keeps tests repeatable.
    private mutating func randomUnit() -> Double {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(random >> 11) / Double(1 << 53)
    }
}
