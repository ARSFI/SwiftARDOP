//
//  Constellation.swift
//  ARDOPCore
//
//  The demodulated symbols of one frame, as ARDOP_Win's main window plots
//  them (Main.vb `Update4FSKConstellation`, `UpdatePhaseConstellation`,
//  1.0.2.9).  Plotting is the monitor UI's job; this is only the data.
//

public enum ARDOPConstellation: Sendable, Equatable {
    /// Four tone magnitudes per 4FSK symbol, in tone order.
    case fsk4(toneMagnitudes: [Int32])
    /// Differential phases (milliradians) and magnitudes, one per PSK/QAM
    /// data symbol, all carriers in order (the reference symbol excluded).
    case phase(phases: [Int16], magnitudes: [Int16], modulation: ARDOPModulation)

    /// Upstream's label prefix: "4FSK", "4PSK", "8PSK" or "16QAM".
    public var modulationName: String {
        switch self {
        case .fsk4: return ARDOPModulation.fsk4.rawValue
        case .phase(_, _, let modulation): return modulation.rawValue
        }
    }
}
