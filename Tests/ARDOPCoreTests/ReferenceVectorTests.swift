//
//  ReferenceVectorTests.swift
//  ARDOPCoreTests
//
//  Every recorded ardopcf capture must decode through the streaming receiver
//  with the payload ardopcf logged.  ardopcf is the interim reference until
//  ARDOP_Win captures are available (see Vectors/README.md).
//

import Foundation
import Testing
@testable import ARDOPCore

@Suite("Reference vectors")
struct ReferenceVectorTests {

    static let ardopcfVectors = [
        "4FSK_200_50S_E", "4FSK_200_50S_O",
        "4FSK_500_100S_E", "4FSK_500_100S_O",
        "4FSK_500_100_E", "4FSK_500_100_O",
        "4FSK_2000_600S_E", "4FSK_2000_600S_O",
        "4FSK_2000_600_E", "4FSK_2000_600_O",
    ]

    @Test("ardopcf captures decode through the streaming receiver", arguments: ardopcfVectors)
    func streamingDecode(name: String) throws {
        let vector = try ReferenceVector.load(name)
        // Captures end at the last data sample; live audio would continue.
        let capture = vector.samples + [Int32](repeating: 0, count: 12_000)
        var receiver = ARDOPFrameReceiver()
        var events: [ARDOPFrameReceiver.Event] = []
        var index = 0
        while index < capture.count {
            let end = min(index + 1_200, capture.count)
            events += receiver.process(Array(capture[index ..< end]))
            index = end
        }

        guard case .leaderDetected(let offset, let signalToNoise)? = events.first else {
            Issue.record("\(name): no leader detected: \(events)")
            return
        }
        #expect(abs(offset) < 1, "\(name): offset \(offset)")
        #expect(signalToNoise > 15, "\(name): S:N \(signalToNoise)")
        #expect(events.contains { if case .frameTypeAcquired(vector.metadata.frameType, _) = $0 { return true } else { return false } }, "\(name): \(events)")
        let decoded = events.compactMap { event -> (payload: [UInt8], quality: Int)? in
            if case .frameDecoded(vector.metadata.frameType, let payload, let quality) = event { return (payload, quality) }
            return nil
        }.first
        let result = try #require(decoded, "\(name): not decoded: \(events)")
        #expect(result.payload == vector.payload, "\(name): payload mismatch")
        // 600 baud through ardopcf's 2000 Hz transmit filter scores lower than the narrow modes.
        let minimumQuality = vector.metadata.frameName.contains("600") ? 70 : 90
        #expect(result.quality >= minimumQuality, "\(name): quality \(result.quality)")
    }

    @Test("ardopcf captures also decode with exhaustive acquisition", arguments: ["4FSK_200_50S_E", "4FSK_500_100_O", "4FSK_2000_600S_E"])
    func exhaustiveDecode(name: String) throws {
        let vector = try ReferenceVector.load(name)
        let frame = try #require(try ARDOPFSKFrameAcquisition.decodeFirstDataFrame(in: vector.samples, sessionIdentifier: vector.metadata.sessionIdentifier))
        #expect(frame.frameType == vector.metadata.frameType)
        #expect(frame.payload == vector.payload)
    }
}
