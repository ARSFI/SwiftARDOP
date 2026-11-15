//
//  ARDOPProtocolTests.swift
//  ARDOPProtocolTests
//

import Testing
@testable import ARDOPProtocol

@Suite("ARDOPProtocol")
struct ARDOPProtocolTests {

    @Test("Protocol states use upstream names and NEWSTATE reports them upper-cased")
    func stateNames() {
        #expect(ARDOPProtocolState.disc.hostName == "DISC")
        #expect(ARDOPProtocolState.irsToISS.rawValue == "IRStoISS")
        #expect(ARDOPProtocolState.irsToISS.hostName == "IRSTOISS")
        #expect(ARDOPHostEvent.newState(.fecReceive).hostText == "NEWSTATE FECRCV")
        #expect(ARDOPHostEvent.connected(remoteCallsign: "W1XYZ", bandwidth: 500).hostText == "CONNECTED W1XYZ 500")
    }

    @Test("ID frame grid squares are presented as upstream formats them")
    func gridSquareFormatting() {
        #expect(ARDOPARQEngine.formatGridSquare("FM19AB") == "[FM19ab]")
        #expect(ARDOPARQEngine.formatGridSquare("FM19AB12") == "[FM19ab12]")
        #expect(ARDOPARQEngine.formatGridSquare("FM19") == "[FM19]")
    }
}
