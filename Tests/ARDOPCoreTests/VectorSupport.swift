//
//  VectorSupport.swift
//  ARDOPCoreTests
//
//  Loads recorded reference waveforms from Tests/ARDOPCoreTests/Vectors.
//

import Foundation
import Testing

struct ReferenceVector {
    struct Metadata: Decodable {
        let frameName: String
        let frameType: UInt8
        let sessionIdentifier: UInt8
        let payloadHex: String
        let payloadLength: Int
    }

    let metadata: Metadata
    let samples: [Int32]

    var payload: [UInt8] {
        stride(from: 0, to: metadata.payloadHex.count, by: 2).map { offset in
            let start = metadata.payloadHex.index(metadata.payloadHex.startIndex, offsetBy: offset)
            return UInt8(metadata.payloadHex[start ..< metadata.payloadHex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    /// Loads `Vectors/<directory>/<name>.wav` and its `.json` sidecar.
    static func load(_ name: String, from directory: String = "ardopcf") throws -> ReferenceVector {
        let base = try #require(Bundle.module.url(forResource: "Vectors", withExtension: nil)).appendingPathComponent(directory)
        let metadata = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: base.appendingPathComponent("\(name).json")))
        let samples = try readWAV(Data(contentsOf: base.appendingPathComponent("\(name).wav")))
        return ReferenceVector(metadata: metadata, samples: samples)
    }

    /// Reads 12 kHz, 16-bit mono PCM WAV data.
    static func readWAV(_ data: Data) throws -> [Int32] {
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        try #require(data.count > 12 && data.prefix(4) == Data("RIFF".utf8))
        var offset = 12
        while offset + 8 <= data.count {
            let id = String(decoding: data[offset ..< offset + 4], as: UTF8.self)
            let size = u32(offset + 4)
            let body = offset + 8
            if id == "fmt " {
                try #require(u16(body) == 1 && u16(body + 2) == 1 && u32(body + 4) == 12_000 && u16(body + 14) == 16)
            } else if id == "data" {
                let end = min(body + size, data.count)
                return stride(from: body, to: end - 1, by: 2).map { Int32(Int16(bitPattern: UInt16(u16($0)))) }
            }
            offset = body + size + (size & 1)
        }
        throw NSError(domain: "ReferenceVector", code: 1, userInfo: [NSLocalizedDescriptionKey: "no data chunk"])
    }
}
