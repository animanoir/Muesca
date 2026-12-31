// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Muesca",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that does not need AppKit or AVFoundation, so it can be tested alone.
        .target(name: "MuescaCore"),
        .executableTarget(name: "Muesca", dependencies: ["MuescaCore"]),
        .testTarget(name: "MuescaCoreTests", dependencies: ["MuescaCore"]),
    ]
)
