// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FramIQ",
    defaultLocalization: "de",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "Engine", targets: ["Engine"]),
        .library(name: "UpdateKit", targets: ["UpdateKit"]),
        .executable(name: "framiqctl", targets: ["framiqctl"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.30.0"),
    ],
    targets: [
        .target(name: "FramIQCore"),
        .target(name: "PerformanceKit", dependencies: ["FramIQCore"]),
        .target(name: "CullingKit", dependencies: ["FramIQCore"]),
        .target(name: "ProjectStore", dependencies: ["FramIQCore", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "ImportKit", dependencies: ["FramIQCore"]),
        .target(name: "AnalysisKit", dependencies: ["FramIQCore"]),
        .target(name: "DevelopKit", dependencies: ["FramIQCore"]),
        .target(name: "ExportKit", dependencies: ["FramIQCore", "DevelopKit", "ImportKit"]),
        .target(name: "Engine", dependencies: [
            "FramIQCore", "PerformanceKit", "CullingKit", "ProjectStore",
            "ImportKit", "AnalysisKit", "DevelopKit", "ExportKit", "PeopleKit", "RetouchKit", "CaptionKit", "StyleKit", "WebServer",
        ]),
        .target(name: "PeopleKit", dependencies: ["FramIQCore"]),
        .target(name: "RetouchKit", dependencies: ["FramIQCore"]),
        .target(name: "CaptionKit", dependencies: ["FramIQCore", "AnalysisKit"]),
        .target(name: "StyleKit", dependencies: ["FramIQCore", "CullingKit"]),
        .target(name: "WebServer", dependencies: ["FramIQCore", .product(name: "Hummingbird", package: "hummingbird")], resources: [.copy("Resources")]),
        .target(name: "UpdateKit"),
        .target(name: "DemoKit"),
        .executableTarget(name: "framiqctl", dependencies: ["Engine", "DemoKit"]),
        .testTarget(name: "CullingKitTests", dependencies: ["CullingKit", "PerformanceKit"]),
        .testTarget(name: "DevelopKitTests", dependencies: ["DevelopKit"]),
        .testTarget(name: "AnalysisKitTests", dependencies: ["AnalysisKit"]),
        .testTarget(name: "PeopleKitTests", dependencies: ["PeopleKit"]),
        .testTarget(name: "RetouchKitTests", dependencies: ["RetouchKit"]),
        .testTarget(name: "StyleKitTests", dependencies: ["StyleKit"]),
        .testTarget(name: "WebServerTests", dependencies: ["WebServer"]),
        .testTarget(name: "UpdateKitTests", dependencies: ["UpdateKit"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine", "DemoKit"]),
    ],
    swiftLanguageModes: [.v6]
)
