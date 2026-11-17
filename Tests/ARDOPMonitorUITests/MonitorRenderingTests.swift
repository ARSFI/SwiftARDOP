//
//  MonitorRenderingTests.swift
//  ARDOPMonitorUITests
//
//  ARDOP_Win's drawing rules (Main.vb, 1.0.2.9) and the monitor model.
//

import Foundation
import Testing
@testable import ARDOPMonitorUI
import ARDOP

@Suite("Monitor rendering")
struct MonitorRenderingTests {

    private func line(peakAt index: Int = 103, lines: ARDOPSpectrumLine.TuningLines = .clear) -> ARDOPSpectrumLine {
        let power = (0 ..< 207).map { $0 == index ? 1e12 : 1e3 }
        return ARDOPSpectrumLine(power: power, tuningLow: 73, tuningHigh: 133, tuningLines: lines)
    }

    @Test("Waterfall rows use upstream's bands, centre line and tuning lines; newest on top")
    func waterfall() {
        let row = ARDOPWaterfall.row(for: line(peakAt: 90))
        #expect(row.count == 207)
        #expect(row[103] == .tomato)
        #expect(row[72] == .chartreuse && row[73] == .chartreuse && row[133] == .chartreuse && row[134] == .chartreuse)
        #expect(row[90] == .orange, "strongest band")
        #expect(row[10] == .black, "weak bins")
        #expect(ARDOPWaterfall.row(for: line(lines: .busy))[73] == .fuchsia)
        #expect(ARDOPWaterfall.row(for: line(lines: .detectionOff))[73] == .goldenrod)

        var waterfall = ARDOPWaterfall(height: 3)
        for index in [40, 50, 60, 70] { waterfall.add(line(peakAt: index)) }
        #expect(waterfall.rows.count == 3)
        #expect(waterfall.rows[0][70] == .orange, "newest first")
    }

    @Test("Spectrum autoscale puts the peak at the top and the floor 40 dB down at the bottom")
    func spectrum() {
        var spectrum = ARDOPSpectrum(height: 62)
        for _ in 0 ..< 30 { spectrum.add(line(peakAt: 100)) }
        #expect(spectrum.trace[100] == 0)
        #expect(spectrum.trace[20] == 61)
        #expect(spectrum.tuningLow == 73 && spectrum.tuningHigh == 133)
    }

    @Test("4FSK constellation: strongest tone picks the axis, purity the radius and colour")
    func fskConstellation() {
        // Ten clean symbols on tone 0, then ten on tone 3; then one noisy symbol on tone 1.
        var tones: [Int32] = []
        for _ in 0 ..< 10 { tones += [1_000, 0, 0, 0] }
        for _ in 0 ..< 10 { tones += [0, 0, 0, 1_000] }
        tones += [400, 500, 300, 300]
        let plot = ARDOPConstellationPlot(.fsk4(toneMagnitudes: tones))
        #expect(plot.centre == 43 && plot.axisColour == .deepSkyBlue)
        #expect(plot.points.contains(.init(x: 43 + 42, y: 44, colour: .lime)), "tone 0 → right edge")
        #expect(plot.points.contains(.init(x: 44, y: 43 - 42, colour: .lime)), "tone 3 → top edge")
        // Noisy: 42 − 80·1000/1500 = −11 → clamped to 5, Tomato, below the centre (tone 1).
        #expect(plot.points.contains(.init(x: 44, y: 43 + 5, colour: .tomato)))
        #expect(plot.points.count == 21 * 4)
    }

    @Test("PSK constellation: radius by magnitude, first data symbol skipped as upstream does")
    func phaseConstellation() {
        let phases: [Int16] = [0, 0, 1_571, 3_142]
        let magnitudes: [Int16] = [9_999, 100, 100, 50]
        let plot = ARDOPConstellationPlot(.phase(phases: phases, magnitudes: magnitudes, modulation: .psk4))
        #expect(plot.centre == 44 && plot.axisColour == .tomato)
        // Index 0 (9999) is neither plotted nor used for the scale; phase 0 and π lie on the x axis, so are not drawn.
        #expect(plot.points.allSatisfy { $0.colour == .yellow })
        #expect(!plot.points.contains { $0.x == 44 || $0.y == 44 }, "points on an axis are skipped")
        let offAxis = ARDOPConstellationPlot(.phase(phases: [0, 785, -2_356], magnitudes: [1, 100, 50], modulation: .psk4))
        #expect(offAxis.points == [.init(x: 44 + 28, y: 44 + 28, colour: .yellow), .init(x: 44 - 14, y: 44 - 14, colour: .yellow)])
    }

    @Test("Upstream's colours for state, frame phase and receive level")
    func colours() {
        #expect(ARDOPMonitorColor.state(.disc) == .white)
        #expect(ARDOPMonitorColor.state(.irsToISS) == .lightGreen)
        #expect(ARDOPMonitorColor.state(.idle) == .lightSalmon)
        #expect(ARDOPMonitorColor.state(.fecReceive) == .powderBlue)
        #expect(ARDOPMonitorColor.frame(.receiving) == .khaki)
        #expect(ARDOPMonitorColor.receiveLevel(63) == .skyBlue)
        #expect(ARDOPMonitorColor.receiveLevel(100) == .lightGreen)
        #expect(ARDOPMonitorColor.receiveLevel(171) == .lightSalmon)
    }

    @MainActor
    @Test("The model applies events as the window would")
    func model() {
        let model = ARDOPMonitorModel()
        model.apply(.state(.iss))
        model.apply(.leader(offsetHz: 4.25, signalToNoise: 3))
        model.apply(.activity("Calling W1XYZ"))
        #expect(model.statusItem == "Calling W1XYZ")
        model.apply(.busy(true))
        #expect(model.statusItem == "Channel Busy")
        model.apply(.activity(nil))
        #expect(model.statusItem == nil, "entering DISC hides the item")
        #expect(model.offsetText == "Offset:    4.2 Hz @ 3dB")
        model.apply(.quality(77, constellation: .fsk4(toneMagnitudes: [Int32](repeating: 10, count: 40))))
        #expect(model.qualityText == "4FSK Quality: 77")
        #expect(model.constellation != nil)
        model.apply(.spectrum(line()))
        #expect(model.waterfall.rows.count == 1 && model.spectrum.trace.isEmpty)
        model.display = .spectrum
        model.apply(.spectrum(line()))
        #expect(model.waterfall.rows.isEmpty && model.spectrum.trace.count == 207)
        model.apply(.receiveLevel(180))
        #expect(model.receiveLevelAdvice == "Too high")
    }
}
