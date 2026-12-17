// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dive",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DiveCore"),
        .executableTarget(name: "Dive", dependencies: ["DiveCore"]),
        .testTarget(name: "DiveCoreTests", dependencies: ["DiveCore"]),
    ]
)
