//
//  ARDOPProtocolTests.swift
//  ARDOPProtocolTests
//

import Testing
@testable import ARDOPProtocol

@Suite("ARDOPProtocol")
struct ARDOPProtocolTests {

    @Test("Protocol states use ARDOP's host-visible names")
    func stateNames() {
        #expect(ARDOPProtocolState.disc.rawValue == "DISC")
        #expect(ARDOPProtocolState.irsToISS.rawValue == "IRStoISS")
    }

    @Test("ARQ session exposes classic host-visible transitions")
    func sessionTransitions() async {
        let session = ARDOPARQSession()
        #expect(await session.apply(.start) == .disc)
        #expect(await session.apply(.beginConnect) == .connecting)
        #expect(await session.apply(.connectAccepted) == .iss)
        #expect(await session.apply(.receiveTurn) == .irs)
        #expect(await session.apply(.sendTurn) == .irsToISS)
        #expect(await session.apply(.sendTurn) == .iss)
        #expect(await session.apply(.beginDisconnect) == .disconnecting)
        #expect(await session.apply(.disconnected) == .disc)
    }
}
