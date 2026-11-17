//
//  ARDOPModem.swift
//  ARDOP
//
//  Concurrency-safe modem: the protocol engine driven by CoreAudio.  A
//  50 ms loop feeds captured audio to the engine, reports playback
//  completion, runs the engine's timers, and turns its transmit actions
//  into audio at the configured drive level.  Host events, received data
//  and PTT changes are published on `events`; what ARDOP_Win's main window
//  would show is published on `monitorEvents()` streams.
//
//  Upstream equivalent: Main.vb's capture handler and 100 ms MainPoll
//  (ARDOP_Win 1.0.2.9), with PTT keyed before playback and released when
//  playback completes, as `KeyPTT` is there.  Host commands go through
//  `ARDOPHostInterface`.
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
    private var audio: (any ARDOPAudioPort)?
    /// A port supplied with `start(audio:)`; `CODEC TRUE` restarts it instead of opening CoreAudio devices.
    private var injectedAudio: (any ARDOPAudioPort)?
    private var loop: Task<Void, Never>?
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant
    private let continuation: AsyncStream<ARDOPModemEvent>.Continuation

    /// Host events, received data and PTT changes, in order.
    public nonisolated let events: AsyncStream<ARDOPModemEvent>

    // MARK: Monitor

    private var monitors: [UUID: AsyncStream<ARDOPMonitorEvent>.Continuation] = [:]
    private var analyzer = ARDOPMonitorAnalyzer()

    /// What ARDOP_Win's main window shows (state, offset, frame labels,
    /// quality and constellation, status item, spectrum, receive level).
    /// Each call returns a new stream; the modem computes the audio-side
    /// values only while at least one stream is open.  The current state
    /// is delivered first.
    public func monitorEvents() -> AsyncStream<ARDOPMonitorEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: ARDOPMonitorEvent.self, bufferingPolicy: .bufferingNewest(256))
        let id = UUID()
        monitors[id] = continuation
        engine.monitorEnabled = true
        continuation.yield(.state(engine.state))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeMonitor(id) }
        }
        return stream
    }

    private func removeMonitor(_ id: UUID) {
        monitors[id] = nil
        if monitors.isEmpty {
            engine.monitorEnabled = false
            analyzer = ARDOPMonitorAnalyzer()
        }
    }

    public var hasMonitors: Bool { !monitors.isEmpty }

    private func publish(_ event: ARDOPMonitorEvent) {
        for continuation in monitors.values { continuation.yield(event) }
    }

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
    public var driveLevel: Int { audio?.driveLevel ?? pendingDriveLevel }

    public func setDriveLevel(_ level: Int) {
        pendingDriveLevel = max(0, min(100, level))
        audio?.driveLevel = pendingDriveLevel
    }

    public var isListening: Bool { engine.listen }
    public var isMonitoring: Bool { engine.monitor }
    public var bufferedOutbound: Int { engine.bufferedOutbound }

    public func setMonitor(_ monitor: Bool) { engine.monitor = monitor }

    /// `BUSYDET` threshold, 0 (off) to 10.
    public var busyThreshold: Int { engine.busyDetector.threshold }
    public func setBusyThreshold(_ value: Int) { engine.busyDetector.threshold = max(0, min(10, value)) }

    public func setProtocolMode(_ mode: ARDOPProtocolMode) { handle(engine.setProtocolMode(mode)) }
    public func sendIdentification() { handle(engine.sendIdentification(now: now)) }
    public func twoToneTest() { handle(engine.twoToneTest(now: now)) }
    public func startFEC() { handle(engine.startFEC(now: now)) }
    public func purgeBuffer() { handle(engine.purgeBuffer()) }
    public func restoreBuffer() { handle(engine.restoreBuffer()) }

    // MARK: Lifecycle

    /// Capture and playback devices for `startAudio()` (`CAPTURE` / `PLAYBACK`):
    /// a CoreAudio UID or a device name.
    public private(set) var captureDevice = ""
    public private(set) var playbackDevice = ""
    private var pendingDriveLevel = ARDOPAudio.defaultDriveLevel

    public var isAudioRunning: Bool { audio != nil }

    /// Sets the devices `startAudio()` opens: a CoreAudio UID or name, or
    /// empty for the system default at the time audio starts.
    public func setDevices(capture: String? = nil, playback: String? = nil) {
        if let capture { captureDevice = capture }
        if let playback { playbackDevice = playback }
    }

    /// Resolves a UID or name to a device UID; empty means the system's
    /// current default device (`input` selects which).
    nonisolated static func resolveDevice(_ text: String, input: Bool) -> String? {
        if text.isEmpty { return (input ? ARDOPAudioDevices.defaultInput() : ARDOPAudioDevices.defaultOutput())?.uid }
        if let device = ARDOPAudioDevices.device(uid: text) { return device.uid }
        let devices = ARDOPAudioDevices.all()
        if let device = devices.first(where: { $0.uid.caseInsensitiveCompare(text) == .orderedSame }) { return device.uid }
        return devices.first(where: { $0.name.caseInsensitiveCompare(text) == .orderedSame })?.uid
    }

    /// `CODEC TRUE`: opens the configured devices (or restarts a port given
    /// to `start(audio:)`) and starts the loop.
    public func startAudio() throws {
        if let injectedAudio {
            try start(audio: injectedAudio)
            return
        }
        guard let capture = Self.resolveDevice(captureDevice, input: true) else { throw ARDOPAudioDevices.Error.notFound(captureDevice) }
        guard let playback = Self.resolveDevice(playbackDevice, input: false) else { throw ARDOPAudioDevices.Error.notFound(playbackDevice) }
        // Open the resolved devices but keep the configured strings, so an
        // empty (system default) setting follows the default next time.
        let configured = (captureDevice, playbackDevice)
        try start(captureDeviceUID: capture, playbackDeviceUID: playback, driveLevel: pendingDriveLevel)
        (captureDevice, playbackDevice) = configured
    }

    /// Opens the sound devices (by CoreAudio UID), starts the engine and the loop.
    public func start(captureDeviceUID: String, playbackDeviceUID: String, driveLevel: Int = ARDOPAudio.defaultDriveLevel) throws {
        stop()
        injectedAudio = nil
        pendingDriveLevel = driveLevel
        let audio = try ARDOPModemAudio(captureDeviceUID: captureDeviceUID, playbackDeviceUID: playbackDeviceUID)
        captureDevice = captureDevice.isEmpty ? captureDeviceUID : captureDevice
        playbackDevice = playbackDevice.isEmpty ? playbackDeviceUID : playbackDevice
        try run(audio)
    }

    /// Runs the modem on any audio port — an `ARDOPLoopbackChannel` port for
    /// tests or in-app simulation, or a host's own audio path.  Later
    /// `CODEC TRUE` / `CODEC FALSE` restart and stop this port.
    public func start(audio port: any ARDOPAudioPort) throws {
        stop()
        injectedAudio = port
        try run(port)
    }

    private func run(_ audio: any ARDOPAudioPort) throws {
        audio.driveLevel = pendingDriveLevel
        try audio.start()
        self.audio = audio
        if engine.state == .offline { handle(engine.start(now: now)) }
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
        if audio?.isPlaying == true {
            continuation.yield(.ptt(false))
            handle(engine.playbackFinished(now: now))
        }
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
            if !monitors.isEmpty {
                let settings = engine.settings
                for event in analyzer.process(captured, playing: audio.isPlaying, bandwidthHz: settings.arqBandwidth.hertz,
                                              tuningRange: settings.tuningRange, tuningLines: engine.spectrumTuningLines) {
                    publish(event)
                }
            }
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
                guard let audio, let samples = try? ARDOPTransmitter.waveform(for: frame, trailerLengthMs: engine.settings.trailerLengthMs) else {
                    // No audio (or an unencodable frame): complete at once so the engine does not stall.
                    handle(engine.playbackFinished(now: now))
                    continue
                }
                continuation.yield(.ptt(true))
                audio.play(samples)
            case .host(let event):
                continuation.yield(.host(event))
            case .data(let tag, let bytes):
                continuation.yield(.data(tag, bytes))
            case .monitor(let event):
                publish(event)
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
