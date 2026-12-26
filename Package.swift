// swift-tools-version:6.0
// Rocky — Mac gesture control. The product name lives in Sources/Rocky/App/Brand.swift
// and in scripts/build_app.sh so it can be renamed without refactoring.
import PackageDescription

let package = Package(
    name: "Rocky",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Rocky", targets: ["Rocky"]),
        .executable(name: "RockySelfTest", targets: ["RockySelfTest"]),
    ],
    targets: [
        // Pure logic: hand model, features, gesture state machine, activation logic, thresholds.
        // No AVFoundation / Vision / AppKit imports, so it can be tested without a camera.
        .target(name: "RockyCore", path: "Sources/RockyCore"),
        // The menu-bar app.
        .executableTarget(
            name: "Rocky",
            dependencies: ["RockyCore"],
            path: "Sources/Rocky",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        // Classifier + activation tests runnable with Command Line Tools only (`swift run RockySelfTest`).
        .executableTarget(name: "RockySelfTest", dependencies: ["RockyCore"], path: "Tests/RockySelfTest"),
    ]
)
