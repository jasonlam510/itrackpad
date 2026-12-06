// swift-tools-version: 6.0
// Copyright (c) 2026 iTrackpad contributors. MIT License.

import PackageDescription

let package = Package(
    name: "iTrackpadDesktop",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "iTrackpadDesktopBluetooth",
            targets: ["iTrackpadDesktopBluetooth"]
        ),
    ],
    dependencies: [
        .package(path: "../../Packages/iTrackpadProtocol"),
    ],
    targets: [
        .target(
            name: "iTrackpadDesktopBluetooth",
            dependencies: [
                .product(name: "iTrackpadProtocol", package: "iTrackpadProtocol"),
            ]
        ),
        .testTarget(
            name: "iTrackpadDesktopBluetoothTests",
            dependencies: [
                "iTrackpadDesktopBluetooth",
                .product(name: "iTrackpadProtocol", package: "iTrackpadProtocol"),
            ]
        ),
    ]
)
