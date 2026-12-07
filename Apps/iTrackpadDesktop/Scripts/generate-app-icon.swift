#!/usr/bin/env swift
// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

private struct IconSlot {
    let filename: String
    let pixelSize: Int
}

private let iconSlots: [IconSlot] = [
    IconSlot(filename: "icon_16x16.png", pixelSize: 16),
    IconSlot(filename: "icon_16x16@2x.png", pixelSize: 32),
    IconSlot(filename: "icon_32x32.png", pixelSize: 32),
    IconSlot(filename: "icon_32x32@2x.png", pixelSize: 64),
    IconSlot(filename: "icon_128x128.png", pixelSize: 128),
    IconSlot(filename: "icon_128x128@2x.png", pixelSize: 256),
    IconSlot(filename: "icon_256x256.png", pixelSize: 256),
    IconSlot(filename: "icon_256x256@2x.png", pixelSize: 512),
    IconSlot(filename: "icon_512x512.png", pixelSize: 512),
    IconSlot(filename: "icon_512x512@2x.png", pixelSize: 1024),
]

private enum IconGenerationError: LocalizedError {
    case failedToCreateGraphicsContext(Int)
    case failedToCreateGradient
    case failedToLoadSymbol(String)
    case failedToEncodePNG(String)
    case iconutilFailed(Int32, String)

    var errorDescription: String? {
        switch self {
        case .failedToCreateGraphicsContext(let size):
            return "Failed to create \(size)x\(size) sRGB CGContext."
        case .failedToCreateGradient:
            return "Failed to create sRGB linear gradient."
        case .failedToLoadSymbol(let name):
            return "Failed to load SF Symbol '\(name)'."
        case .failedToEncodePNG(let filename):
            return "Failed to encode PNG data for \(filename)."
        case .iconutilFailed(let status, let stderr):
            return "iconutil exited with status \(status): \(stderr)"
        }
    }
}

private func renderIconPNG(pixelSize: Int, filename: String) throws -> Data {
    let size = CGFloat(pixelSize)
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: pixelSize,
              height: pixelSize,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else {
        throw IconGenerationError.failedToCreateGraphicsContext(pixelSize)
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = size * (100.0 / 1024.0)
    let bodySize = size - (2.0 * inset)
    let squircleRect = CGRect(x: inset, y: inset, width: bodySize, height: bodySize)
    let cornerRadius = bodySize * 0.2237
    let squirclePath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .path(in: squircleRect)
        .cgPath

    // Drop shadow pass in unflipped bottom-up CoreGraphics coordinates.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.012),
        blur: size * 0.028,
        color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28)
    )
    ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1.0))
    ctx.addPath(squirclePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient fill and inner subtle rim highlight clipped to the squircle.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let gradientColors = [
        CGColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1.0),
        CGColor(srgbRed: 0.00, green: 0.39, blue: 0.90, alpha: 1.0),
    ] as CFArray
    let locations: [CGFloat] = [0.0, 1.0]
    guard let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations) else {
        throw IconGenerationError.failedToCreateGradient
    }

    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: squircleRect.minX, y: squircleRect.maxY),
        end: CGPoint(x: squircleRect.maxX, y: squircleRect.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.20))
    ctx.setLineWidth(max(1.0, size * (2.0 / 1024.0)))
    ctx.strokePath()
    ctx.restoreGState()

    // Centered white hand.tap.fill symbol matching AboutView.
    let symbolConfig = NSImage.SymbolConfiguration(pointSize: bodySize * 0.50, weight: .semibold)
        .applying(.init(paletteColors: [.white]))
    guard let symbol = NSImage(systemSymbolName: "hand.tap.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(symbolConfig)
    else {
        throw IconGenerationError.failedToLoadSymbol("hand.tap.fill")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ctx.saveGState()
    if pixelSize >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.008),
            blur: size * 0.018,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18)
        )
    }

    let symbolSize = symbol.size
    let drawRect = CGRect(
        x: (size - symbolSize.width) / 2.0,
        y: (size - symbolSize.height) / 2.0,
        width: symbolSize.width,
        height: symbolSize.height
    )
    symbol.draw(in: drawRect)
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = ctx.makeImage() else {
        throw IconGenerationError.failedToEncodePNG(filename)
    }

    let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
    bitmapRep.size = NSSize(width: pixelSize, height: pixelSize)
    guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
        throw IconGenerationError.failedToEncodePNG(filename)
    }
    return pngData
}

private func resolveOutputURL() -> URL {
    let args = Array(CommandLine.arguments.dropFirst())
    if let first = args.first {
        if first == "-h" || first == "--help" {
            print("Usage: generate-app-icon.swift [output-icns-path]")
            exit(0)
        }
        if args.count > 1 {
            fputs("Usage: generate-app-icon.swift [output-icns-path]\n", stderr)
            exit(1)
        }
        return URL(fileURLWithPath: first, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL
    }

    let scriptURL = URL(fileURLWithPath: #filePath)
    let packageDir = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
    return packageDir.appendingPathComponent("Resources/AppIcon.icns")
}

private func run() throws {
    let outputURL = resolveOutputURL()
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let iconsetURL = fileManager.temporaryDirectory
        .appendingPathComponent("AppIcon-\(UUID().uuidString).iconset", isDirectory: true)
    try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
    defer {
        try? fileManager.removeItem(at: iconsetURL)
    }

    for slot in iconSlots {
        let pngData = try renderIconPNG(pixelSize: slot.pixelSize, filename: slot.filename)
        try pngData.write(to: iconsetURL.appendingPathComponent(slot.filename))
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]

    let stderrPipe = Pipe()
    process.standardError = stderrPipe
    try process.run()
    process.waitUntilExit()

    if process.terminationStatus != 0 {
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
        throw IconGenerationError.iconutilFailed(process.terminationStatus, stderrText)
    }

    print("Generated app icon: \(outputURL.path)")
}

do {
    try run()
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
