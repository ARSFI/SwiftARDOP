//
//  UpstreamFixTests.swift
//  ARDOPCoreTests
//
//  Classic-path bug fixes adopted from ARDOP_Win's experimental tree
//  (1.0.3.x); see PORTING.md "Classic-path fixes in the experimental tree".
//

import Foundation
import Testing
@testable import ARDOPCore

@Suite("Adopted upstream fixes")
struct UpstreamFixTests {

    @Test("Tuning-drift ramp correction also works for a negative drift (2026-10-10)")
    func negativeDriftRamp() {
        // 4PSK phases drifting from -300 to -100 mrad off their constellation points.
        let points = [0, 1_571, 3_142, -1_571]
        let count = 96
        var phases: [Int16] = (0 ..< count).map { index in
            let drift = -300 + 200 * index / count
            var phase = points[index % 4] + drift
            if phase > 3_142 { phase -= 6_284 } else if phase < -3_142 { phase += 6_284 }
            return Int16(phase)
        }
        ARDOPPSKDemodulator.correctPhaseForTuningOffset(&phases, modulation: .psk4)
        // After the ramp, every phase is within 40 mrad of its point; with 1.0.2.9's
        // sum test the negative drift fell back to a single average and left ±100 mrad.
        for (index, phase) in phases.enumerated() {
            var error = Int(phase) - points[index % 4]
            if error > 3_142 { error -= 6_284 } else if error < -3_142 { error += 6_284 }
            #expect(abs(error) < 40, "symbol \(index): \(error)")
        }
    }

    private func tones(firstByte frameType: UInt8, secondByte: UInt8) -> [Int32] {
        // Ideal tone powers for an arbitrary pair of header bytes, both with frameType's parity.
        var tones = [Int32](repeating: 1_000, count: 40)
        let parity = ARDOPFrameCatalog.typeParity(for: frameType)
        for (half, byte) in [frameType, secondByte].enumerated() {
            for symbol in 0 ..< 5 {
                let value = symbol < 4 ? (byte >> UInt8(6 - 2 * symbol)) & 3 : parity
                tones[20 * half + 4 * symbol + Int(value)] = 1_000_000
            }
        }
        return tones
    }

    @Test("While pending, one header copy reading ConRejBusy/BW does not end the call (2026-10-26)")
    func pendingRejectionNeedsBothCopies() {
        // First copy says ConRejBusy (0x2D); the second copy is garbage for any type.
        let tones = tones(firstByte: 0x2D, secondByte: 0x00)
        let decision = ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: tones, context: .init(sessionMode: .pending(0x5A)))
        #expect(decision == nil, "\(String(describing: decision))")
        // Both copies agreeing still rejects, as before.
        let both = self.tones(firstByte: 0x2D, secondByte: 0x2D ^ 0x5A)
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: both, context: .init(sessionMode: .pending(0x5A)))?.frameType == 0x2D)
    }

    @Test("While awaiting the ConAck, data frame types are not candidates (2026-10-27)")
    func awaitingConAckExcludesData() {
        let tones = tones(firstByte: 0x40, secondByte: 0x40 ^ 0x5A)
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: tones, context: .init(sessionMode: .pending(0x5A)))?.frameType == 0x40)
        let awaiting = ARDOPFrameTypeDecoder.Context(sessionMode: .pending(0x5A), awaitingConnectionAcknowledgement: true)
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: tones, context: awaiting)?.frameType != 0x40)
    }
}
