// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SonoraEQ",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "SharedModels", targets: ["SharedModels"]),
        .library(name: "SonoraDSP", targets: ["SonoraDSP"]),
        .library(name: "PresetManager", targets: ["PresetManager"]),
        .library(name: "RealtimeAudio", targets: ["RealtimeAudio"]),
        .library(name: "AudioRouting", targets: ["AudioRouting"]),
        .library(name: "AudioEngine", targets: ["AudioEngine"]),
        .executable(name: "SonoraCLI", targets: ["SonoraCLI"]),
    ],
    targets: [
        .target(name: "SharedModels", path: "Packages/SharedModels"),
        .target(
            name: "SonoraDSP",
            dependencies: ["SharedModels"],
            path: "Packages/SonoraDSP"
        ),
        .target(
            name: "PresetManager",
            dependencies: ["SharedModels"],
            path: "Packages/PresetManager"
        ),
        .target(name: "RealtimeAudio", path: "Packages/RealtimeAudio"),
        .target(
            name: "AudioRouting",
            dependencies: ["RealtimeAudio"],
            path: "Packages/AudioRouting"
        ),
        .target(
            name: "AudioEngine",
            dependencies: ["AudioRouting", "RealtimeAudio", "SharedModels", "SonoraDSP"],
            path: "Packages/AudioEngine"
        ),
        .executableTarget(
            name: "SonoraCLI",
            dependencies: ["AudioEngine", "PresetManager", "SharedModels", "SonoraDSP"],
            path: "Apps/SonoraCLI",
            exclude: ["Info.plist", "README.md", "run.py", "test-launcher.py"]
        ),
        // M1 experiment. No production target may depend on these.
        .target(name: "RealtimeCore", path: "Experiments/AudioRouting/RealtimeCore"),
        .target(
            name: "RoutingSupport",
            dependencies: ["RealtimeCore", "SonoraDSP"],
            path: "Experiments/AudioRouting/RoutingSupport"
        ),
        .executableTarget(
            name: "RoutingExperiment",
            dependencies: ["RealtimeCore", "RoutingSupport"],
            path: "Experiments/AudioRouting/RoutingExperiment"
        ),
        .testTarget(
            name: "AudioRoutingExperimentTests",
            dependencies: ["RealtimeCore", "RoutingSupport"]
        ),
        .testTarget(name: "SharedModelsTests", dependencies: ["SharedModels"]),
        .testTarget(name: "SonoraDSPTests", dependencies: ["SonoraDSP", "SharedModels"]),
        .testTarget(
            name: "RealtimeAudioTests",
            dependencies: ["RealtimeAudio", "SharedModels", "SonoraDSP"]
        ),
        .testTarget(
            name: "AudioEngineTests",
            dependencies: [
                "AudioEngine", "AudioRouting", "RealtimeAudio", "SharedModels", "SonoraDSP",
                "PresetManager", "SonoraCLI",
            ]
        ),
        .testTarget(name: "AudioRoutingTests", dependencies: ["AudioRouting", "RealtimeAudio"]),
        .testTarget(
            name: "PresetManagerTests",
            dependencies: ["PresetManager", "SharedModels", "SonoraDSP"]
        ),
    ]
)
