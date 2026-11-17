//
//  MonitorRendering.swift
//  ARDOPMonitorUI
//
//  ARDOP_Win's drawing rules for its main-window graphics (Main.vb,
//  1.0.2.9), as plain value types the views render: the waterfall's colour
//  bands and AGC (`UpdateWaterfall`), the spectrum's smoothing and
//  autoscale (`UpdateSpectrum`), and the constellation plots
//  (`Update4FSKConstellation`, `UpdatePhaseConstellation`).  No SwiftUI here,
//  so the rules are unit-tested directly.
//

import ARDOP
import Foundation

/// A System.Drawing colour upstream uses, as 8-bit RGB.
public struct ARDOPMonitorColor: Sendable, Hashable {
    public let red: UInt8, green: UInt8, blue: UInt8

    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let black = ARDOPMonitorColor(0, 0, 0)
    public static let navy = ARDOPMonitorColor(0, 0, 128)
    public static let royalBlue = ARDOPMonitorColor(65, 105, 225)
    public static let deepSkyBlue = ARDOPMonitorColor(0, 191, 255)
    public static let cyan = ARDOPMonitorColor(0, 255, 255)
    public static let khaki = ARDOPMonitorColor(240, 230, 140)
    public static let orange = ARDOPMonitorColor(255, 165, 0)
    public static let tomato = ARDOPMonitorColor(255, 99, 71)
    public static let chartreuse = ARDOPMonitorColor(127, 255, 0)
    public static let fuchsia = ARDOPMonitorColor(255, 0, 255)
    public static let goldenrod = ARDOPMonitorColor(218, 165, 32)
    public static let yellow = ARDOPMonitorColor(255, 255, 0)
    public static let gold = ARDOPMonitorColor(255, 215, 0)
    public static let lime = ARDOPMonitorColor(0, 255, 0)
    public static let skyBlue = ARDOPMonitorColor(135, 206, 235)
    public static let lightGreen = ARDOPMonitorColor(144, 238, 144)
    public static let lightSalmon = ARDOPMonitorColor(255, 160, 122)
    public static let powderBlue = ARDOPMonitorColor(176, 224, 230)
    public static let silver = ARDOPMonitorColor(192, 192, 192)
    public static let white = ARDOPMonitorColor(255, 255, 255)

    /// Upstream's tuning-line colours.
    public static func tuningLines(_ lines: ARDOPSpectrumLine.TuningLines) -> ARDOPMonitorColor {
        switch lines {
        case .clear: return .chartreuse
        case .busy: return .fuchsia
        case .detectionOff: return .goldenrod
        }
    }

    /// `SetARDOPProtocolState`'s `lblState` background.
    public static func state(_ state: ARDOPProtocolState) -> ARDOPMonitorColor {
        switch state {
        case .disc: return .white
        case .fecReceive: return .powderBlue
        case .fecSend: return .orange
        case .irs, .irsToISS: return .lightGreen
        case .iss, .idle: return .lightSalmon
        case .offline: return .silver
        }
    }

    /// `lblRcvFrame` background.
    public static func frame(_ phase: ARDOPMonitorFrame.Phase) -> ARDOPMonitorColor {
        switch phase {
        case .receiving: return .khaki
        case .decoded: return .lightGreen
        case .failed: return .lightSalmon
        }
    }

    /// `prgReceiveLevel` bar: SkyBlue below 12 % of full scale, LightSalmon above 88 %.
    public static func receiveLevel(_ level: Int) -> ARDOPMonitorColor {
        if level < 64 { return .skyBlue }
        if level > 170 { return .lightSalmon }
        return .lightGreen
    }
}

// MARK: - Waterfall

/// `UpdateWaterfall`: one pixel row per spectrum line, newest on top.
public struct ARDOPWaterfall: Sendable {
    public let width = 207
    public let height: Int
    /// Rows, newest first; each `width` colours.
    public private(set) var rows: [[ARDOPMonitorColor]] = []

    public init(height: Int = 63) {
        self.height = height
    }

    /// Upstream's colour band for one bin, with its AGC over the line's average.
    static func colour(power: Double, magnitudeAverage: Double) -> ARDOPMonitorColor {
        let y = (0.25 + 2.5 / magnitudeAverage) * log10(0.01 + power)
        if y > 6.5 { return .orange }
        if y > 6 { return .khaki }
        if y > 5.5 { return .cyan }
        if y > 5 { return .deepSkyBlue }
        if y > 4.5 { return .royalBlue }
        if y > 4 { return .navy }
        return .black
    }

    public static func row(for line: ARDOPSpectrumLine) -> [ARDOPMonitorColor] {
        let average = log10(line.power.reduce(0, +) / 5_000)
        let tuning = ARDOPMonitorColor.tuningLines(line.tuningLines)
        return line.power.indices.map { index in
            if index == ARDOPSpectrumLine.centreIndex { return .tomato }
            if index == line.tuningLow || index == line.tuningLow - 1 || index == line.tuningHigh || index == line.tuningHigh + 1 { return tuning }
            return colour(power: line.power[index], magnitudeAverage: average)
        }
    }

    public mutating func add(_ line: ARDOPSpectrumLine) {
        rows.insert(Self.row(for: line), at: 0)
        if rows.count > height { rows.removeLast(rows.count - height) }
    }

    public mutating func clear() { rows.removeAll() }
}

// MARK: - Spectrum

