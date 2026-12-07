// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import iTrackpadDesktopUI

@Suite("DesktopResourcesAndComponents")
@MainActor
struct DesktopResourcesAndComponentsTests {
    private static var packageRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("BluetoothRuneShape builds a bounded portrait path and ignores non-positive rects")
    func bluetoothRuneShapeGeometry() {
        let shape = BluetoothRuneShape()

        let emptyPaths = [
            shape.path(in: .zero),
            shape.path(in: CGRect(x: 0, y: 0, width: 0, height: 24)),
            shape.path(in: CGRect(x: 0, y: 0, width: 24, height: -5)),
        ]
        for path in emptyPaths {
            #expect(path.isEmpty)
        }

        let bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        let path = shape.path(in: bounds)
        #expect(!path.isEmpty)

        let bbox = path.boundingRect
        #expect(bbox.minX >= bounds.minX)
        #expect(bbox.maxX <= bounds.maxX)
        #expect(bbox.minY >= bounds.minY)
        #expect(bbox.maxY <= bounds.maxY)
        #expect(bbox.width > 0)
        #expect(bbox.height > bbox.width)
    }

    @Test("Required macOS SF Symbols resolve cleanly")
    func requiredSymbolsExist() {
        #expect(NSImage(systemSymbolName: "accessibility", accessibilityDescription: nil) != nil)
        #expect(NSImage(systemSymbolName: "hand.tap.fill", accessibilityDescription: nil) != nil)
    }

    @Test("Info.plist declares AppIcon and menu-bar-only LSUIElement configuration")
    func infoPlistDeclaresAppIconAndMenuBarPolicy() throws {
        let plistURL = Self.packageRootURL.appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]

        let dict = try #require(plist)
        #expect(dict["CFBundleIconFile"] as? String == "AppIcon")
        #expect(dict["LSUIElement"] as? Bool == true)
        #expect(dict["CFBundleExecutable"] as? String == "iTrackpadDesktop")
    }

    @Test("AppIcon.icns is a valid multi-resolution macOS icon asset")
    func appIconAssetIsValidICNS() throws {
        let icnsURL = Self.packageRootURL.appendingPathComponent("Resources/AppIcon.icns")
        let data = try Data(contentsOf: icnsURL)
        #expect(data.prefix(4) == Data("icns".utf8))

        let image = try #require(NSImage(contentsOf: icnsURL))
        #expect(image.representations.count > 1)
        #expect(
            image.representations.contains { rep in
                rep.pixelsWide == 1024 && rep.pixelsHigh == 1024
            }
        )
    }
}
