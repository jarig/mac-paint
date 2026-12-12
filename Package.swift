// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacPaint",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacPaint", targets: ["MacPaint"]),
        .library(name: "PaintCore", targets: ["PaintCore"]),
    ],
    targets: [
        .target(name: "PaintCore"),
        .executableTarget(name: "MacPaint", dependencies: ["PaintCore"]),
        .testTarget(name: "PaintCoreTests", dependencies: ["PaintCore"]),
    ],
    swiftLanguageModes: [.v5]
)
