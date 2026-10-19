//
//  ARDOPProtocol.swift
//  ARDOPProtocol
//
//  ARQ connection state machine, session handling and busy-channel
//  detection, built on ARDOPCore frames.
//
//  Upstream: ARDOP_Win/ARDOPprotocol.vb, BusyDetector.vb (classic core);
//  later Negotiation.vb, ReliableSession.vb, RateFeedback.vb,
//  CoherentOfdm.vb, OfdmFrame.vb once the negotiated modes are frozen.
//

import ARDOPCore

/// ARQ protocol states, matching ARDOP's host-visible `NEWSTATE` values.
public enum ARDOPProtocolState: String, Sendable, CaseIterable {
    case offline = "OFFLINE"
    case disc = "DISC"
    case iss = "ISS"
    case irs = "IRS"
    case idle = "IDLE"
    case irsToISS = "IRStoISS"
    case connecting = "CONNECTING"
    case disconnecting = "DISCONNECTING"
}
