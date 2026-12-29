// swift-tools-version: 6.2
import PackageDescription

// LibRaw stays a library of its own (LGPL 2.1), so it can be replaced without touching FramIQ. See README.md.
let package = Package(
    name: "LibRaw",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LibRaw", type: .dynamic, targets: ["LibRaw"])],
    targets: [
        .target(
            name: "LibRaw",
            // Kept for completeness; LibRaw's own Makefile leaves these placeholders out as well.
            exclude: ["src/postprocessing/postprocessing_ph.cpp", "src/preprocessing/preprocessing_ph.cpp", "src/write/write_ph.cpp"],
            cxxSettings: [.headerSearchPath("."), .define("USE_ZLIB"), .disableWarning("everything")],
            linkerSettings: [.linkedLibrary("z")]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
