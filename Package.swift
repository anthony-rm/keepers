// swift-tools-version: 5.9
import PackageDescription

// Keepers — native macOS rewrite (tasks/swift-rewrite/plan.md, Decision 1).
//
// Three targets, in dependency order:
//   KeepersCore     pure Foundation. The ported engine (grouping, plan,
//                   session fingerprint) plus the contracts the PhotoKit layer
//                   fulfils. No Photos, no AppKit, no SwiftUI — enforced by
//                   scripts/verify_swift.sh so the engine stays unit-testable
//                   on its own, the way triphotos/ is today.
//   KeepersPhotoKit the only target allowed to import Photos.
//   KeepersApp      SwiftUI shell. Thin by design.
//
// macOS 13 (Ventura) minimum — Decision 2; persistent change tokens need it.
let package = Package(
    name: "Keepers",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "KeepersCore", targets: ["KeepersCore"]),
        .library(name: "KeepersPhotoKit", targets: ["KeepersPhotoKit"]),
        .executable(name: "KeepersApp", targets: ["KeepersApp"]),
    ],
    targets: [
        .target(name: "KeepersCore"),
        .target(
            name: "KeepersPhotoKit",
            dependencies: ["KeepersCore"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "KeepersApp",
            dependencies: ["KeepersCore", "KeepersPhotoKit"],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "KeepersCoreTests", dependencies: ["KeepersCore"]),
        .testTarget(name: "KeepersPhotoKitTests", dependencies: ["KeepersPhotoKit"]),
        // Task 10's calibration tool: measures real feature-print distances
        // over the library's groups so thresholds are set from data.
        .executableTarget(
            name: "KeepersCalibrate",
            dependencies: ["KeepersCore", "KeepersPhotoKit"]
        ),
    ]
)
