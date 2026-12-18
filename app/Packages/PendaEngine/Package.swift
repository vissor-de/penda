// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PendaEngine",
    platforms: [
        .macOS("26.0"),
        .iOS("26.0"),
    ],
    products: [
        .library(name: "PendaEngine", targets: ["PendaEngine"]),
        .executable(name: "penda-preview", targets: ["penda-preview"]),
        // The scripted scenes, for the UI snapshot tool's canvas frame (step 4.1).
        .library(name: "PendaScenes", targets: ["PendaScenes"]),
    ],
    targets: [
        .target(
            name: "PendaEngine",
            resources: [
                .process("Shaders"),
                .copy("Materials"),
            ]
        ),
        .target(
            name: "PendaScenes",
            dependencies: ["PendaEngine"]
        ),
        .executableTarget(
            name: "penda-preview",
            dependencies: ["PendaEngine", "PendaScenes"]
        ),
        .testTarget(
            name: "PendaEngineTests",
            dependencies: ["PendaEngine", "PendaScenes"]
        ),
    ]
)
