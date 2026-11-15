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

/// ARDOP protocol states (upstream `Globals.ProtocolState`).
///
/// `rawValue` is upstream's enum name; `hostName` is what upstream sends in
/// `NEWSTATE`, which is that name upper-cased (so `IRStoISS` is reported as
/// `IRSTOISS`).
public enum ARDOPProtocolState: String, Sendable, CaseIterable {
    case offline = "OFFLINE"
    case disc = "DISC"
    case iss = "ISS"
    case irs = "IRS"
    case idle = "IDLE"
    case irsToISS = "IRStoISS"
    case fecSend = "FECSend"
    case fecReceive = "FECRcv"

    public var hostName: String { rawValue.uppercased() }
}
