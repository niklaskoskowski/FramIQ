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
        // Libraries of their own because of their license (LGPL).
        .package(path: "Libraries/LibRaw"),
        .package(path: "Libraries/Lensfun"),
    ],
    targets: [
        .target(name: "FramIQCore"),
        .target(name: "PerformanceKit", dependencies: ["FramIQCore"]),
        .target(name: "CullingKit", dependencies: ["FramIQCore"]),
        .target(name: "ProjectStore", dependencies: ["FramIQCore", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "RAWFallback", dependencies: [.product(name: "LibRaw", package: "LibRaw")]),
        .target(name: "LensKit", dependencies: ["RAWFallback", .product(name: "Lensfun", package: "Lensfun")], resources: [.copy("Database")]),
        .target(name: "ImportKit", dependencies: ["FramIQCore", "RAWFallback"]),
        .target(name: "AnalysisKit", dependencies: ["FramIQCore"]),
        .target(name: "DevelopKit", dependencies: ["FramIQCore", "RAWFallback", "LensKit"]),
        .target(name: "ExportKit", dependencies: ["FramIQCore", "DevelopKit", "ImportKit"]),
        .target(name: "Engine", dependencies: [
            "FramIQCore", "PerformanceKit", "CullingKit", "ProjectStore", "LensKit",
            "ImportKit", "AnalysisKit", "DevelopKit", "ExportKit", "PeopleKit", "RetouchKit", "CaptionKit", "StyleKit", "WebServer", "SiteKit", "CameraKit", "ModelKit",
        ]),
        .target(name: "PeopleKit", dependencies: ["FramIQCore"]),
        // Covering removed objects takes minutes without optimization, also in tests.
        .target(name: "RetouchKit", dependencies: ["FramIQCore"], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .target(name: "CaptionKit", dependencies: ["FramIQCore", "AnalysisKit"]),
        .target(name: "StyleKit", dependencies: ["FramIQCore", "CullingKit"]),
        .target(name: "WebServer", dependencies: ["FramIQCore", .product(name: "Hummingbird", package: "hummingbird")], resources: [.copy("Resources")]),
        .target(name: "SiteKit", dependencies: ["FramIQCore", "WebServer"], resources: [.copy("Resources")]),
        .target(name: "UpdateKit"),
        .target(name: "CameraKit"),
        .target(name: "ModelKit"),
        .target(name: "DemoKit"),
        .executableTarget(name: "framiqctl", dependencies: ["Engine", "DemoKit"]),
        .testTarget(name: "CullingKitTests", dependencies: ["CullingKit", "PerformanceKit"]),
        .testTarget(name: "DevelopKitTests", dependencies: ["DevelopKit", "DemoKit"]),
        .testTarget(name: "LensKitTests", dependencies: ["LensKit", "RAWFallback", "DemoKit"]),
        .testTarget(name: "AnalysisKitTests", dependencies: ["AnalysisKit"]),
        .testTarget(name: "PeopleKitTests", dependencies: ["PeopleKit"]),
        .testTarget(name: "RetouchKitTests", dependencies: ["RetouchKit"]),
        .testTarget(name: "StyleKitTests", dependencies: ["StyleKit"]),
        .testTarget(name: "WebServerTests", dependencies: ["WebServer"]),
        .testTarget(name: "SiteKitTests", dependencies: ["SiteKit"]),
        .testTarget(name: "CameraKitTests", dependencies: ["CameraKit"]),
        .testTarget(name: "ModelKitTests", dependencies: ["ModelKit"]),
        .testTarget(name: "UpdateKitTests", dependencies: ["UpdateKit"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine", "DemoKit"]),
    ],
    swiftLanguageModes: [.v6]
)
