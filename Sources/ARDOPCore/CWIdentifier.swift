//
//  CWIdentifier.swift
//  ARDOPCore
//
//  FSK Morse identification ported from ARDOP_Win/EncodeModulate.vb `CWID`
//  at 1.0.2.9 (bc11cb3): about 12 WPM, 1609.375 Hz for mark and
//  1390.625 Hz for space (the carrier never stops), 768-sample dot.  Any
//  SSID is dropped.  Unknown characters (including spaces) become a
//  six-dot space.
//

import Foundation

public enum ARDOPCWIdentifier {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-/")
    /// Upstream `intCW`: 1 bits are key-down dot periods, read from the first set bit.
    static let patterns: [Int] = [
        0x17, 0x1D5, 0x75D, 0x75, 0x1, 0x15D,
        0x1DD, 0x55, 0x5, 0x1777, 0x1D7, 0x175,
        0x77, 0x1D, 0x777, 0x5DD, 0x1DD7, 0x5D,
        0x15, 0x7, 0x57, 0x157, 0x177, 0x757,
        0x1D77, 0x775, 0x77777, 0x17777, 0x5777, 0x1577,
        0x557, 0x155, 0x755, 0x1DD5, 0x7775, 0x1DDDD, 0x1D57, 0x1D57,
    ]
    public static let dotSamples = 768

    /// The 12 kHz waveform for `text`, e.g. "DE K1ABC".
    public static func waveform(_ text: String) -> [Int32] {
        var text = text
        if let dash = text.firstIndex(of: "-") { text = String(text[..<dash]) }
        let amplitude = 0.9 * 26_000.0
        let markIncrement = 2 * Double.pi * 1_609.375 / 12_000
        let spaceIncrement = 2 * Double.pi * 1_390.625 / 12_000
        var markPhase = 0.0, spacePhase = 0.0
        var dot = [Int32](), space = [Int32]()
        for _ in 0 ..< dotSamples {
            // CShort: round to nearest, ties to even.
            space.append(.vb(sin(spacePhase) * amplitude))
            dot.append(.vb(sin(markPhase) * amplitude))
            markPhase += markIncrement
            if markPhase > 2 * .pi { markPhase -= 2 * .pi }
            spacePhase += spaceIncrement
            if spacePhase > 2 * .pi { spacePhase -= 2 * .pi }
        }
        func spaces(_ count: Int) -> [Int32] { Array([[Int32]](repeating: space, count: count).joined()) }

        var wave = spaces(6)
        for character in text.uppercased() {
            guard let index = alphabet.firstIndex(of: character) else {
                wave += spaces(6)
                wave += spaces(3)
                continue
            }
            let pattern = patterns[index]
            var mask = 0x4000_0000
            while mask > 0, pattern & mask == 0 { mask >>= 1 }
            while mask > 0 {
                wave += pattern & mask != 0 ? dot : space
                mask >>= 1
            }
            wave += spaces(3)
        }
        wave += spaces(3)
        return wave
    }
}
