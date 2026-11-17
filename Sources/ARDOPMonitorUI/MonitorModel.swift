//
//  MonitorModel.swift
//  ARDOPMonitorUI
//
//  The state of ARDOP_Win's main window, kept up to date from an
//  `ARDOPModem` monitor stream.  `run(_:)` subscribes for as long as its
//  task lives, so a hidden monitor (its view's `.task` cancelled) costs the
//  modem nothing.
//

import ARDOP
import Foundation
import Observation

@MainActor
@Observable
public final class ARDOPMonitorModel {
    /// Upstream's Display menu: Waterfall, Spectrum or Disable.
    public enum Display: String, CaseIterable, Sendable, Identifiable {
        case waterfall = "Waterfall"
        case spectrum = "Spectrum"
        case off = "Disable"

        public var id: String { rawValue }
    }

    public var display: Display = .waterfall {
        didSet {
            waterfall.clear()
            spectrum.clear()
        }
    }

    public private(set) var state: ARDOPProtocolState = .offline
    /// `lblOffset`, e.g. "Offset:   -3.2 Hz @ 7dB"; empty until a leader is heard.
    public private(set) var offsetText = ""
    public private(set) var offsetHz: Double?
    public private(set) var signalToNoise: Int?
    public private(set) var receivedFrame: ARDOPMonitorFrame?
    public private(set) var transmittedFrame: String?
    /// `lblQuality`, e.g. "4PSK Quality: 87".
    public private(set) var qualityText = ""
    public private(set) var quality: Int?
    public private(set) var constellation: ARDOPConstellationPlot?
    /// The status item's text ("Calling W1XYZ", "Connected W1XYZ", …).
    public private(set) var activity: String?
    public private(set) var isBusy = false
    /// `prgReceiveLevel`, 0…181 (√ of the peak sample).
    public private(set) var receiveLevel = 0
    public private(set) var waterfall = ARDOPWaterfall()
    public private(set) var spectrum = ARDOPSpectrum()
    public private(set) var tuningLines = ARDOPSpectrumLine.TuningLines.clear

    public init() {}

    /// The status item as upstream shows it: "Channel Busy" while busy,
    /// otherwise the activity text, or nothing.
    public var statusItem: String? {
        isBusy ? "Channel Busy" : activity
    }

    /// Receive level as a fraction of full scale (181 ≈ 32 768).
    public var receiveLevelFraction: Double { Double(receiveLevel) / 181 }

    /// Upstream's level guidance: below 12 % of full scale is too low,
    /// above 88 % too hot.
    public var receiveLevelAdvice: String {
        if receiveLevel < 64 { return "Low" }
        if receiveLevel > 170 { return "Too high" }
        return "Good"
    }

    /// Subscribes to `modem` until the calling task is cancelled.
    public func run(_ modem: ARDOPModem) async {
        let stream = await modem.monitorEvents()
        for await event in stream {
            apply(event)
        }
    }

    public func apply(_ event: ARDOPMonitorEvent) {
        switch event {
        case .state(let newState):
            state = newState
        case .leader(let hertz, let sn):
            offsetHz = hertz
            signalToNoise = sn
            offsetText = ARDOPMonitorEvent.offsetText(offsetHz: hertz, signalToNoise: sn)
        case .receivedFrame(let frame):
            receivedFrame = frame
        case .transmittedFrame(let label):
            transmittedFrame = label
        case .quality(let value, let symbols):
            quality = value
            qualityText = ARDOPMonitorEvent.qualityText(value, constellation: symbols)
            constellation = ARDOPConstellationPlot(symbols)
        case .activity(let text):
            activity = (text?.isEmpty ?? true) ? nil : text
            // Upstream's "FALSE" (entering DISC) hides the item, busy included.
            if text == nil { isBusy = false }
        case .busy(let busy):
            isBusy = busy
        case .spectrum(let line):
            tuningLines = line.tuningLines
            switch display {
            case .waterfall: waterfall.add(line)
            case .spectrum: spectrum.add(line)
            case .off: break
            }
        case .receiveLevel(let level):
            receiveLevel = level
        }
    }
}
