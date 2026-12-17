// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shoooot",
    platforms: [.macOS(.v14)],
    targets: [
        // The bridge to other networks. `far/build.sh mac` builds it from ../far into Far/.
        .target(
            name: "CShoooootFar",
            linkerSettings: [
                .unsafeFlags(["-L", "\(Context.packageDirectory)/Far"]),
                .linkedLibrary("shoooot_far"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Security"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(name: "ShooootCore", dependencies: ["CShoooootFar"]),
        .executableTarget(name: "Shoooot", dependencies: ["ShooootCore"]),
        .testTarget(name: "ShooootCoreTests", dependencies: ["ShooootCore"]),
    ]
)
