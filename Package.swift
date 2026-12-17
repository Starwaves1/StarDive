// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Stardive",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StardiveCore"),
        .executableTarget(name: "Stardive", dependencies: ["StardiveCore"]),
        .testTarget(name: "StardiveCoreTests", dependencies: ["StardiveCore"], exclude: ["Fixtures"]),
    ]
)
