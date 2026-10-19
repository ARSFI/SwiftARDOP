//
//  ReedSolomon.swift
//  ARDOPCore
//
//  Systematic shortened RS(255, k) encoder over GF(256), ported from
//  ARDOP_Win/ReedSoloman8.vb at ARDOP 1.0.2.8 (5d8cfeb).
//
//  The underlying algorithm was adapted by ARDOP_Win from work by Simon
//  Rockliff (1991). His attribution and distribution condition are retained.
//

import Foundation

/// A systematic GF(256) Reed–Solomon encoder used by classic ARDOP frames.
///
/// The result contains the original payload followed by `2 * corrections` parity
/// symbols. Payloads shorter than the code's full message length are encoded as
/// shortened codes exactly as ARDOP_Win does.
public struct ARDOPReedSolomonEncoder: Sendable {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedCorrectionCount(Int)
        case payloadTooLong(maximum: Int, actual: Int)
    }

    public let corrections: Int
    public let maximumPayloadLength: Int

    private let alphaTo: [UInt8]
    private let indexOf: [Int]
    private let generator: [Int]

    public init(corrections: Int) throws {
        guard (1 ... 127).contains(corrections) else {
            throw Error.unsupportedCorrectionCount(corrections)
        }

        self.corrections = corrections
        maximumPayloadLength = 255 - (2 * corrections)

        var alphaTo = Array(repeating: UInt8.zero, count: 256)
        var indexOf = Array(repeating: 0, count: 256)
        let primitivePolynomial = [1, 0, 1, 1, 1, 0, 0, 0, 1]
        var mask = 1
        var alphaAtEight = 0

        for index in 0 ..< 8 {
            alphaTo[index] = UInt8(mask)
            indexOf[mask] = index
            if primitivePolynomial[index] != 0 { alphaAtEight ^= mask }
            mask <<= 1
        }
        alphaTo[8] = UInt8(alphaAtEight)
        indexOf[alphaAtEight] = 8
        mask >>= 1

        for index in 9 ..< 255 {
            let previous = Int(alphaTo[index - 1])
            let value = previous >= mask ? alphaAtEight ^ ((previous ^ mask) << 1) : previous << 1
            alphaTo[index] = UInt8(value)
            indexOf[value] = index
        }
        alphaTo[255] = alphaTo[0]
        indexOf[0] = -1
        self.alphaTo = alphaTo
        self.indexOf = indexOf

        let parityLength = 2 * corrections
        var generator = Array(repeating: 0, count: parityLength + 1)
        generator[0] = 2
        generator[1] = 1
        if parityLength >= 2 {
            for index in 2 ... parityLength {
                generator[index] = 1
                for coefficient in stride(from: index - 1, through: 1, by: -1) {
                    generator[coefficient] = generator[coefficient] == 0
                        ? generator[coefficient - 1]
                        : generator[coefficient - 1] ^ Int(alphaTo[(indexOf[generator[coefficient]] + index) % 255])
                }
                generator[0] = Int(alphaTo[(indexOf[generator[0]] + index) % 255])
            }
        }
        self.generator = generator.map { indexOf[$0] }
    }

    public func encode(_ payload: [UInt8]) throws -> [UInt8] {
        guard payload.count <= maximumPayloadLength else {
            throw Error.payloadTooLong(maximum: maximumPayloadLength, actual: payload.count)
        }

        let parityLength = 2 * corrections
        let paddedPayload = Array(repeating: UInt8.zero, count: maximumPayloadLength - payload.count) + payload
        var parity = Array(repeating: UInt8.zero, count: parityLength)

        for symbol in paddedPayload.reversed() {
            let feedback = indexOf[Int(symbol ^ parity[parityLength - 1])]
            if feedback != -1 {
                for index in stride(from: parityLength - 1, through: 1, by: -1) {
                    parity[index] = generator[index] == -1
                        ? parity[index - 1]
                        : parity[index - 1] ^ alphaTo[(generator[index] + feedback) % 255]
                }
                parity[0] = alphaTo[(generator[0] + feedback) % 255]
            } else {
                for index in stride(from: parityLength - 1, through: 1, by: -1) {
                    parity[index] = parity[index - 1]
                }
                parity[0] = 0
            }
        }

        return payload + parity
    }
}

