// Classic 200 Hz ARDOP transmit filter ported from EncodeModulate.vb (5d8cfeb).
import Foundation

public enum ARDOPFSKTransmitFilter {
    /// Filters a 12 kHz waveform through ARDOP's 200 Hz, 1,500 Hz-centred filter.
    public static func filter200Hz(_ input: [Int32]) -> [Int32] {
        let radius = 0.9995
        let length = 120
        let radiusN = pow(radius, Double(length))
        let radiusSquared = radius * radius
        let coefficients = (14 ... 16).map { 2 * radius * cos(2 * .pi * Double($0) / Double(length)) }
        var output = Array(repeating: Int32.zero, count: input.count)
        var zin1 = 0.0, zin2 = 0.0
        var z1 = Array(repeating: 0.0, count: 3)
        var z2 = Array(repeating: 0.0, count: 3)

        for index in 0 ..< input.count + 60 {
            let zin: Double
            if index < length { zin = Double(input[index]) }
            else if index < input.count { zin = Double(input[index]) - radiusN * Double(input[index - length]) }
            else { zin = -radiusN * Double(input[index - length]) }
            let comb = zin - zin2 * radiusSquared
            zin2 = zin1; zin1 = zin
            if index >= 60 {
                var value = 0.0
                for resonator in 0 ..< 3 {
                    let current = comb + coefficients[resonator] * z1[resonator] - radiusSquared * z2[resonator]
                    z2[resonator] = z1[resonator]; z1[resonator] = current
                    value += resonator == 1 ? -current : 0.7389 * current
                }
                output[index - 60] = Int32(max(-32_700, min(32_700, (value * 0.00833333333).rounded(.toNearestOrEven))))
            } else {
                for resonator in 0 ..< 3 {
                    let current = comb + coefficients[resonator] * z1[resonator] - radiusSquared * z2[resonator]
                    z2[resonator] = z1[resonator]; z1[resonator] = current
                }
            }
        }
        return output
    }

    /// Filters a 12 kHz waveform through ARDOP's 500 Hz, 1,500 Hz-centred filter.
    public static func filter500Hz(_ input: [Int32]) -> [Int32] {
        guard !input.isEmpty else { return [] }
        let radius = 0.9995, length = 120, radiusSquared = radius * radius
        let radiusN = pow(radius, Double(length))
        let coefficients = (12 ... 18).map { 2 * radius * cos(2 * .pi * Double($0) / Double(length)) }
        let weights = [0.10601, -0.59383, 1.0, -1.0, 1.0, -0.59383, 0.10601]
        var output = Array(repeating: Int32.zero, count: input.count)
        var zin1 = 0.0, zin2 = 0.0, z1 = Array(repeating: 0.0, count: 7), z2 = Array(repeating: 0.0, count: 7)
        for index in 0 ..< input.count + 60 {
            let zin = index < length ? Double(input[index]) : (index < input.count ? Double(input[index]) - radiusN * Double(input[index - length]) : -radiusN * Double(input[index - length]))
            let comb = zin - zin2 * radiusSquared; zin2 = zin1; zin1 = zin
            var value = 0.0
            for resonator in 0 ..< 7 {
                let current = comb + coefficients[resonator] * z1[resonator] - radiusSquared * z2[resonator]
                z2[resonator] = z1[resonator]; z1[resonator] = current; value += weights[resonator] * current
            }
            if index >= 60 { output[index - 60] = Int32(max(-32_700, min(32_700, (value * 0.00833333333).rounded(.toNearestOrEven)))) }
        }
        return output
    }
}
