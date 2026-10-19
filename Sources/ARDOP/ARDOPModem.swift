//
//  ARDOPModem.swift
//  ARDOP
//

import ARDOPProtocol

/// Concurrency-safe public façade for a classic ARDOP modem session.
public actor ARDOPModem {
    private let session = ARDOPARQSession()

    public init() {}

    public var state: ARDOPProtocolState {
        get async { await session.state }
    }

    @discardableResult
    public func start() async -> ARDOPProtocolState {
        await session.apply(.start)
    }

    @discardableResult
    public func beginConnect() async -> ARDOPProtocolState {
        await session.apply(.beginConnect)
    }

    @discardableResult
    public func acceptConnect() async -> ARDOPProtocolState {
        await session.apply(.connectAccepted)
    }

    @discardableResult
    public func disconnect() async -> ARDOPProtocolState {
        _ = await session.apply(.beginDisconnect)
        return await session.apply(.disconnected)
    }

    /// Prepares a classic FSK frame for delivery to an audio output implementation.
    public func prepareTransmission(
        frameType: UInt8,
        payload: [UInt8],
        sessionIdentifier: UInt8,
        leaderSymbols: Int = 0
    ) throws -> ARDOPTransmission {
        try ARDOPTransmitter.prepare(
            frameType: frameType,
            payload: payload,
            sessionIdentifier: sessionIdentifier,
            leaderSymbols: leaderSymbols
        )
    }

    /// Decodes a synchronized classic FSK frame supplied by an audio input implementation.
    public func decodeSynchronizedFSK(
        _ samples: [Int32],
        sessionIdentifier: UInt8
    ) throws -> ARDOPDecodedFrame {
        try ARDOPReceiver.decodeSynchronizedFSK(samples, sessionIdentifier: sessionIdentifier)
    }

    /// Finds the first classic data-frame identifier in a modem-rate capture buffer.
    public func firstFSKFrame(
        in samples: [Int32],
        sessionIdentifier: UInt8,
        sampleStride: Int = 1
    ) -> ARDOPFSKFrameAcquisition.Match? {
        ARDOPReceiver.firstFSKFrame(
            in: samples,
            sessionIdentifier: sessionIdentifier,
            sampleStride: sampleStride
        )
    }

    /// Acquires and decodes the first complete classic FSK frame in a capture buffer.
    public func decodeFirstFSKFrame(
        in samples: [Int32],
        sessionIdentifier: UInt8,
        sampleStride: Int = 1
    ) throws -> ARDOPDecodedFrame? {
        try ARDOPReceiver.decodeFirstFSKFrame(
            in: samples,
            sessionIdentifier: sessionIdentifier,
            sampleStride: sampleStride
        )
    }
}
