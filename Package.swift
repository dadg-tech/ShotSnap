// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShotSnap",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ShotSnap", targets: ["ShotSnap"])
    ],
    targets: [
        .executableTarget(
            name: "ShotSnap",
            path: "Sources/ShotSnap",
            swiftSettings: [
                .unsafeFlags(["-O", "-whole-module-optimization"], .when(configuration: .release)),
                .enableExperimentalFeature("StrictConcurrency")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Carbon"),
                .linkedFramework("Vision")
            ]
        ),
        .testTarget(name: "ShotSnapTests", dependencies: ["ShotSnap"], path: "Tests/ShotSnapTests")
    ]
)
