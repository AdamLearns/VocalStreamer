// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VocalStreamer",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "VocalStreamerCore", dependencies: ["VocalStreamerSpeech"]),
        .target(name: "VocalStreamerSpeech"),
        .executableTarget(
            name: "VocalStreamer",
            dependencies: ["VocalStreamerCore", "VocalStreamerSpeech"]
        ),
        .executableTarget(name: "SpeechCheck", dependencies: ["VocalStreamerSpeech"]),
        .testTarget(name: "VocalStreamerCoreTests", dependencies: ["VocalStreamerCore", "VocalStreamerSpeech"]),
    ]
)
