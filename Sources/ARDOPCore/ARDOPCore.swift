//
//  ARDOPCore.swift
//  ARDOPCore
//
//  DSP and framing for the ARDOP waveform: frame types, 4FSK / PSK /
//  16QAM modulation and demodulation, Reed-Solomon FEC, FFT (Accelerate).
//
//  Deterministic value-type code — no audio I/O, no actors — so every
//  piece can be tested against recorded ARDOP_Win waveforms.
//
//  Upstream: ARDOP_Win/EncodeModulate.vb, DemodulateDecode12K.vb,
//  FrameInfo.vb, ReedSoloman8.vb, FFT.vb, AudioResampler.vb.
//

import Foundation

/// Namespace for ARDOP waveform constants shared by every layer.
public enum ARDOPCore {
    /// The modem's internal sample rate (ARDOP_Win "12K" processing).
    public static let modemSampleRate = 12_000
}
