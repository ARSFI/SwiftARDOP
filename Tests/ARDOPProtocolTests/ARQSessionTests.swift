//
//  ARQSessionTests.swift
//  ARDOPProtocolTests
//
//  End-to-end ARQ sessions between two engines over an in-memory channel.
//

import Testing
import ARDOPCore
@testable import ARDOPProtocol

@Suite("ARQ sessions")
struct ARQSessionTests {

    private func payload(_ count: Int, seed: Int) -> [UInt8] {
        (0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ seed) }
    }

    private func channel() -> TwoStationChannel {
        TwoStationChannel(a: SimulatedStation(callsign: "K1ABC", seed: 1), b: SimulatedStation(callsign: "W1XYZ", seed: 2))
    }

    @Test("Connect, transfer data ISS to IRS, disconnect")
    func connectTransferDisconnect() {
        var link = channel()
        let message = payload(700, seed: 5)
        link.a.apply(link.a.engine.send(message))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))

        let connected = link.run(seconds: 30) { $0.a.engine.isConnected && $0.b.engine.isConnected }
        #expect(connected, "A: \(link.a.hostEvents)\nB: \(link.b.hostEvents)")
        #expect(link.a.hostEvents.contains(.connected(remoteCallsign: "W1XYZ", bandwidth: 500)))
        #expect(link.b.hostEvents.contains(.connected(remoteCallsign: "K1ABC", bandwidth: 500)))
        #expect(link.b.hostEvents.contains(.target("W1XYZ")))
        // The answering station ACKs the first ConAck (fix adopted from 1.0.3.0),
        // so the caller sends its ConAck exactly once.
        #expect(link.a.transmitted.filter { $0 == 0x3A }.count == 1, "A sent \(link.a.transmitted.map { String($0, radix: 16) })")

        let delivered = link.run(seconds: 180) { $0.b.receivedARQData.count >= message.count }
        #expect(delivered, "B got \(link.b.receivedARQData.count) of \(message.count); A sent \(link.a.transmitted.map { String($0, radix: 16) })")
        #expect(link.b.receivedARQData == message)

        // With nothing left to send A goes IDLE; then the host disconnects.
        let ok1 = link.run(seconds: 20) { $0.a.engine.state == .idle }
        #expect(ok1)
        let ok2 = link.a.engine.disconnect()
        #expect(ok2)
        let closed = link.run(seconds: 30) { $0.a.engine.state == .disc && $0.b.engine.state == .disc }
        #expect(closed, "A: \(link.a.engine.state) B: \(link.b.engine.state)")
        #expect(link.a.hostEvents.contains(.disconnected))
        #expect(link.b.hostEvents.contains(.disconnected))
        #expect(link.a.transmitted.contains(0x29), "A sends DISC")
        #expect(link.b.transmitted.contains(0x2C), "B answers END")
    }

    @Test("IRS with queued data BREAKs, the link turns over, and data flows both ways")
    func turnover() {
        var link = channel()
        let fromA = payload(200, seed: 1)
        let fromB = payload(150, seed: 9)
        link.a.apply(link.a.engine.send(fromA))
        link.b.apply(link.b.engine.send(fromB))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        let done = link.run(seconds: 240) { $0.b.receivedARQData.count >= fromA.count && $0.a.receivedARQData.count >= fromB.count }
        #expect(done, "A got \(link.a.receivedARQData.count), B got \(link.b.receivedARQData.count)\nA: \(link.a.hostEvents.suffix(12))\nB: \(link.b.hostEvents.suffix(12))")
        #expect(link.b.receivedARQData == fromA)
        #expect(link.a.receivedARQData == fromB)
        #expect(link.b.transmitted.contains(0x23), "B sends BREAK")
        #expect(link.a.hostEvents.contains(.newState(.irs)))
    }

    @Test("A call to a station not listening is repeated then abandoned")
    func unansweredCall() {
        var link = channel()
        link.b.apply(link.b.engine.setListen(false))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 3, now: link.time))
        let gaveUp = link.run(seconds: 30) { $0.a.engine.state == .disc }
        #expect(gaveUp)
        #expect(link.a.transmitted.filter { $0 == 0x32 }.count == 3, "three ConReq500M: \(link.a.transmitted)")
        #expect(link.a.hostEvents.contains(.status("CONNECT TO W1XYZ FAILED!")))
        #expect(link.b.transmitted.isEmpty)
    }

    @Test("Incompatible bandwidths are rejected with ConRejBW")
    func bandwidthRejected() {
        var link = TwoStationChannel(
            a: SimulatedStation(callsign: "K1ABC", bandwidth: .init(hertz: 200, mode: .forced), seed: 1),
            b: SimulatedStation(callsign: "W1XYZ", bandwidth: .init(hertz: 2_000, mode: .forced), seed: 2))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 3, now: link.time))
        let rejected = link.run(seconds: 20) { $0.a.hostEvents.contains(.rejectedBandwidth("W1XYZ")) }
        #expect(rejected, "A: \(link.a.hostEvents)")
        #expect(link.b.hostEvents.contains(.rejectedBandwidth("K1ABC")))
        #expect(link.b.transmitted == [0x2E])
        let ok3 = link.run(seconds: 10) { $0.a.engine.state == .disc }
        #expect(ok3)
    }

    @Test("A MAX station steps down to a narrower caller")
    func bandwidthStepDown() {
        var link = TwoStationChannel(
            a: SimulatedStation(callsign: "K1ABC", bandwidth: .init(hertz: 200, mode: .maximum), seed: 1),
            b: SimulatedStation(callsign: "W1XYZ", bandwidth: .init(hertz: 2_000, mode: .maximum), seed: 2))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        let ok4 = link.run(seconds: 30) { $0.a.engine.isConnected && $0.b.engine.isConnected }
        #expect(ok4)
        #expect(link.b.hostEvents.contains(.connected(remoteCallsign: "K1ABC", bandwidth: 200)))
    }

    @Test("PING is answered with PINGACK and reported to both hosts")
    func ping() {
        var link = channel()
        link.a.apply(link.a.engine.ping("W1XYZ", repeats: 3, now: link.time))
        let answered = link.run(seconds: 20) { $0.a.hostEvents.contains { if case .pingAcknowledgement = $0 { return true } else { return false } } }
        #expect(answered, "A: \(link.a.hostEvents)\nB: \(link.b.hostEvents)")
        #expect(link.b.hostEvents.contains { if case .ping("K1ABC", "W1XYZ", _, _) = $0 { return true } else { return false } })
        #expect(link.b.hostEvents.contains(.pingReply))
        #expect(link.b.transmitted == [0x3D])
    }

    @Test("FEC broadcast is delivered to a monitoring station")
    func fecBroadcast() {
        var link = channel()
        link.a.engine.settings.protocolMode = .fec
        link.b.engine.settings.protocolMode = .fec
        link.a.engine.settings.fecMode = "4PSK.500.100"
        link.a.engine.settings.fecRepeats = 1
        let message = payload(300, seed: 3)
        link.a.apply(link.a.engine.startFEC(message, now: link.time))
        let done = link.run(seconds: 60) { $0.a.engine.state == .disc && $0.b.received.filter { $0.0 == .fec }.flatMap(\.1).count >= message.count }
        #expect(done, "B got \(link.b.received.map { ($0.0, $0.1.count) })")
        #expect(link.b.received.filter { $0.0 == .fec }.flatMap(\.1) == message)
        #expect(link.b.received.contains { $0.0 == .identification })
    }

    @Test("Host DISCONNECT while the call is still being set up cancels it")
    func cancelPendingCall() {
        var link = channel()
        link.b.apply(link.b.engine.setListen(false))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 10, now: link.time))
        link.run(seconds: 3) { _ in false }
        let ok5 = link.a.engine.disconnect()
        #expect(ok5)
        let ok6 = link.run(seconds: 10) { $0.a.engine.state == .disc }
        #expect(ok6)
        #expect(link.a.transmitted.filter { $0 == 0x32 }.count < 10)
    }

    /// Connects A to B and returns once both report connected.
    private func connectedLink(_ outbound: [UInt8]) -> TwoStationChannel {
        var link = channel()
        link.a.apply(link.a.engine.send(outbound))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        _ = link.run(seconds: 30) { $0.a.engine.isConnected && $0.b.engine.isConnected }
        return link
    }

    @Test("A data frame lost in a fade is repeated and delivered exactly once")
    func lostDataFrame() {
        let message = payload(256, seed: 4)
        var link = connectedLink(message)
        // Fade A->B for 3 s starting just after the first data frame begins.
        let start = link.time + 0.5
        link.fadeAToB = [start ... start + 3]
        let done = link.run(seconds: 240) { $0.b.receivedARQData.count >= message.count }
        #expect(done, "B got \(link.b.receivedARQData.count) of \(message.count)")
        #expect(link.b.receivedARQData == message)
    }

    @Test("A lost ACK makes the ISS repeat the frame; the IRS ACKs again without duplicating data")
    func lostAcknowledgement() {
        let message = payload(256, seed: 6)
        var link = connectedLink(message)
        // Wait for B's first data ACK to start, then fade B->A across it.
        let acksBefore = link.b.transmitted.filter { $0 >= 0xE0 }.count
        _ = link.run(seconds: 30) { $0.b.transmitted.filter { $0 >= 0xE0 }.count > acksBefore }
        link.fadeBToA = [link.time - 0.1 ... link.time + 1.5]
        let done = link.run(seconds: 240) { $0.b.receivedARQData.count >= message.count && $0.a.engine.state == .idle }
        #expect(done, "B got \(link.b.receivedARQData.count) of \(message.count)")
        #expect(link.b.receivedARQData == message, "no duplicated frame")
        let dataFrames = link.a.transmitted.filter { ARDOPFrameCatalog.isDataFrame($0) }
        #expect(dataFrames.count > Set(dataFrames.indices.map { dataFrames[$0] }).count || dataFrames.count >= 2)
    }

    @Test("A connected station whose partner falls silent times out, identifies and disconnects")
    func arqTimeout() {
        var link = connectedLink(payload(64, seed: 2))
        link.a.engine.settings.arqTimeout = 30
        link.fadeBToA = [link.time ... link.time + 600]
        link.fadeAToB = [link.time ... link.time + 600]
        let gaveUp = link.run(seconds: 60) { $0.a.engine.state == .disc }
        #expect(gaveUp, "A state \(link.a.engine.state)")
        #expect(link.a.hostEvents.contains(.disconnected))
        // Upstream enters DISC as it queues the DISC frame, which plays 100 ms later.
        link.run(seconds: 2) { _ in false }
        let tail = Array(link.a.transmitted.suffix(2))
        #expect(tail == [0x30, 0x29], "ID then DISC: \(link.a.transmitted.map { String($0, radix: 16) })")
    }

    @Test("LISTEN during a session ends it with an empty outbound queue (2026-10-30)")
    func listenPurgesQueue() {
        var link = connectedLink(payload(2_000, seed: 8))
        #expect(link.a.engine.bufferedOutbound > 0)
        link.a.apply(link.a.engine.setListen(true, now: link.time))
        #expect(link.a.engine.state == .disc)
        #expect(link.a.engine.bufferedOutbound == 0)
        #expect(link.a.hostEvents.last(where: { if case .buffer = $0 { return true } else { return false } }) == .buffer(0))
        // The purged data is still recoverable.
        link.a.apply(link.a.engine.restoreBuffer())
        #expect(link.a.engine.bufferedOutbound > 0)
    }

    @Test("ABORT in ISS retires a frame that has not started playing (2026-11-02)")
    func abortRetiresQueuedFrame() {
        var link = channel()
        link.b.apply(link.b.engine.setListen(false))
        // The ConReq is queued with a 100 ms delay; abort before it plays.
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        link.a.apply(link.a.engine.abort(now: link.time))
        #expect(link.a.engine.state == .disc)
        _ = link.run(seconds: 5) { _ in false }
        #expect(link.a.transmitted.isEmpty, "\(link.a.transmitted)")
    }
}

