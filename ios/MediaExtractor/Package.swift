// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MediaExtractorKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "MediaExtractorKit", targets: ["MediaExtractorKit"]),
    ],
    targets: [
        .target(
            name: "MediaExtractorKit",
            path: ".",
            exclude: [
                "App",
                "Photos",
                "UI",
                "WebFallback",
                "Tests",
                "Package.swift",
                "project.yml",
                "README.md",
            ],
            sources: ["Models", "Core", "Network", "Providers", "Media"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MediaExtractorKitTests",
            dependencies: ["MediaExtractorKit"],
            path: "Tests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
