// swift-tools-version: 6.0
import PackageDescription

/// Penda's interface (phase 4): design tokens, the Geist font, the board icons and the studio
/// layout, shared by the app and the offscreen snapshot tool.
let package = Package(
    name: "PendaUI",
    platforms: [
        .macOS("26.0"),
    ],
    products: [
        .library(name: "PendaUI", targets: ["PendaUI"]),
        .library(name: "PendaStudio", targets: ["PendaStudio"]),
        .executable(name: "penda-ui-snapshot", targets: ["penda-ui-snapshot"]),
    ],
    dependencies: [
        .package(path: "../PendaEngine"),
    ],
    targets: [
        .target(
            name: "PendaUI",
            resources: [
                .process("Resources/Icons.xcassets"),
                .copy("Resources/Fonts"),
                // Engine stills of each material and Welcome's backdrop (step 4.4), made by
                // penda-ui-snapshot `previews`.
                .copy("Resources/Previews"),
            ]
        ),
        // The studio's tools on the engine (step 4.2): the dock, All tools and the tool panels,
        // each control bound to the engine setting it represents.
        .target(
            name: "PendaStudio",
            dependencies: [
                "PendaUI",
                .product(name: "PendaEngine", package: "PendaEngine"),
            ]
        ),
        .executableTarget(
            name: "penda-ui-snapshot",
            dependencies: [
                "PendaUI",
                "PendaStudio",
                .product(name: "PendaEngine", package: "PendaEngine"),
                .product(name: "PendaScenes", package: "PendaEngine"),
            ]
        ),
        .testTarget(
            name: "PendaUITests",
            dependencies: [
                "PendaUI",
                "PendaStudio",
                .product(name: "PendaEngine", package: "PendaEngine"),
            ],
            // Step HT1: real hand sessions replayed in tests.
            resources: [.copy("Fixtures")]
        ),
    ]
)
