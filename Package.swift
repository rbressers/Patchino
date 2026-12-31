// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Patchino",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Patchino"),
        .testTarget(name: "PatchinoTests", dependencies: ["Patchino"]),
    ]
)
