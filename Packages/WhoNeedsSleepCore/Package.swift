// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WhoNeedsSleepCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WhoNeedsSleepCore", targets: ["WhoNeedsSleepCore"]),
        // Throwaway M0 proof-spike CLI. Replaced by the real `wns` in M4.
        .executable(name: "wns-spike", targets: ["wns-spike"]),
    ],
    targets: [
        .target(name: "WhoNeedsSleepCore"),
        .executableTarget(name: "wns-spike", dependencies: ["WhoNeedsSleepCore"]),
        .testTarget(name: "WhoNeedsSleepCoreTests", dependencies: ["WhoNeedsSleepCore"]),
    ]
)
