// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WhoNeedsSleepCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WhoNeedsSleepCore", targets: ["WhoNeedsSleepCore"]),
        // The M0 proof-spike CLI, kept as a debug tool. The `wns` command in
        // the app bundle covers normal use.
        .executable(name: "wns-spike", targets: ["wns-spike"]),
    ],
    targets: [
        .target(name: "WhoNeedsSleepCore"),
        .executableTarget(name: "wns-spike", dependencies: ["WhoNeedsSleepCore"]),
        .testTarget(name: "WhoNeedsSleepCoreTests", dependencies: ["WhoNeedsSleepCore"]),
    ]
)
