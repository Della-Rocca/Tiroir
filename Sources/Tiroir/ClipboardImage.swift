import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ClipboardImage: Sendable {
    static let contentTypes: [UTType] = [.png, .tiff, .jpeg, .gif, .bmp, .webP]
    private static let encodedLimit = 16 * 1024 * 1024

    let png: Data
    let thumbnail: CGImage
    let width: Int
    let height: Int

    init?(data: Data, storedPNG: Bool = false) {
        guard data.count <= Self.encodedLimit,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              !storedPNG || type == UTType.png.identifier,
              Self.hasCompleteContainer(data, type: type),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...30_000).contains(pixelWidth), (1...30_000).contains(pixelHeight),
              pixelWidth * pixelHeight <= 32_000_000 else { return nil }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        guard !storedPNG || orientation == 1,
              let thumbnail = Self.makeThumbnail(source, maxSize: 96),
              max(thumbnail.width, thumbnail.height) <= 96 else { return nil }
        self.thumbnail = thumbnail

        let rotated = (5...8).contains(orientation)
        width = rotated ? pixelHeight : pixelWidth
        height = rotated ? pixelWidth : pixelHeight
        if storedPNG {
            png = data
            return
        }

        let fullImage: CGImage?
        if (2...8).contains(orientation) {
            fullImage = Self.makeThumbnail(source, maxSize: max(pixelWidth, pixelHeight))
        } else {
            fullImage = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        guard let fullImage, fullImage.width == width, fullImage.height == height else { return nil }

        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, fullImage, nil)
        guard CGImageDestinationFinalize(destination), encoded.length <= Self.encodedLimit else { return nil }

        png = encoded as Data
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
        case UTType.gif.identifier:
            return data.last == 0x3B
        case UTType.bmp.identifier:
            return data.count >= 14 && littleEndianSize(in: data, at: 2) == data.count
        case UTType.webP.identifier:
            return data.count >= 12 && littleEndianSize(in: data, at: 4) + 8 == data.count
        default:
            return false
        }
    }

    private static func littleEndianSize(in data: Data, at offset: Int) -> Int {
        let bytes = data.dropFirst(offset).prefix(4)
        return bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    }
}
