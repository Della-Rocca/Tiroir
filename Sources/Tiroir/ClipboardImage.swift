import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ClipboardImage: Sendable {
    private static let encodedLimit = 16 * 1024 * 1024

    let png: Data
    let thumbnail: CGImage
    let width: Int
    let height: Int

    init?(data: Data) {
        guard data.count <= Self.encodedLimit,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              Self.hasCompleteContainer(data, type: type),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...30_000).contains(pixelWidth), (1...30_000).contains(pixelHeight),
              pixelWidth * pixelHeight <= 32_000_000 else { return nil }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let rotated = (5...8).contains(orientation)
        let fullImage: CGImage?
        if (2...8).contains(orientation) {
            fullImage = Self.makeThumbnail(source, maxSize: max(pixelWidth, pixelHeight))
        } else {
            fullImage = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        guard let fullImage,
              fullImage.width == (rotated ? pixelHeight : pixelWidth),
              fullImage.height == (rotated ? pixelWidth : pixelHeight),
              let thumbnail = Self.makeThumbnail(source, maxSize: 96),
              max(thumbnail.width, thumbnail.height) <= 96 else { return nil }

        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, fullImage, nil)
        guard CGImageDestinationFinalize(destination), encoded.length <= Self.encodedLimit else { return nil }

        self.png = encoded as Data
        self.thumbnail = thumbnail
        self.width = fullImage.width
        self.height = fullImage.height
    }

    private static func makeThumbnail(_ source: CGImageSource, maxSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func hasCompleteContainer(_ data: Data, type: String) -> Bool {
        // ImageIO can decode PNG and JPEG data with missing end markers.
        switch type {
        case UTType.png.identifier:
            return data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130])
        case UTType.jpeg.identifier:
            return data.suffix(2).elementsEqual([0xFF, 0xD9])
        case UTType.tiff.identifier:
            return true
        default:
            return false
        }
    }
}
