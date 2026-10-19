//
//  ARDOPARQSession.swift
//  ARDOPProtocol
//

import ARDOPCore

/// Typed host commands for the classic ARQ session state machine.
public enum ARDOPSessionCommand: Sendable, Equatable {
    case start
    case beginConnect
    case connectAccepted
    case receiveTurn
    case sendTurn
    case beginDisconnect
    case disconnected
}

/// Actor-owned host-visible ARQ state transitions.
/// Frame exchange and retry timing are added as demodulation becomes available.
public actor ARDOPARQSession {
    public private(set) var state: ARDOPProtocolState = .offline

    public init() {}

    @discardableResult
    public func apply(_ command: ARDOPSessionCommand) -> ARDOPProtocolState {
        switch (state, command) {
        case (.offline, .start): state = .disc
        case (.disc, .beginConnect): state = .connecting
        case (.connecting, .connectAccepted): state = .iss
        case (.iss, .receiveTurn): state = .irs
        case (.irs, .sendTurn): state = .irsToISS
        case (.irsToISS, .sendTurn): state = .iss
        case (.disc, .beginDisconnect), (.iss, .beginDisconnect), (.irs, .beginDisconnect), (.connecting, .beginDisconnect): state = .disconnecting
        case (.disconnecting, .disconnected): state = .disc
        default: break
        }
        return state
    }
}
