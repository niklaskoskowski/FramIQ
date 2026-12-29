// swift-tools-version: 6.2
import PackageDescription

// Lensfun stays a library of its own (LGPL 3), so it can be replaced without touching FramIQ. See README.md.
let package = Package(
    name: "Lensfun",
    platforms: [.macOS(.v26)],
    products: [.library(name: "Lensfun", type: .dynamic, targets: ["Lensfun"])],
    targets: [
        .target(
            name: "Lensfun",
            cxxSettings: [.headerSearchPath("."), .headerSearchPath("lensfun"), .headerSearchPath("glib"), .disableWarning("everything")],
            linkerSettings: [.linkedLibrary("expat")]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
