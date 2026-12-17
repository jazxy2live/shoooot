// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shoooot",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ShooootCore"),
        .executableTarget(name: "Shoooot", dependencies: ["ShooootCore"]),
        .testTarget(name: "ShooootCoreTests", dependencies: ["ShooootCore"]),
    ]
)
