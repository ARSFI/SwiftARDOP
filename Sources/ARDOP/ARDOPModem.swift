//
//  ARDOPModem.swift
//  ARDOP
//
//  Concurrency-safe façade over the protocol engine.  The host-command
//  surface MacWinlink uses (plan step 8) and the CoreAudio wiring (step 7)
//  build on this; for now it exposes the engine's core operations.
//

import ARDOPCore
import ARDOPProtocol
import Foundation

public actor ARDOPModem {
    private var engine: ARDOPARQEngine
    private let clockOrigin = Date()

    public init(settings: ARDOPEngineSettings = ARDOPEngineSettings()) {
        engine = ARDOPARQEngine(settings: settings)
    }

    private var now: TimeInterval { Date().timeIntervalSince(clockOrigin) }

    public var state: ARDOPProtocolState { engine.state }

    @discardableResult
    public func start() -> [ARDOPEngineAction] { engine.start(now: now) }

    public func connect(to target: String, repeats: Int = 5) -> [ARDOPEngineAction] {
        engine.connect(to: target, repeats: repeats, now: now)
    }

    @discardableResult
    public func disconnect() -> Bool { engine.disconnect() }

    public func abort() -> [ARDOPEngineAction] { engine.abort(now: now) }

    public func send(_ data: [UInt8]) -> [ARDOPEngineAction] { engine.send(data) }

    public func receive(_ samples: [Int32]) -> [ARDOPEngineAction] { engine.receive(samples, now: now) }

    public func tick() -> [ARDOPEngineAction] { engine.tick(now: now) }

    public func playbackFinished() -> [ARDOPEngineAction] { engine.playbackFinished(now: now) }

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
