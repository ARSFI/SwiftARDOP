//
//  ARDOP.swift
//  ARDOP
//
//  Public API that MacWinlink imports.  The `ARDOPModem` actor (to come)
//  replaces ardopcf's TCP host interface with a Swift API that keeps the
//  same semantics — initialize, ARQ call, disconnect, send / receive,
//  state and PTT events — so MacWinlink's ARDOPTransport can switch over.
//
//  Upstream: ARDOP_Win/HostInterfaceNoIPWorks.vb (behaviour, not the TCP
//  transport).
//

@_exported import ARDOPCore
@_exported import ARDOPProtocol

/// Package identity and upstream sync point.
public enum ARDOP {
    /// ARSFI/ARDOP commit this port is synced to.  Keep in step with
    /// PORTING.md.
    public static let upstreamCommit = "bc11cb3"
    /// Reported by the host VERSION command: the ARDOP_Win release this
    /// port follows, then the port's own revision.
    public static let version = "1.0.2.9-swift.1"
}
