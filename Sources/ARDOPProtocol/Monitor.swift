//
//  Monitor.swift
//  ARDOPProtocol
//
//  What ARDOP_Win's main window shows, as typed values.  Upstream queues
//  `Status` records (control name, text, colour, value) on `queTNCStatus`
//  from the protocol, the decoders and the capture handler, and Main.vb's
//  poll applies them to the form (1.0.2.9).  Each case here is one of
//  those controls, sent at the same points with the same content; colours
//  are left to the UI.
//
//  The engine emits everything except `spectrum` and `receiveLevel`, which
//  the modem derives from captured audio (upstream `UpdateWaterfall` /
//  `UpdateSpectrum` and the `prgReceiveLevel` peak).
//

import ARDOPCore

public enum ARDOPMonitorEvent: Sendable, Equatable {
    /// `lblState`.
    case state(ARDOPProtocolState)
    /// `lblOffset` at each leader detection: "Offset: x.x Hz @ N dB".
    case leader(offsetHz: Double, signalToNoise: Int)
    /// `lblRcvFrame`; `nil` clears it.
    case receivedFrame(ARDOPMonitorFrame?)
    /// `lblXmtFrame`, upstream's `strLastWavStream`; `nil` clears it.
    case transmittedFrame(String?)
    /// `lblQuality` and the constellation plot, for each completed frame.
    case quality(Int, constellation: ARDOPConstellation)
    /// The status-bar item (`mnuBusy`): "Calling X", "Pinging X",
    /// "Connected X", "Busy Det Disabled"; `nil` hides it.
    case activity(String?)
    /// The status-bar item's "Channel Busy" (upstream "TRUE"/"FALSE").
    case busy(Bool)
    /// One waterfall/spectrum line.
    case spectrum(ARDOPSpectrumLine)
    /// `prgReceiveLevel`: √(peak sample), 0…181.
    case receiveLevel(Int)
}

/// `lblRcvFrame`: the frame name (with upstream's tag, e.g. `DataACK_Q90`,
/// `ConReq500M_K1ABC > W1XYZ`) and how far it got.
public struct ARDOPMonitorFrame: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Frame type decoded, frame still arriving (upstream Khaki).
        case receiving
        /// Decoded (LightGreen).
        case decoded
        /// Failed (LightSalmon).
        case failed
    }

    public let name: String
    public let phase: Phase

    public init(name: String, phase: Phase) {
        self.name = name
        self.phase = phase
    }
}

/// One spectrum line: upstream's 1024-point FFT power over bins 25…231
/// (about 293–2707 Hz in 11.719 Hz steps), with the tuning-range lines.
public struct ARDOPSpectrumLine: Sendable, Equatable {
    /// Upstream colours the tuning lines Chartreuse (clear), Fuchsia (busy,
    /// or any non-DISC state with busy detection on) or Goldenrod (busy
    /// detection off).
    public enum TuningLines: Sendable, Equatable {
        case clear, busy, detectionOff
    }

    /// |X(k)|² for bins 25…231 (207 values); index 103 is 1500 Hz.
    public let power: [Double]
    /// Indices into `power` of the low and high tuning lines:
    /// ±(ARQ bandwidth / 2 + TUNERANGE) about 1500 Hz.
    public let tuningLow: Int
    public let tuningHigh: Int
    public let tuningLines: TuningLines

    public static let binHertz = 12_000.0 / 1_024
    public static let firstBin = 25
    public static let centreIndex = 103

    /// Frequency of `power[index]`.
    public static func hertz(atIndex index: Int) -> Double { Double(index + firstBin) * binHertz }

    public init(power: [Double], tuningLow: Int, tuningHigh: Int, tuningLines: TuningLines) {
        self.power = power
        self.tuningLow = tuningLow
        self.tuningHigh = tuningHigh
        self.tuningLines = tuningLines
    }
}

extension ARDOPMonitorEvent {
    /// Upstream's `lblOffset` text.
    public static func offsetText(offsetHz: Double, signalToNoise: Int) -> String {
        let value = String(format: "%.1f", offsetHz)
        return "Offset:" + String(repeating: " ", count: max(0, 7 - value.count)) + value + " Hz @ \(signalToNoise)dB"
    }

    /// Upstream's `lblQuality` text, e.g. "4PSK Quality: 87".
    public static func qualityText(_ quality: Int, constellation: ARDOPConstellation) -> String {
        "\(constellation.modulationName) Quality: \(quality)"
    }
}

