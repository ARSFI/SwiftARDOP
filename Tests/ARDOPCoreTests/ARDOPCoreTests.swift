//
//  ARDOPCoreTests.swift
//  ARDOPCoreTests
//

import Foundation
import Testing
@testable import ARDOPCore

@Suite("ARDOPCore")
struct ARDOPCoreTests {

    @Test("Modem runs at 12 kHz, as ARDOP_Win does")
    func modemSampleRate() {
        #expect(ARDOPCore.modemSampleRate == 12_000)
    }

    @Test("Test-vector resources are bundled")
    func vectorsBundled() throws {
        let url = try #require(Bundle.module.url(forResource: "Vectors", withExtension: nil))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
