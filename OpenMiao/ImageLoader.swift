//
//  ImageLoader.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/27.
//

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Shared CGImage decoding and rotation helpers.
enum ImageLoader {
    nonisolated private static let ciContext = CIContext()

    nonisolated static func decode(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard let cgImage = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [
                kCGImageSourceShouldCache: true,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary
        ) else { return nil }

        // CGImage itself doesn't carry orientation metadata; photos taken on iOS need to be
        // rotated per EXIF orientation or they end up sideways. Treat missing orientation as
        // .up and return as-is.
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawOrientation = props?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        guard let orientation = CGImagePropertyOrientation(rawValue: rawOrientation),
              orientation != .up else {
            return cgImage
        }
        let oriented = CIImage(cgImage: cgImage).oriented(orientation)
        return ciContext.createCGImage(oriented, from: oriented.extent) ?? cgImage
    }

    nonisolated static func decode(
        fromSecurityScopedURL url: URL,
        requireImageType: Bool = false
    ) -> CGImage? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if requireImageType {
            let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? UTType(filenameExtension: url.pathExtension)
            guard let contentType, contentType.conforms(to: .image) else { return nil }
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(from: data)
    }

    // Rotate a CGImage clockwise by 0/90/180/270 degrees using the shared CIContext.
    nonisolated static func rotate(_ image: CGImage, degrees: Int) -> CGImage {
        let normalized = ((degrees % 360) + 360) % 360
        let orientation: CGImagePropertyOrientation
        switch normalized {
        case 90:  orientation = .right
        case 180: orientation = .down
        case 270: orientation = .left
        default:  return image
        }
        let ci = CIImage(cgImage: image).oriented(orientation)
        return ciContext.createCGImage(ci, from: ci.extent) ?? image
    }
}
