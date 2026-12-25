// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ElementLab",
    platforms: [.macOS(.v14), .iOS(.v16)],
    products: [
        .library(name: "ElementDetection", targets: ["ElementDetection"]),
        .executable(name: "ElementLab", targets: ["ElementLab"])
    ],
    targets: [
        .target(name: "ElementDetection"),
        .executableTarget(name: "ElementLab", dependencies: ["ElementDetection"]),
        .executableTarget(name: "FeedBench", dependencies: ["ElementDetection"], path: "Benchmarks/Swift"),
        .testTarget(name: "ElementDetectionTests", dependencies: ["ElementDetection"])
    ]
)
