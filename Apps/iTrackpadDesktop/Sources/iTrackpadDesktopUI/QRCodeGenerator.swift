// Copyright (c) 2026 iTrackpad contributors. MIT License.

import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Native CoreImage QR code generator for the **Paired Devices** first-run install helper.
public enum QRCodeGenerator {
    /// Generates a crisp monochrome QR code `NSImage` encoding `string`, or `nil` if invalid.
    @MainActor
    public static func makeImage(for string: String, scale: CGFloat = 8) -> NSImage? {
        guard !string.isEmpty else {
            return nil
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else {
            return nil
        }

        let effectiveScale = max(1, scale)
        let scaledImage = outputImage.transformed(
            by: CGAffineTransform(scaleX: effectiveScale, y: effectiveScale)
        )
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(scaledImage, from: scaledImage.extent) else {
            return nil
        }

        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: scaledImage.extent.width, height: scaledImage.extent.height)
        )
    }
}