/// Receive-side decoder for classic shortened RS(255, k) codewords.
public struct ARDOPReedSolomonDecoder: Sendable {
    public enum Result: Sendable, Equatable {
        case valid(payload: [UInt8])
        case requiresCorrection
        case invalidLength
    }

    public let corrections: Int

    private let alphaTo: [UInt8]
    private let indexOf: [Int]

    public init(corrections: Int) throws {
        guard (1 ... 127).contains(corrections) else {
            throw ARDOPReedSolomonEncoder.Error.unsupportedCorrectionCount(corrections)
        }
        self.corrections = corrections

        var alphaTo = Array(repeating: UInt8.zero, count: 256)
        var indexOf = Array(repeating: 0, count: 256)
        let polynomial = [1, 0, 1, 1, 1, 0, 0, 0, 1]
        var mask = 1
        var alphaAtEight = 0
        for index in 0 ..< 8 {
            alphaTo[index] = UInt8(mask)
            indexOf[mask] = index
            if polynomial[index] != 0 { alphaAtEight ^= mask }
            mask <<= 1
        }
        alphaTo[8] = UInt8(alphaAtEight)
        indexOf[alphaAtEight] = 8
        mask >>= 1
        for index in 9 ..< 255 {
            let prior = Int(alphaTo[index - 1])
            let value = prior >= mask ? alphaAtEight ^ ((prior ^ mask) << 1) : prior << 1
            alphaTo[index] = UInt8(value)
            indexOf[value] = index
        }
        alphaTo[255] = alphaTo[0]
        indexOf[0] = -1
        self.alphaTo = alphaTo
        self.indexOf = indexOf
    }

    public func decode(_ codeword: [UInt8]) -> Result {
        let parityLength = corrections * 2
        guard codeword.count >= parityLength + 1, codeword.count <= 255 else { return .invalidLength }
        let start = 255 - codeword.count
        let padded = Array(repeating: UInt8.zero, count: start) + codeword

        guard let corrected = correct(padded, parityLength: parityLength), hasZeroSyndromes(corrected, parityLength: parityLength) else {
            return .requiresCorrection
        }
        return .valid(payload: Array(corrected[start ..< 255 - parityLength]))
    }

