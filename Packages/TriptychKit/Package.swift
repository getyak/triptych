// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TriptychKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "MediaEngine", targets: ["MediaEngine"]),
        .library(name: "AgentHarness", targets: ["AgentHarness"]),
        .library(name: "FilmRenderer", targets: ["FilmRenderer"]),
        .library(name: "LiveActivityKit", targets: ["LiveActivityKit"]),
        .library(name: "AppIntentsKit", targets: ["AppIntentsKit"])
    ],
    targets: [
        .target(name: "MediaEngine"),
        .target(name: "DesignSystem", dependencies: ["MediaEngine"]),
        .target(name: "AgentHarness", dependencies: ["MediaEngine"]),
        .target(name: "FilmRenderer", dependencies: ["MediaEngine"]),
        .target(name: "LiveActivityKit"),
        .target(name: "AppIntentsKit", dependencies: ["MediaEngine"]),
        .testTarget(name: "TriptychKitTests", dependencies: [
            "MediaEngine", "AgentHarness", "FilmRenderer", "LiveActivityKit", "AppIntentsKit"
        ])
    ],
    swiftLanguageModes: [.v6]
)
