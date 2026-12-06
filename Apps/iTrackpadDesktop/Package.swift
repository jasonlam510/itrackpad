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
        .library(
            name: "iTrackpadDesktopGestures",
            targets: ["iTrackpadDesktopGestures"]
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
        .target(
            name: "iTrackpadDesktopGestures",
            dependencies: [
                .product(name: "iTrackpadProtocol", package: "iTrackpadProtocol"),
                "iTrackpadDesktopBluetooth",
            ]
        ),
        .testTarget(
            name: "iTrackpadDesktopBluetoothTests",
            dependencies: [
                "iTrackpadDesktopBluetooth",
                .product(name: "iTrackpadProtocol", package: "iTrackpadProtocol"),
            ]
        ),
        .testTarget(
            name: "iTrackpadDesktopGesturesTests",
            dependencies: [
                "iTrackpadDesktopGestures",
                "iTrackpadDesktopBluetooth",
                .product(name: "iTrackpadProtocol", package: "iTrackpadProtocol"),
            ]
        ),
    ]
)