/// `strLastWavStream`: upstream's label for a frame being transmitted.
enum ARDOPTransmitLabel {
    static func label(for frame: ARDOPOutgoingFrame) -> String {
        if frame.isTwoToneTest { return "5 Sec 50Baud Two Tone" }
        let encoded = frame.encoded
        guard let frameType = encoded.first, let name = ARDOPFrameCatalog.name(for: frameType) else { return "" }
        switch frameType {
        case 0x00 ... 0x1F:
            return "DataNAK_Q\(38 + 2 * Int(frameType & 0x1F))"
        case 0xE0 ... 0xFF:
            return "DataACK_Q\(38 + 2 * Int(frameType & 0x1F))"
        case 0x31 ... 0x38 where encoded.count >= 14, 0x3E where encoded.count >= 14:
            return name + "_" + ARDOPCallsign.decompress(Array(encoded[2 ..< 8])) + ">" + ARDOPCallsign.decompress(Array(encoded[8 ..< 14]))
        case 0x30 where encoded.count >= 14:
            return name + "_" + ARDOPCallsign.decompress(Array(encoded[2 ..< 8])) + " [" + ARDOPCallsign.decompressGridSquare(Array(encoded[8 ..< 14])) + "]"
        case 0x39 ... 0x3C where encoded.count >= 3:
            return name + "_\(10 * Int(encoded[2])) ms"
        case 0x3D where encoded.count >= 3:
            // Decoded back from the packed value: quality is in steps of 10.
            let value = encoded[2]
            let quality = 30 + 10 * Int(value & 0x7)
            let sn = Int(value >> 3) - 10
            return name + "_" + (sn >= 21 ? "S:N> 20dB  Q=\(quality)" : "S:N= \(sn)dB  Q=\(quality)")
        default:
            return name
        }
    }

    /// Upstream `strRcvFrameTag` appended to a decoded frame's name.
    static func receivedTag(for event: ARDOPFrameReceiver.Event) -> String {
        switch event {
        case .frameDecoded(let frameType, _, let quality) where frameType <= 0x1F || frameType >= 0xE0:
            return "_Q\(quality)"
        case .connectRequest(_, let caller, let target, _, _), .ping(let caller, let target, _, _):
            return "_\(caller) > \(target)"
        case .identification(let callsign, let grid, _):
            return "_\(callsign) \(grid)"
        case .connectAcknowledgement(_, let ms, _):
            return "_\(ms) ms"
        default:
            return ""
        }
    }
}

/// The capture-side half of the monitor: upstream's capture handler
/// (Main.vb, 1.0.2.9) takes 1024-sample blocks (85.3 ms), tracks the peak
/// sample in every block, and while not playing posts the receive level
/// every fifth block (√peak, capped at 181, then the peak decays by 0.9)
/// and one waterfall/spectrum line per block.  Audio arrives here in any
/// block size and is re-blocked to 1024.
public struct ARDOPMonitorAnalyzer: Sendable {
    private var block = [Double](repeating: 0, count: 1_024)
    private var fill = 0
    private var peak = 0
    private var levelBlocks = 0

    public init() {}

    /// Feeds captured 12 kHz audio.  `playing` mirrors upstream's
    /// `SoundIsPlaying`; the tuning-line inputs come from the engine.
    public mutating func process(
        _ samples: [Int32],
        playing: Bool,
        bandwidthHz: Int,
        tuningRange: Int,
        tuningLines: ARDOPSpectrumLine.TuningLines
    ) -> [ARDOPMonitorEvent] {
        var events: [ARDOPMonitorEvent] = []
        for sample in samples {
            block[fill] = Double(sample)
            peak = max(peak, Int(min(abs(sample), 32_768)))
            fill += 1
            guard fill == 1_024 else { continue }
            fill = 0
            guard !playing else { continue }
            if levelBlocks >= 4 {
                events.append(.receiveLevel(min(Int(Int32.vbRound(Double(peak).squareRoot())), 181)))
                levelBlocks = 0
                peak = Int(Int32.vbRound(Double(peak) * 0.9))
            } else {
                levelBlocks += 1
            }
            let delta = Int(Int32.vbRound(Double(bandwidthHz / 2 + tuningRange) / 11.719))
            events.append(.spectrum(ARDOPSpectrumLine(
                power: ARDOPBusyDetector.powerSpectrum(block),
                tuningLow: max(103 - delta, 3),
                tuningHigh: min(103 + delta, 203),
                tuningLines: tuningLines
            )))
        }
        return events
    }
}

extension ARDOPARQEngine {
    /// Upstream's tuning-line colour rule (`UpdateWaterfall`): in DISC,
    /// busy detection off → Goldenrod, busy → Fuchsia, else Chartreuse;
    /// in any other state, off → Goldenrod, else Fuchsia.
    public var spectrumTuningLines: ARDOPSpectrumLine.TuningLines {
        if busyDetector.threshold == 0 { return .detectionOff }
        if state == .disc { return busyDetector.isBusy ? .busy : .clear }
        return .busy
    }
}
