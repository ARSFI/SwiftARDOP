//
//  MonitorViews.swift
//  ARDOPMonitorUI
//
//  SwiftUI versions of ARDOP_Win's main-window panels (1.0.2.9): the
//  waterfall/spectrum with its tuning lines, the receive-level bar, the
//  constellation, and the state, frame, quality, offset and status labels.
//  Graphics keep upstream's colours on black; labels use system styling so
//  they fit the host.  `ARDOPMonitorView` composes them and subscribes to
//  the modem only while it is on screen.
//

import ARDOP
import CoreGraphics
import SwiftUI

extension ARDOPMonitorColor {
    var color: Color { Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }

    var cgColor: CGColor { CGColor(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: 1) }
}

// MARK: - Waterfall and spectrum

/// Upstream's waterfall: one row per spectrum line, newest on top, 207
/// bins across about 293–2707 Hz.
public struct ARDOPWaterfallView: View {
    let waterfall: ARDOPWaterfall

    public init(waterfall: ARDOPWaterfall) {
        self.waterfall = waterfall
    }

    public var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            guard let image = Self.image(waterfall) else { return }
            context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: CGRect(origin: .zero, size: size))
        }
    }

    static func image(_ waterfall: ARDOPWaterfall) -> CGImage? {
        let width = waterfall.width, height = waterfall.height
        guard !waterfall.rows.isEmpty else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for (row, colours) in waterfall.rows.enumerated() where row < height {
            for (column, colour) in colours.enumerated() where column < width {
                let offset = (row * width + column) * 4
                pixels[offset] = colour.red
                pixels[offset + 1] = colour.green
                pixels[offset + 2] = colour.blue
                pixels[offset + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Upstream's spectrum: a yellow trace (gold beneath) over the 1500 Hz
/// centre line and the tuning lines.
public struct ARDOPSpectrumView: View {
    let spectrum: ARDOPSpectrum

    public init(spectrum: ARDOPSpectrum) {
        self.spectrum = spectrum
    }

    public var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let columnWidth = size.width / 207, rowHeight = size.height / CGFloat(spectrum.height)
            func column(_ index: Int, _ colour: ARDOPMonitorColor) {
                context.fill(Path(CGRect(x: CGFloat(index) * columnWidth, y: 0, width: columnWidth, height: size.height)), with: .color(colour.color))
            }
            column(ARDOPSpectrumLine.centreIndex, .tomato)
            if !spectrum.trace.isEmpty {
                let tuning = ARDOPMonitorColor.tuningLines(spectrum.tuningLines)
                for index in [spectrum.tuningLow - 1, spectrum.tuningLow, spectrum.tuningHigh, spectrum.tuningHigh + 1] where (0 ..< 207).contains(index) {
                    column(index, tuning)
                }
            }
            for (index, y) in spectrum.trace.enumerated() {
                let x = CGFloat(index) * columnWidth
                context.fill(Path(CGRect(x: x, y: CGFloat(y) * rowHeight, width: columnWidth, height: rowHeight)), with: .color(ARDOPMonitorColor.yellow.color))
                if y < spectrum.height - 2 {
                    context.fill(Path(CGRect(x: x, y: CGFloat(y + 1) * rowHeight, width: columnWidth, height: rowHeight)), with: .color(ARDOPMonitorColor.gold.color))
                }
            }
        }
    }
}

// MARK: - Constellation

/// The 89 × 89 constellation plot: 4FSK symbols on the four tone axes, or
/// PSK/QAM symbols at their phase.
public struct ARDOPConstellationView: View {
    let plot: ARDOPConstellationPlot?

    public init(plot: ARDOPConstellationPlot?) {
        self.plot = plot
    }

    public var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            guard let plot else { return }
            let cell = min(size.width, size.height) / CGFloat(ARDOPConstellationPlot.size)
            let axis = CGFloat(plot.centre) * cell
            context.fill(Path(CGRect(x: 0, y: axis, width: size.width, height: cell)), with: .color(plot.axisColour.color))
            context.fill(Path(CGRect(x: axis, y: 0, width: cell, height: size.height)), with: .color(plot.axisColour.color))
            for point in plot.points {
                context.fill(Path(CGRect(x: CGFloat(point.x) * cell, y: CGFloat(point.y) * cell, width: cell, height: cell)), with: .color(point.colour.color))
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Receive level

/// `prgReceiveLevel`: √(peak) on a 0…181 scale, blue when low, salmon when hot.
public struct ARDOPReceiveLevelView: View {
    let level: Int
    let advice: String

    public init(level: Int, advice: String) {
        self.level = level
        self.advice = advice
    }

    public var body: some View {
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .color(.secondary.opacity(0.25)))
            let width = size.width * CGFloat(min(max(level, 0), 181)) / 181
            context.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: width, height: size.height), cornerRadius: size.height / 2),
                         with: .color(ARDOPMonitorColor.receiveLevel(level).color))
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Receive level")
        .accessibilityValue("\(Int((Double(level) / 181 * 100).rounded())) percent, \(advice)")
    }
}

// MARK: - Labels

/// A label with upstream's state or frame background colour.
struct ARDOPTintedLabel: View {
    let text: String
    let tint: ARDOPMonitorColor?

    var body: some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(.callout, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(tint == nil ? Color.primary : Color.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(tint?.color ?? Color.secondary.opacity(0.12)))
    }
}

// MARK: - The window

