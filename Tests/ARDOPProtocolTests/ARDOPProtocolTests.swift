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
}
