// swift-tools-version: 6.2
// Developer tools for SwiftARDOP.  Kept out of the library package so
// MacWinlink never builds or links them.

import PackageDescription

let package = Package(
    name: "SwiftARDOPTools",
    platforms: [
        .macOS(.v15)
    ],
    dependencies: [
        .package(path: "../..")
    ],
    targets: [
        // Back-to-back harness: decodes/encodes 12 kHz WAV frames so
        // SwiftARDOP can be compared against ardopcf (and ARDOP_Win captures).
        .executableTarget(
            name: "ardop-b2b",
            dependencies: [
                .product(name: "ARDOP", package: "SwiftARDOP"),
                .product(name: "ARDOPChannel", package: "SwiftARDOP"),
            ],
            path: "Sources/ardop-b2b"
        ),
        // Developer harness: one station on chosen sound devices with the
        // ARDOP_Win-style monitor window (ARDOPMonitorUI).
        .executableTarget(
            name: "ardop-monitor",
            dependencies: [
                .product(name: "ARDOP", package: "SwiftARDOP"),
                .product(name: "ARDOPMonitorUI", package: "SwiftARDOP"),
            ],
            path: "Sources/ardop-monitor"
        ),
    ],
    swiftLanguageModes: [.v6]
)
