// swift-tools-version: 6.2
import PackageDescription

// Swift 6 language mode (tools-version 6.x) enables strict concurrency checking by default.
let package = Package(
    name: "MiniMateKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "MMCore", targets: ["MMCore"]),
        .library(name: "MMDiagnostics", targets: ["MMDiagnostics"]),
        .library(name: "MMSecurity", targets: ["MMSecurity"]),
        .library(name: "MMPerception", targets: ["MMPerception"]),
        .library(name: "MMEmotion", targets: ["MMEmotion"]),
        .library(name: "MMAvatar", targets: ["MMAvatar"]),
        .library(name: "MMAudio", targets: ["MMAudio"]),
        .library(name: "MMConversation", targets: ["MMConversation"]),
        .library(name: "MMMemory", targets: ["MMMemory"]),
        .library(name: "MMPhoto", targets: ["MMPhoto"]),
        .executable(name: "mm-probe", targets: ["MMProbeCLI"]),
    ],
    targets: [
        .target(name: "MMCore"),
        .target(name: "MMDiagnostics", dependencies: ["MMCore"]),
        .target(name: "MMSecurity"),
        .target(name: "MMPerception", dependencies: ["MMCore"]),
        .target(name: "MMEmotion", dependencies: ["MMCore", "MMPerception"], resources: [.process("Resources")]),
        .target(name: "MMAvatar", dependencies: ["MMCore", "MMEmotion"]),
        .target(name: "MMAudioObjC"),
        .target(name: "MMAudio", dependencies: ["MMCore", "MMAudioObjC"]),
        .target(
            name: "MMConversation",
            dependencies: ["MMCore", "MMAudio", "MMSecurity"],
            resources: [.process("Resources")],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .target(name: "MMMemory", dependencies: ["MMCore"]),
        .target(name: "MMPhoto", dependencies: ["MMCore", "MMPerception"]),
        .target(
            name: "MMProbeCore",
            dependencies: ["MMCore", "MMAudio", "MMConversation", "MMSecurity", "MMMemory"]
        ),
        .executableTarget(
            name: "MMProbeCLI",
            dependencies: ["MMProbeCore"]
        ),
        .testTarget(name: "MMCoreTests", dependencies: ["MMCore"]),
        .testTarget(name: "MMDiagnosticsTests", dependencies: ["MMDiagnostics"]),
        .testTarget(name: "MMSecurityTests", dependencies: ["MMSecurity"]),
        .testTarget(name: "MMPerceptionTests", dependencies: ["MMPerception", "MMCore"]),
        .testTarget(name: "MMEmotionTests", dependencies: ["MMEmotion", "MMAvatar", "MMCore", "MMPerception"]),
        .testTarget(name: "MMAvatarTests", dependencies: ["MMAvatar", "MMCore", "MMEmotion"]),
        .testTarget(name: "MMAudioTests", dependencies: ["MMAudio", "MMCore"]),
        .testTarget(
            name: "MMConversationTests",
            dependencies: ["MMConversation", "MMAudio", "MMCore", "MMSecurity", "MMProbeCore", "MMMemory"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "MMMemoryTests", dependencies: ["MMMemory", "MMCore", "MMConversation"]),
        .testTarget(name: "MMPhotoTests", dependencies: ["MMPhoto", "MMCore", "MMPerception"]),
    ]
)
