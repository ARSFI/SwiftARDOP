//
//  ARDOPModem.swift
//  ARDOP
//
//  Concurrency-safe modem: the protocol engine driven by CoreAudio.  A
//  50 ms loop feeds captured audio to the engine, reports playback
//  completion, runs the engine's timers, and turns its transmit actions
//  into audio at the configured drive level.  Host events, received data
//  and PTT changes are published on `events`.
//
//  Upstream equivalent: Main.vb's capture handler and 100 ms MainPoll
//  (ARDOP_Win 1.0.2.9), with PTT keyed before playback and released when
//  playback completes, as `KeyPTT` is there.  The full host-command surface
//  MacWinlink uses arrives with plan step 8.
//

import ARDOPAudio
import ARDOPCore
import ARDOPProtocol
import Foundation

public enum ARDOPModemEvent: Sendable, Equatable {
    case host(ARDOPHostEvent)
    case data(ARDOPDataTag, [UInt8])
    /// Key (true) or release (false) the transmitter.
    case ptt(Bool)
}

public actor ARDOPModem {
    private var engine: ARDOPARQEngine
    private var audio: ARDOPModemAudio?
    private var loop: Task<Void, Never>?
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant
    private let continuation: AsyncStream<ARDOPModemEvent>.Continuation

    /// Host events, received data and PTT changes, in order.
    public nonisolated let events: AsyncStream<ARDOPModemEvent>

    /// Diagnostic tap: every block of 12 kHz capture, including audio heard
    /// while transmitting (which the engine discards).
    private var captureTap: (@Sendable ([Int32]) -> Void)?

    public func setCaptureTap(_ tap: (@Sendable ([Int32]) -> Void)?) {
        captureTap = tap
    }

    public init(settings: ARDOPEngineSettings = ARDOPEngineSettings()) {
        engine = ARDOPARQEngine(settings: settings, randomSeed: UInt64.random(in: 1 ... .max))
        origin = ContinuousClock().now
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    private var now: TimeInterval {
        let elapsed = origin.duration(to: clock.now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    public var state: ARDOPProtocolState { engine.state }
    public var settings: ARDOPEngineSettings { engine.settings }

    public func updateSettings(_ change: (inout ARDOPEngineSettings) -> Void) {
        change(&engine.settings)
    }

    /// ARDOP_Win drive level, 0…100.
    public var driveLevel: Int {
        get { audio?.driveLevel ?? ARDOPAudio.defaultDriveLevel }
    }

    public func setDriveLevel(_ level: Int) {
        audio?.driveLevel = max(0, min(100, level))
    }

    // MARK: Lifecycle

    /// Opens the sound devices (by CoreAudio UID), starts the engine and the loop.
    public func start(captureDeviceUID: String, playbackDeviceUID: String, driveLevel: Int = ARDOPAudio.defaultDriveLevel) throws {
        stop()
        let audio = try ARDOPModemAudio(captureDeviceUID: captureDeviceUID, playbackDeviceUID: playbackDeviceUID)
        audio.driveLevel = driveLevel
        try audio.start()
        self.audio = audio
        handle(engine.start(now: now))
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Starts the engine without audio (tests and file-driven tools).
    @discardableResult
    public func start() -> [ARDOPEngineAction] {
        let actions = engine.start(now: now)
        handle(actions)
        return actions
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        if audio?.isPlaying == true { continuation.yield(.ptt(false)) }
        audio?.stop()
        audio = nil
    }

    // MARK: Host operations

    public func connect(to target: String, repeats: Int = 5) {
        handle(engine.connect(to: target, repeats: repeats, now: now))
    }

    @discardableResult
    public func disconnect() -> Bool { engine.disconnect() }

    public func abort() { handle(engine.abort(now: now)) }

    public func send(_ data: [UInt8]) { handle(engine.send(data)) }

    public func setListen(_ listen: Bool) { handle(engine.setListen(listen, now: now)) }

    public func ping(_ target: String, repeats: Int) { handle(engine.ping(target, repeats: repeats, now: now)) }

    public func requestBreak() { engine.requestBreak() }

    /// Peak input since the last call, 0…1 of full scale.
    public func takeInputPeak() -> Float { audio?.takeInputPeak() ?? 0 }

    // MARK: Loop

    private func poll() {
        guard let audio else { return }
        let captured = audio.readCaptured()
        if !captured.isEmpty {
            captureTap?(captured)
            handle(engine.receive(captured, now: now))
        }
        if audio.playbackCompleted() {
            continuation.yield(.ptt(false))
            handle(engine.playbackFinished(now: now))
        }
        handle(engine.tick(now: now))
    }

    private func handle(_ actions: [ARDOPEngineAction]) {
        for action in actions {
            switch action {
            case .transmit(let frame):
                guard let audio, let transmission = try? ARDOPTransmitter.prepare(encodedFrame: frame.encoded, leaderSymbols: frame.leaderSymbols) else {
                    // No audio (or an unencodable frame): complete at once so the engine does not stall.
                    handle(engine.playbackFinished(now: now))
                    continue
                }
                continuation.yield(.ptt(true))
                audio.play(transmission.samples)
            case .host(let event):
                continuation.yield(.host(event))
            case .data(let tag, let bytes):
                continuation.yield(.data(tag, bytes))
            }
        }
    }

    /// Prepares a classic frame waveform for an audio output implementation.
    public func prepareTransmission(
        frameType: UInt8,
        payload: [UInt8],
        sessionIdentifier: UInt8,
        leaderSymbols: Int = 0
    ) throws -> ARDOPTransmission {
        try ARDOPTransmitter.prepare(frameType: frameType, payload: payload, sessionIdentifier: sessionIdentifier, leaderSymbols: leaderSymbols)
    }
}
