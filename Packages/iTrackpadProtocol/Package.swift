// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "iTrackpadProtocol",
    platforms: [
        .iOS(.v16),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "iTrackpadProtocol",
            targets: ["iTrackpadProtocol"]
        ),
    ],
    targets: [
        .target(
            name: "iTrackpadProtocol"
        ),
        .testTarget(
            name: "iTrackpadProtocolTests",
            dependencies: ["iTrackpadProtocol"]
        ),
    ]
)