    /// Port of ARDOP_Win's Berlekamp error-location and Forney error-value steps.
    /// Symbols are in the full 255-symbol codeword order; shortened leading zeros
    /// are restored by the caller before entering this routine.
    private func correct(_ received: [UInt8], parityLength: Int) -> [UInt8]? {
        let recd = received.map { indexOf[Int($0)] }
        var syndromes = Array(repeating: -1, count: parityLength + 1)
        var hasError = false

        for syndromeIndex in 1 ... parityLength {
            var syndrome: UInt8 = 0
            for symbolIndex in 0 ..< 255 where recd[symbolIndex] != -1 {
                syndrome ^= alphaTo[(recd[symbolIndex] + syndromeIndex * symbolIndex) % 255]
            }
            if syndrome != 0 { hasError = true }
            syndromes[syndromeIndex] = indexOf[Int(syndrome)]
        }
        guard hasError else { return received }

        var elp = Array(repeating: Array(repeating: -1, count: parityLength + 1), count: parityLength + 2)
        var discrepancy = Array(repeating: -1, count: parityLength + 2)
        var degree = Array(repeating: 0, count: parityLength + 2)
        var uMinusDegree = Array(repeating: 0, count: parityLength + 2)
        discrepancy[0] = 0
        discrepancy[1] = syndromes[1]
        elp[0][0] = 0
        elp[1][0] = 1
        for index in 1 ..< parityLength {
            elp[0][index] = -1
            elp[1][index] = 0
        }
        uMinusDegree[0] = -1
        var u = 0

        repeat {
            u += 1
            if discrepancy[u] == -1 {
                degree[u + 1] = degree[u]
                for index in 0 ... degree[u] {
                    elp[u + 1][index] = elp[u][index]
                    elp[u][index] = indexOf[elp[u][index]]
                }
            } else {
                var q = u - 1
                while q > 0 && discrepancy[q] == -1 { q -= 1 }
                if q > 0 {
                    for index in stride(from: q - 1, through: 0, by: -1) {
                        if discrepancy[index] != -1 && uMinusDegree[q] < uMinusDegree[index] { q = index }
                    }
                }
                degree[u + 1] = max(degree[u], degree[q] + u - q)
                for index in 0 ..< parityLength { elp[u + 1][index] = 0 }
                for index in 0 ... degree[q] where elp[q][index] != -1 {
                    let exponent = (discrepancy[u] + 255 - discrepancy[q] + elp[q][index]) % 255
                    elp[u + 1][index + u - q] = Int(alphaTo[exponent])
                }
                for index in 0 ... degree[u] {
                    elp[u + 1][index] ^= elp[u][index]
                    elp[u][index] = indexOf[elp[u][index]]
                }
            }
            uMinusDegree[u + 1] = u - degree[u + 1]
            if u < parityLength {
                var next = syndromes[u + 1] == -1 ? UInt8.zero : alphaTo[syndromes[u + 1]]
                if degree[u + 1] > 0 {
                    for index in 1 ... degree[u + 1] where syndromes[u + 1 - index] != -1 && elp[u + 1][index] != 0 {
                        next ^= alphaTo[(syndromes[u + 1 - index] + indexOf[elp[u + 1][index]]) % 255]
                    }
                }
                discrepancy[u + 1] = indexOf[Int(next)]
            }
        } while u < parityLength && degree[u + 1] <= corrections

        u += 1
        guard degree[u] <= corrections else { return nil }
        for index in 0 ... degree[u] { elp[u][index] = indexOf[elp[u][index]] }

        var roots: [Int] = []
        var locations: [Int] = []
        var register = Array(repeating: -1, count: degree[u] + 1)
        if degree[u] > 0 {
            for index in 1 ... degree[u] { register[index] = elp[u][index] }
        }
        for index in 1 ... 255 {
            var q: UInt8 = 1
            if degree[u] > 0 {
                for coefficient in 1 ... degree[u] where register[coefficient] != -1 {
                    register[coefficient] = (register[coefficient] + coefficient) % 255
                    q ^= alphaTo[register[coefficient]]
                }
            }
            if q == 0 {
                roots.append(index)
                locations.append(255 - index)
            }
        }
        guard roots.count == degree[u] else { return nil }

        var z = Array(repeating: -1, count: degree[u] + 1)
        if degree[u] > 0 {
            for index in 1 ... degree[u] {
                var value: UInt8 = 0
                if syndromes[index] != -1 { value ^= alphaTo[syndromes[index]] }
                if elp[u][index] != -1 { value ^= alphaTo[elp[u][index]] }
                if index > 1 {
                    for prior in 1 ..< index where syndromes[prior] != -1 && elp[u][index - prior] != -1 {
                        value ^= alphaTo[(elp[u][index - prior] + syndromes[prior]) % 255]
                    }
                }
                z[index] = indexOf[Int(value)]
            }
        }

        var corrected = recd.map { $0 == -1 ? UInt8.zero : alphaTo[$0] }
        for errorIndex in locations.indices {
            var error: UInt8 = 1
            if degree[u] > 0 {
                for coefficient in 1 ... degree[u] where z[coefficient] != -1 {
                    error ^= alphaTo[(z[coefficient] + coefficient * roots[errorIndex]) % 255]
                }
            }
            guard error != 0 else { continue }
            var denominator = 0
            for otherIndex in locations.indices where otherIndex != errorIndex {
                let term = 1 ^ alphaTo[(locations[otherIndex] + roots[errorIndex]) % 255]
                guard term != 0 else { return nil }
                denominator += indexOf[Int(term)]
            }
            corrected[locations[errorIndex]] ^= alphaTo[(indexOf[Int(error)] - (denominator % 255) + 255) % 255]
        }
        return corrected
    }

    private func hasZeroSyndromes(_ codeword: [UInt8], parityLength: Int) -> Bool {
        for syndromeIndex in 1 ... parityLength {
            var syndrome: UInt8 = 0
            for symbolIndex in 0 ..< 255 where codeword[symbolIndex] != 0 {
                syndrome ^= alphaTo[(indexOf[Int(codeword[symbolIndex])] + syndromeIndex * symbolIndex) % 255]
            }
            if syndrome != 0 { return false }
        }
        return true
    }
}

// This implementation retains the attribution required by the original author:
// Simon Rockliff, University of Adelaide, 26 June 1991. It may be freely
// modified or distributed provided that the author's contribution is acknowledged.
