// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CanarySupport",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "CanarySupport", targets: ["CanarySupport"]),
    ],
    targets: [
        .target(name: "CanarySupport"),
        .testTarget(name: "CanarySupportTests", dependencies: ["CanarySupport"]),
    ]
)
