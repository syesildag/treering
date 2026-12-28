// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TreeRing",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "ScanCore"),
        .executableTarget(name: "treering-scan", dependencies: ["ScanCore"]),
        .target(name: "TreeRingUI", dependencies: ["ScanCore"]),
        .executableTarget(name: "TreeRing", dependencies: ["TreeRingUI"]),
        .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore"]),
        .testTarget(name: "TreeRingUITests", dependencies: ["TreeRingUI", "ScanCore"]),
    ]
)
