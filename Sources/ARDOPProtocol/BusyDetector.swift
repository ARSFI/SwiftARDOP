//
//  BusyDetector.swift
//  ARDOPProtocol
//
//  Channel-busy detection ported from ARDOP_Win/BusyDetector.vb (BusyDetect3,
//  SortSignals2, ClearBusy) and Main.UpdateBusyDetector at ARDOP 1.0.2.9
//  (bc11cb3).  Raw capture is collected 1024 samples at a time (the rest of
//  the block that completes a window is discarded, as upstream does), the
//  power spectrum is taken over 293…2707 Hz, and the strongest 8 bins
//  ("narrow") and strongest two-thirds of the listening band ("wide") are
//  compared with the remaining baseline.  Three consecutive trips set BUSY;
//  it clears after a 5 s hold and three consecutive quiet windows.
//
//  The FFT is Accelerate's DFT in place of upstream's FFT.vb; only magnitude
//  ratios are used, so scaling does not matter.
//

import Accelerate
import Foundation

public struct ARDOPBusyDetector: Sendable {
    /// `MCB.BusyDet`, 0 (off) to 10; upstream default 5.
    public var threshold = 5

    public private(set) var isBusy = false
    public private(set) var history = ARDOPBusyHistory()

    private var window = [Double](repeating: 0, count: 1_024)
    private var windowFill = 0
    private var lastStart = 0, lastStop = 0
    private var averageNarrow = 0.0, averageWide = 0.0
    private var onCount = 0, offCount = 0
    private var lastTrip: TimeInterval = -3_600
    private let holdSeconds = 5.0

    public init() {}

    /// Upstream's construction-time values: the last trip 5 s ago, cleared now.
    public mutating func start(now: TimeInterval) {
        history.lastBusyTrip = now - holdSeconds
        history.priorLastBusyTrip = history.lastBusyTrip
        history.lastBusyClear = now
        lastTrip = history.lastBusyTrip
        isBusy = false
    }

    /// Upstream `ClearBusy`.
    public mutating func clear(now: TimeInterval) {
        history.lastBusyTrip = now
        history.priorLastBusyTrip = now
        history.lastBusyClear = now + 0.610
        lastTrip = now - holdSeconds
        isBusy = false
        onCount = 0
        offCount = 0
        lastStart = 0
        lastStop = 0
    }

    /// Feeds raw 12 kHz capture.  Returns the new busy state when it changes.
    public mutating func process(_ samples: [Int32], bandwidthHz: Int, tuningRange: Int, now: TimeInterval) -> Bool? {
        for sample in samples {
            window[windowFill] = Double(sample)
            windowFill += 1
            if windowFill == 1_024 { break }
        }
        guard windowFill == 1_024 else { return nil }
        windowFill = 0
        let magnitudes = Self.powerSpectrum(window)
        let delta = Int(Int32.vbRound(Double(bandwidthHz / 2 + tuningRange) / 11.719))
        let low = max(103 - delta, 3)
        let high = min(103 + delta, 203)
        let before = isBusy
        detect(magnitudes, start: low, stop: high, bandwidthHz: bandwidthHz, now: now)
        return isBusy != before ? isBusy : nil
    }

    /// Upstream `dblMag`: |X(k)|² for FFT bins 25…231 (indices 0…206).
    static func powerSpectrum(_ samples: [Double]) -> [Double] {
        guard let dft = try? vDSP.DiscreteFourierTransform(count: 1_024, direction: .forward, transformType: .complexComplex, ofType: Double.self) else { return [] }
        let (real, imaginary) = dft.transform(real: samples, imaginary: [Double](repeating: 0, count: 1_024))
        return (0 ..< 207).map { real[$0 + 25] * real[$0 + 25] + imaginary[$0 + 25] * imaginary[$0 + 25] }
    }

    /// Upstream `BusyDetect3`.
    mutating func detect(_ magnitudes: [Double], start: Int, stop: Int, bandwidthHz: Int, now: TimeInterval) {
        let slowAlpha = 0.2
        let narrowBins = 8
        let wideBins = Int(Int32.vbRound(Double(stop - start) * 0.66))
        let narrow = Self.sortSignals(magnitudes, start: start, stop: stop, count: narrowBins)
        if lastStart == start, lastStop == stop {
            averageNarrow = (1 - slowAlpha) * averageNarrow + slowAlpha * narrow.signal / narrow.baseline
        } else {
            averageNarrow = narrow.signal / narrow.baseline
            lastStart = start
            lastStop = stop
        }
        let wide = Self.sortSignals(magnitudes, start: start, stop: stop, count: wideBins)
        averageWide = (1 - slowAlpha) * averageWide + slowAlpha * wide.signal / wide.baseline
        // After a bandwidth change upstream re-initialises Wide in its own
        // branch, but the Narrow branch has already updated lastStart/Stop, so
        // the Wide average is always smoothed; mirrored.

        let level = pow(Double(threshold), 4)
        let wideFactor = bandwidthHz >= 1_000 ? 0.016 : 0.02
        let busy = averageNarrow > 3 + 0.008 * level || averageWide > 5 + wideFactor * level

        if busy {
            onCount += 1
            offCount = 0
            if onCount >= 3 { lastTrip = now }
        } else {
            onCount = 0
            offCount += 1
        }
        if !isBusy, onCount >= 3 {
            history.priorLastBusyTrip = history.lastBusyTrip
            history.lastBusyTrip = now
            isBusy = true
        } else if isBusy, now - lastTrip > holdSeconds, offCount >= 3 {
            history.lastBusyClear = now
            isBusy = false
        }
    }

    /// Upstream `SortSignals2`: mean of the `count` strongest bins and of
    /// the rest.  The baseline divisor is one less than the number of
    /// baseline bins; mirrored.
    static func sortSignals(_ magnitudes: [Double], start: Int, stop: Int, count: Int) -> (signal: Double, baseline: Double) {
        let sorted = magnitudes[start ... stop].sorted()
        let strongest = sorted.suffix(count).reduce(0, +)
        let rest = sorted.dropLast(count).reduce(0, +)
        return (strongest / Double(count), rest / Double(stop - start - count - 1))
    }
}

extension Int32 {
    /// VB `Round`/`CInt`: nearest, ties to even.
    static func vbRound(_ value: Double) -> Int32 { Int32(value.rounded(.toNearestOrEven)) }
}
