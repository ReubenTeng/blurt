// swift-tools-version: 6.0
// Blurt — local-first dictation for macOS. Builds with Command Line Tools only (`swift build`); no Xcode required.
import PackageDescription

let package = Package(
    name: "Blurt",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Blurt", targets: ["BlurtApp"]),
        .executable(name: "blurt-eval", targets: ["blurt-eval"]),
        .executable(name: "blurt-tests", targets: ["blurt-tests"]),
    ],
    dependencies: [
        // Workstreams add their dependencies here (keep edits to your own lines to ease merging).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.1.1"),
    ],
    targets: [
        // Shared contracts. Owned by the orchestrator: change only via the plan's change process.
        .target(name: "BlurtCore"),

        // WS1 — mic capture, VAD, levels.
        .target(name: "BlurtAudio", dependencies: ["BlurtCore"]),
        // WS2 — speech-to-text engines + model downloads.
        .target(
            name: "BlurtASR",
            dependencies: [
                "BlurtCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
        // WS3 — LLM cleanup / command mode.
        .target(name: "BlurtCleanup", dependencies: ["BlurtCore", "llama"], resources: [.process("Resources")]),
        .binaryTarget(name: "llama",
                      url: "https://github.com/ggml-org/llama.cpp/releases/download/b12359/llama-b12359-xcframework.zip",
                      checksum: "25eebedbbdef004c2da2bf4fd8daa77324d6db91bbff24d19d9da0942cbfd1b9"),
        // WS4 — hotkeys, accessibility context, text insertion.
        .target(name: "BlurtSystem", dependencies: ["BlurtCore"]),
        // WS7 — meeting notes: system-audio + mic capture, live transcription, diarization, meeting detection.
        .target(name: "BlurtMeetings", dependencies: ["BlurtCore", "BlurtAudio", "BlurtASR", .product(name: "FluidAudio", package: "FluidAudio")]),
        // WS5 — menu bar app, HUD, settings, history, pipeline wiring.
        .executableTarget(
            name: "BlurtApp",
            dependencies: ["BlurtCore", "BlurtAudio", "BlurtASR", "BlurtCleanup", "BlurtSystem", "BlurtMeetings"]
        ),
        // WS6 — accuracy + latency benchmark CLI.
        .executableTarget(
            name: "blurt-eval",
            dependencies: ["BlurtCore", "BlurtAudio", "BlurtASR", "BlurtCleanup"]
        ),

        // Test runner (CLT has no XCTest/swift-testing). Each workstream adds `<Module>Tests.swift` here
        // and registers its cases in `TestRegistry.swift`. Run: `swift run blurt-tests [filter]`.
        .executableTarget(
            name: "blurt-tests",
            dependencies: ["BlurtCore", "BlurtAudio", "BlurtASR", "BlurtCleanup", "BlurtSystem", "BlurtMeetings"]
        ),
    ]
)
