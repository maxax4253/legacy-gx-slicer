// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LegacyGXSlicer",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "LegacyGXSlicer", targets: ["LegacyGXSlicer"]),
    ],
    targets: [
        // Everything that does not need a window: file formats, geometry, printer protocol.
        .target(name: "GXSlicerCore"),
        // The SwiftUI app.
        .executableTarget(name: "LegacyGXSlicer", dependencies: ["GXSlicerCore"]),
        // Developer command-line tool for checking the slicing pipeline.
        .executableTarget(name: "gxtool", dependencies: ["GXSlicerCore"]),
        .testTarget(name: "GXSlicerCoreTests", dependencies: ["GXSlicerCore"], resources: [.copy("Fixtures")]),
    ]
)
