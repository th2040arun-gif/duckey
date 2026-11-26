// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CursorForge",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CursorCore", targets: ["CursorCore"]),
        .executable(name: "cursorforge", targets: ["cursorforge"]),
        .executable(name: "cursorforge-helper", targets: ["cursorforge-helper"]),
        .executable(name: "CursorForgeApp", targets: ["CursorForgeApp"]),
    ],
    targets: [
        // Theme loading + the macOS cursor engine. Shared by the CLI and the helper.
        .target(name: "CursorCore"),
        // Command-line tool: apply / reset / status / validate / helper install.
        .executableTarget(name: "cursorforge", dependencies: ["CursorCore"]),
        // Background agent that keeps the active theme applied.
        .executableTarget(name: "cursorforge-helper", dependencies: ["CursorCore"]),
        // The Mac app (SwiftUI). Scripts/build-app.sh wraps it into CursorForge.app.
        .executableTarget(name: "CursorForgeApp", dependencies: ["CursorCore"]),
    ]
)
