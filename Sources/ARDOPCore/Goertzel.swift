//
//  Goertzel.swift
//  ARDOPCore
//
//  Single-bin spectral evaluation ported from ARDOP_Win/DemodulateDecode12K.vb
//  (GoertzelRealImag, GoertzelRealImagHanning, GoertzelRealImagHamming) at
//  ARDOP 1.0.2.9 (bc11cb3).  Every receive-side tone measurement in ARDOP,
//  from leader search to symbol decisions, goes through these routines, so
//  the scaling (2/N) and the sign convention of the imaginary part are kept
//  exactly as upstream has them.
//

import Foundation

public enum ARDOPGoertzel {
    public struct Result: Sendable, Equatable {
        public let real: Double
        public let imaginary: Double

        public init(real: Double, imaginary: Double) {
            self.real = real
            self.imaginary = imaginary
        }

        /// Tone power as ARDOP_Win computes it: `dblReal ^ 2 + dblImag ^ 2`.
        public var magnitudeSquared: Double { real * real + imaginary * imaginary }

        /// Tone phase as ARDOP_Win computes it: `Atan2(dblImag, dblReal)`.
        public var phase: Double { atan2(imaginary, real) }

        public static let zero = Result(real: 0, imaginary: 0)
    }

    public enum Window: Sendable {
        case rectangular
        case hanning
        case hamming
    }

    /// Evaluates bin `bin` of an `count`-point transform starting at `pointer`.
    ///
    /// `bin` need not be an integer, and `count` need not be a power of two.
    /// Results are scaled by 2/N, so a full-scale tone exactly on `bin` returns
    /// its amplitude.  Requests that run past the buffer return zero, which is
    /// what upstream does and what its symbol trackers rely on near the ends.
    public static func evaluate(
        _ samples: [Int32],
        pointer: Int,
        count: Int,
        bin: Double,
        window: Window = .rectangular
    ) -> Result {
        guard pointer >= 0, count >= 1, samples.count - pointer >= count else { return .zero }
        if window != .rectangular, count <= 1 { return .zero }

        let omega = 2 * Double.pi * bin / Double(count)
        let coefficient = 2 * cos(omega)
        var z1 = 0.0
        var z2 = 0.0
        var w = 0.0

        samples.withUnsafeBufferPointer { buffer in
            switch window {
            case .rectangular:
                for index in 0 ..< count {
                    w = Double(buffer[pointer + index]) + z1 * coefficient - z2
                    z2 = z1
                    z1 = w
                }
            case .hanning, .hamming:
                let table = windowTable(window, count: count)
                table.withUnsafeBufferPointer { weights in
                    for index in 0 ..< count {
                        w = Double(buffer[pointer + index]) * weights[index] + z1 * coefficient - z2
                        z2 = z1
                        z1 = w
                    }
                }
            }
        }
        // Upstream runs one extra zero-input iteration before extracting the result.
        w = z1 * coefficient - z2
        z2 = z1
        let scale = 2 / Double(count)
        return Result(real: scale * (w - cos(omega) * z2), imaginary: scale * (sin(omega) * z2))
    }

    /// Convenience for the common `(dblReal ^ 2) + (dblImag ^ 2)` use.
    public static func power(_ samples: [Int32], pointer: Int, count: Int, bin: Double, window: Window = .rectangular) -> Double {
        evaluate(samples, pointer: pointer, count: count, bin: bin, window: window).magnitudeSquared
    }

    // MARK: - Windows

    // Upstream caches one window per routine and rebuilds it when N changes.
    // The receive chain only ever asks for these lengths; anything else is
    // computed on demand.
    private static let hanningTables: [Int: [Double]] = Dictionary(uniqueKeysWithValues: [240, 480, 1_200].map { ($0, makeWindow(.hanning, count: $0)) })
    private static let hammingTables: [Int: [Double]] = Dictionary(uniqueKeysWithValues: [240, 480, 1_200].map { ($0, makeWindow(.hamming, count: $0)) })

    private static func windowTable(_ window: Window, count: Int) -> [Double] {
        switch window {
        case .hanning: return hanningTables[count] ?? makeWindow(.hanning, count: count)
        case .hamming: return hammingTables[count] ?? makeWindow(.hamming, count: count)
        case .rectangular: return Array(repeating: 1, count: count)
        }
    }

    private static func makeWindow(_ window: Window, count: Int) -> [Double] {
        let angle = 2 * Double.pi / Double(count - 1)
        switch window {
        case .hanning: return (0 ..< count).map { 0.5 - 0.5 * cos(Double($0) * angle) }
        case .hamming: return (0 ..< count).map { 0.54 - 0.46 * cos(Double($0) * angle) }
        case .rectangular: return Array(repeating: 1, count: count)
        }
    }
}

// MARK: - VB.NET numeric semantics

extension Int32 {
    /// VB.NET `CInt(Double)`: round to nearest, ties to even, as used whenever
    /// ARDOP_Win stores a Double into an Int32 array.  Out-of-range values are
    /// clamped where VB would throw, so a hostile buffer cannot trap the modem.
    @inlinable
    static func vb(_ value: Double) -> Int32 {
        let rounded = value.rounded(.toNearestOrEven)
        if rounded >= Double(Int32.max) { return .max }
        if rounded <= Double(Int32.min) { return .min }
        return Int32(rounded)
    }
}
