// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "JustPrint",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "JustPrint", targets: ["JustPrint"]),
    ],
    targets: [
        // Everything that does not need a window: file formats, geometry, printer protocol.
        .target(name: "JustPrintCore"),
        // The SwiftUI app.
        .executableTarget(name: "JustPrint", dependencies: ["JustPrintCore"]),
        // Developer command-line tool for checking the slicing pipeline.
        .executableTarget(name: "jptool", dependencies: ["JustPrintCore"]),
        .testTarget(name: "JustPrintCoreTests", dependencies: ["JustPrintCore"], resources: [.copy("Fixtures")]),
    ]
)