/// ARDOP_Win's main window as one SwiftUI view.  Pass a modem to have the
/// view subscribe while it is on screen, or a model you drive yourself.
public struct ARDOPMonitorView: View {
    @State private var ownModel = ARDOPMonitorModel()
    private let suppliedModel: ARDOPMonitorModel?
    private let modem: ARDOPModem?

    /// Subscribes to `modem` while the view is visible.
    public init(modem: ARDOPModem) {
        self.modem = modem
        suppliedModel = nil
    }

    /// Shows `model`; the caller keeps it updated (for example with `model.run(modem)`).
    public init(model: ARDOPMonitorModel) {
        modem = nil
        suppliedModel = model
    }

    private var model: ARDOPMonitorModel { suppliedModel ?? ownModel }

    public var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    graphics
                        .frame(minWidth: 207, idealWidth: 414, minHeight: 63, idealHeight: 126)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .contextMenu {
                            Picker("Display", selection: $model.display) {
                                ForEach(ARDOPMonitorModel.Display.allCases) { Text($0.rawValue).tag($0) }
                            }
                        }
                    ARDOPReceiveLevelView(level: model.receiveLevel, advice: model.receiveLevelAdvice)
                    Text(model.offsetText.isEmpty ? " " : model.offsetText)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Tuning offset")
                        .accessibilityValue(model.offsetHz.map { String(format: "%.1f hertz, signal to noise %d dB", $0, model.signalToNoise ?? 0) } ?? "No signal")
                }
                VStack(spacing: 4) {
                    ARDOPConstellationView(plot: model.constellation)
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .accessibilityHidden(true)
                    Text(model.qualityText.isEmpty ? " " : model.qualityText)
                        .font(.system(.caption, design: .monospaced))
                        .accessibilityLabel("Decode quality")
                        .accessibilityValue(model.qualityText.isEmpty ? "None yet" : model.qualityText)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Text("State").foregroundStyle(.secondary)
                    ARDOPTintedLabel(text: model.state.rawValue, tint: .state(model.state))
                        .accessibilityLabel("State")
                        .accessibilityValue(model.state.rawValue)
                }
                GridRow {
                    Text("Rcv").foregroundStyle(.secondary)
                    ARDOPTintedLabel(text: model.receivedFrame?.name ?? "", tint: model.receivedFrame.map { .frame($0.phase) })
                        .accessibilityLabel("Received frame")
                        .accessibilityValue(model.receivedFrame.map { "\($0.name), \(Self.describe($0.phase))" } ?? "None")
                }
                GridRow {
                    Text("Xmt").foregroundStyle(.secondary)
                    ARDOPTintedLabel(text: model.transmittedFrame ?? "", tint: model.transmittedFrame == nil ? nil : .lightSalmon)
                        .accessibilityLabel("Transmitting")
                        .accessibilityValue(model.transmittedFrame ?? "Nothing")
                }
            }
            .font(.callout)
            if let status = model.statusItem {
                Label(status, systemImage: model.isBusy ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                    .font(.callout)
                    .foregroundStyle(model.isBusy ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
        .padding(10)
        .task(id: modem.map(ObjectIdentifier.init)) {
            guard let modem, suppliedModel == nil else { return }
            await ownModel.run(modem)
        }
    }

    @ViewBuilder private var graphics: some View {
        switch model.display {
        case .waterfall:
            ARDOPWaterfallView(waterfall: model.waterfall)
                .accessibilityElement()
                .accessibilityLabel("Waterfall")
                .accessibilityValue(signalSummary)
        case .spectrum:
            ARDOPSpectrumView(spectrum: model.spectrum)
                .accessibilityElement()
                .accessibilityLabel("Spectrum")
                .accessibilityValue(signalSummary)
        case .off:
            Color.black
                .accessibilityLabel("Display disabled")
        }
    }

    private var signalSummary: String {
        switch model.tuningLines {
        case .busy where model.state == .disc: return "Channel busy"
        case .detectionOff: return "Busy detection off"
        default: return model.isBusy ? "Channel busy" : "Channel clear"
        }
    }

    private static func describe(_ phase: ARDOPMonitorFrame.Phase) -> String {
        switch phase {
        case .receiving: return "receiving"
        case .decoded: return "decoded"
        case .failed: return "failed"
        }
    }
}

// MARK: - Preview

#Preview("ARDOP monitor") {
    let model = ARDOPMonitorModel()
    let power = (0 ..< 207).map { index -> Double in
        let tone = exp(-pow(Double(index - 99), 2) / 6) + exp(-pow(Double(index - 107), 2) / 6)
        return 1e9 * tone + 2e6
    }
    let line = ARDOPSpectrumLine(power: power, tuningLow: 73, tuningHigh: 133, tuningLines: .clear)
    for _ in 0 ..< 63 { model.apply(.spectrum(line)) }
    model.apply(.state(.irs))
    model.apply(.leader(offsetHz: -3.2, signalToNoise: 9))
    model.apply(.receivedFrame(ARDOPMonitorFrame(name: "4PSK.500.100.E", phase: .decoded)))
    model.apply(.activity("Connected W1XYZ"))
    model.apply(.receiveLevel(120))
    let phases: [Int16] = (0 ..< 120).map { Int16([785, 2_356, -2_356, -785][$0 % 4] + ($0 * 37 % 160) - 80) }
    let magnitudes: [Int16] = (0 ..< 120).map { Int16(9_000 + ($0 * 53 % 900)) }
    model.apply(.quality(87, constellation: .phase(phases: phases, magnitudes: magnitudes, modulation: .psk4)))
    return ARDOPMonitorView(model: model)
        .frame(width: 600)
}