/// `UpdateSpectrum`: an exponentially smoothed trace with fast-attack,
/// slow-release autoscale over a 10 000:1 (40 dB) range.
public struct ARDOPSpectrum: Sendable {
    public let height: Int
    /// Smoothed power per bin.
    private var magnitudes = [Double](repeating: 0, count: 207)
    private var maxScale = 0.0
    /// Plotted row (0 at the top, `height - 1` at the bottom) per bin.
    public private(set) var trace: [Int] = []
    public private(set) var tuningLow = 0, tuningHigh = 0
    public private(set) var tuningLines = ARDOPSpectrumLine.TuningLines.clear

    public init(height: Int = 62) {
        self.height = height
    }

    public mutating func add(_ line: ARDOPSpectrumLine) {
        guard line.power.count == magnitudes.count else { return }
        var magnitudeMax = 1e-10, magnitudeMin = 1e10
        for index in magnitudes.indices {
            magnitudes[index] = 0.2 * line.power[index] + 0.8 * magnitudes[index]
            magnitudeMax = max(magnitudeMax, magnitudes[index])
            magnitudeMin = min(magnitudeMin, magnitudes[index])
        }
        if magnitudeMin / magnitudeMax < 0.000_1 {
            maxScale = max(magnitudeMax, maxScale * 0.9)
        } else {
            maxScale = max(10_000 * magnitudeMin, magnitudeMax)
        }
        trace = magnitudes.map { magnitude in
            let y = -0.25 * Double(height - 1) * log10(max(magnitude, maxScale / 10_000) / maxScale)
            return min(max(Int(y.rounded(.toNearestOrEven)), 0), height - 1)
        }
        tuningLow = line.tuningLow
        tuningHigh = line.tuningHigh
        tuningLines = line.tuningLines
    }

    public mutating func clear() {
        magnitudes = [Double](repeating: 0, count: 207)
        maxScale = 0
        trace = []
    }
}

// MARK: - Constellation

/// The 89 × 89 constellation plot.
public struct ARDOPConstellationPlot: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public let x: Int, y: Int
        public let colour: ARDOPMonitorColor
    }

    public static let size = 89
    /// Axis position (upstream: 43 for 4FSK, 44 for PSK/QAM).
    public let centre: Int
    public let axisColour: ARDOPMonitorColor
    public let points: [Point]

    public init(_ constellation: ARDOPConstellation) {
        switch constellation {
        case .fsk4(let tones):
            centre = (Self.size - 2) / 2
            axisColour = .deepSkyBlue
            points = Self.fskPoints(tones, centre: centre)
        case .phase(let phases, let magnitudes, _):
            centre = (Self.size - 1) / 2
            axisColour = .tomato
            points = Self.phasePoints(phases: phases, magnitudes: magnitudes, centre: centre)
        }
    }

    /// `Update4FSKConstellation`: each symbol on the axis of its strongest
    /// tone (0 right, 1 down, 2 left, 3 up), nearer the edge the cleaner it
    /// is; drawn as a short bar across the axis.
    static func fskPoints(_ tones: [Int32], centre: Int) -> [Point] {
        guard tones.count >= 40, tones.count.isMultiple(of: 4) else { return [] }
        var points: [Point] = []
        for i in stride(from: 0, to: tones.count, by: 4) {
            let t = (0 ..< 4).map { Int64(tones[i + $0]) }
            let scale = Double(t.reduce(0, +)) / 80
            guard scale > 0 else { continue }
            let strongest: Int
            if t[0] > t[1], t[0] > t[2], t[0] > t[3] { strongest = 0 }
            else if t[1] > t[0], t[1] > t[2], t[1] > t[3] { strongest = 1 }
            else if t[2] > t[0], t[2] > t[1], t[2] > t[3] { strongest = 2 }
            else { strongest = 3 } // upstream's final Else, ties included
            let others = Double(t.reduce(0, +) - t[strongest])
            let radius = Int(Int32(max(5, 42 - others / scale).rounded(.toNearestOrEven)))
            let colour: ARDOPMonitorColor = radius < 15 ? .tomato : radius < 30 ? .gold : .lime
            for offset in [1, -1, 2, -2] {
                switch strongest {
                case 0: points.append(Point(x: centre + radius, y: centre + offset, colour: colour))
                case 1: points.append(Point(x: centre + offset, y: centre + radius, colour: colour))
                case 2: points.append(Point(x: centre - radius, y: centre + offset, colour: colour))
                default: points.append(Point(x: centre + offset, y: centre - radius, colour: colour))
                }
            }
        }
        return points
    }

    /// `UpdatePhaseConstellation`: each symbol at its phase, radius scaled
    /// to the largest magnitude; points on an axis are not drawn.  Upstream
    /// starts both loops at index 1 ("the reference"), although its array
    /// holds data symbols only, so the first data symbol is never plotted;
    /// mirrored.
    static func phasePoints(phases: [Int16], magnitudes: [Int16], centre: Int) -> [Point] {
        let count = min(phases.count, magnitudes.count)
        guard count > 1, let largest = magnitudes[1 ..< count].max(), largest > 0 else { return [] }
        var points: [Point] = []
        for i in 1 ..< count {
            let radius = 40 * Double(magnitudes[i]) / Double(largest)
            let angle = Double(phases[i]) / 1_000
            let x = Int(Int32((Double(centre) + radius * cos(angle)).rounded(.toNearestOrEven)))
            let y = Int(Int32((Double(centre) + radius * sin(angle)).rounded(.toNearestOrEven)))
            if x != centre, y != centre { points.append(Point(x: x, y: y, colour: .yellow)) }
        }
        return points
    }
}
