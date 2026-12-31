// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Muesca",
    platforms: [.macOS(.v14)],
    targets: [
        // Names, folders, search, cuts and the database. Needs neither AppKit nor AVFoundation.
        .target(name: "MuescaCore"),
        // Reads and writes audio files.
        .target(name: "MuescaAudio", dependencies: ["MuescaCore"]),
        .executableTarget(name: "Muesca", dependencies: ["MuescaCore", "MuescaAudio"]),
        .testTarget(name: "MuescaCoreTests", dependencies: ["MuescaCore"]),
        .testTarget(name: "MuescaAudioTests", dependencies: ["MuescaAudio"]),
    ]
)
