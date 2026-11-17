// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// SwiftARDOP: a Swift port of the ARDOP TNC for MacWinlink.
//
// Ported from ARSFI's ARDOP_Win (VB.NET, github.com/ARSFI/ARDOP), which
// Winlink Express drives.  See PORTING.md for the file map and the
// upstream commit each Swift file was last synced to.
//
// Layering (lower targets never import higher ones):
//   ARDOPCore      — DSP + framing: modulation, demodulation, FEC, frame
//                    types.  Deterministic, value types, no audio, no actors.
//   ARDOPProtocol  — ARQ state machine, session, busy detection.  Consumes
//                    and produces sample buffers + events.
//   ARDOPAudio     — CoreAudio capture/playback, device-by-UID, 48 kHz ↔
//                    12 kHz resampling, real-time-safe ring buffers.
//   ARDOP          — public API (`ARDOPModem` actor) that MacWinlink imports.
//
// The library product's linkage is left automatic, so consumers link it
// statically — nothing extra to embed or sign in a Mac App Store app.
let package = Package(
    name: "SwiftARDOP",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ARDOP",
            targets: ["ARDOP"]
        ),
        // ARDOP_Win's main-window display (waterfall, constellation, levels,
        // state) as SwiftUI views, for hosts that want the TNC's own monitor.
        .library(
            name: "ARDOPMonitorUI",
            targets: ["ARDOPMonitorUI"]
        ),
        // Test-only HF channel simulator for the tools; MacWinlink does not link it.
        .library(
            name: "ARDOPChannel",
            targets: ["ARDOPChannel"]
        ),
    ],
    targets: [
        // MARK: - Library targets

        .target(
            name: "ARDOPCore",
            path: "Sources/ARDOPCore"
        ),
        .target(
            name: "ARDOPProtocol",
            dependencies: ["ARDOPCore"],
            path: "Sources/ARDOPProtocol"
        ),
        .target(
            name: "ARDOPAudio",
            path: "Sources/ARDOPAudio"
        ),
        .target(
            name: "ARDOP",
            dependencies: ["ARDOPCore", "ARDOPProtocol", "ARDOPAudio"],
            path: "Sources/ARDOP"
        ),
        .target(
            name: "ARDOPMonitorUI",
            dependencies: ["ARDOP"],
            path: "Sources/ARDOPMonitorUI"
        ),
        .target(
            name: "ARDOPChannel",
            path: "Sources/ARDOPChannel"
        ),

        // MARK: - Tests

        .testTarget(
            name: "ARDOPCoreTests",
            dependencies: ["ARDOPCore", "ARDOP", "ARDOPAudio", "ARDOPChannel"],
            path: "Tests/ARDOPCoreTests",
            resources: [.copy("Vectors")]
        ),
        .testTarget(
            name: "ARDOPMonitorUITests",
            dependencies: ["ARDOPMonitorUI"],
            path: "Tests/ARDOPMonitorUITests"
        ),
        .testTarget(
            name: "ARDOPProtocolTests",
            dependencies: ["ARDOPProtocol", "ARDOP", "ARDOPChannel"],
            path: "Tests/ARDOPProtocolTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
