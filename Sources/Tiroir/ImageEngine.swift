import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import libwebp

enum ImageFormat: String, CaseIterable, Sendable {
    case jpeg = "JPEG"
    case png = "PNG"
    case heic = "HEIC"
    case webp = "WebP"

    fileprivate var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .webp: "webp"
        }
    }

    fileprivate var contentType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .webp: .webP
        }
    }
}

enum ImageEngine {
    static let webPMaxDimension = Int(WEBP_MAX_DIMENSION)

    // Ces opérations synchrones sont à appeler depuis une tâche hors du thread principal.
    static func convert(
        _ url: URL, to directory: URL, format: ImageFormat, maxDimension: Int?,
        quality: Double, stripMetadata: Bool
    ) throws -> URL {
        if let maxDimension, maxDimension < 1 { throw ConversionError.invalidDimension }
        guard quality.isFinite else { throw ConversionError.invalidQuality }
        let quality = min(max(quality, 0), 1)
        guard let source = open(url) else { throw ConversionError.unreadable(url) }

        let limit = min(maxDimension ?? Int.max, source.maxSize)
        if format == .webp, limit > webPMaxDimension { throw ConversionError.webPDimensions(url) }
        let image: CGImage?
        if limit < source.maxSize || (2...8).contains(source.orientation) {
            image = orientedThumbnail(source.image, index: source.index, limit: limit)
        } else {
            image = CGImageSourceCreateImageAtIndex(source.image, source.index, nil)
        }
        guard let image, CGImageSourceGetStatusAtIndex(source.image, source.index) == .statusComplete else {
            throw ConversionError.unreadable(url)
        }

        let properties = stripMetadata ? nil : metadataProperties(source.properties, image: image)
        let data: Data
        if format == .webp {
            do {
                data = try encodeWebP(image, quality: quality, metadata: properties)
            } catch {
                throw ConversionError.encoding(format, error)
            }
        } else {
            let metadata = stripMetadata ? nil : normalizedMetadata(
                source.image, index: source.index, image: image
            )
            data = try encode(image, format: format, quality: quality, properties: properties, metadata: metadata)
        }
        return try write(data, namedAfter: url, in: directory, format: format)
    }

    static func thumbnail(for url: URL, maxPixels: Int = 160) -> CGImage? {
        guard let source = open(url) else { return nil }
        return orientedThumbnail(source.image, index: source.index, limit: min(source.maxSize, max(1, maxPixels)))
    }

    static func maxDimension(at url: URL) -> Int? { open(url)?.maxSize }

    private struct Source {
        let image: CGImageSource
        let index: Int
        let maxSize: Int
        let orientation: Int
        let properties: [CFString: Any]
    }

    private static func open(_ url: URL) -> Source? {
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, [
                  kCGImageSourceShouldCache: false
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
        return Source(
            image: source, index: index, maxSize: max(width, height),
            orientation: properties[kCGImagePropertyOrientation] as? Int ?? 1, properties: properties
        )
    }

    private static func orientedThumbnail(_ source: CGImageSource, index: Int, limit: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary)
    }

    private static func metadataProperties(_ original: [CFString: Any], image: CGImage) -> [CFString: Any] {
        let keys = [
            kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyPNGDictionary
        ]
        var properties = original.filter { key, _ in keys.contains(key) }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = image.width
            exif[kCGImagePropertyExifPixelYDimension] = image.height
            properties[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        return properties
    }

    private static func normalizedMetadata(_ source: CGImageSource, index: Int, image: CGImage) -> CGImageMetadata? {
        guard let original = CGImageSourceCopyMetadataAtIndex(source, index, nil),
              let metadata = CGImageMetadataCreateMutableCopy(original) else { return nil }
        // Les pixels ont déjà été orientés et redimensionnés.
        for path in ["tiff:Orientation", "tiff:ImageWidth", "tiff:ImageLength", "exif:PixelXDimension", "exif:PixelYDimension"] {
            CGImageMetadataRemoveTagWithPath(metadata, nil, path as CFString)
        }
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifPixelXDimension, image.width as NSNumber
        )
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifPixelYDimension, image.height as NSNumber
        )
        return metadata
    }

    private static func encode(
        _ image: CGImage, format: ImageFormat, quality: Double,
        properties: [CFString: Any]?, metadata: CGImageMetadata?
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, format.contentType.identifier as CFString, 1, nil
        ) else { throw ConversionError.encoding(format, nil) }

        var options = properties ?? [:]
        if format == .jpeg || format == .heic {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        if let metadata {
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, options as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.encoding(format, nil) }
        return data as Data
    }

    private static func write(_ data: Data, namedAfter source: URL, in directory: URL, format: ImageFormat) throws -> URL {
        guard directory.isFileURL else { throw ConversionError.writing(directory, nil) }
        let fileManager = FileManager.default
        let temporary = directory.appendingPathComponent(".tiroir-\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .atomic)
        } catch {
            throw ConversionError.writing(directory, error)
        }
        defer { try? fileManager.removeItem(at: temporary) }

        let basename = source.deletingPathExtension().lastPathComponent
        var index = 1
        while true {
            let name = index == 1 ? basename : "\(basename) (\(index))"
            let output = directory.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
            // Le renommage exclusif protège aussi les fichiers créés pendant un lot concurrent.
            let errorCode = temporary.withUnsafeFileSystemRepresentation { from in
                output.withUnsafeFileSystemRepresentation { to in
                    guard let from, let to else { return EINVAL }
                    return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            if errorCode == 0 { return output }
            guard errorCode == EEXIST else {
                throw ConversionError.writing(directory, NSError(domain: NSPOSIXErrorDomain, code: Int(errorCode)))
            }
            index += 1
        }
    }

    private enum ConversionError: LocalizedError {
        case invalidDimension
        case invalidQuality
        case webPDimensions(URL)
        case unreadable(URL)
        case encoding(ImageFormat, Error?)
        case writing(URL, Error?)

        var errorDescription: String? {
            switch self {
            case .invalidDimension:
                "La dimension maximale doit être supérieure à zéro."
            case .invalidQuality:
                "La qualité doit être un nombre compris entre 0 et 1."
            case .webPDimensions(let url):
                "L’image « \(url.lastPathComponent) » dépasse la limite WebP de 16 383 px."
            case .unreadable(let url):
                "Impossible de lire l’image « \(url.lastPathComponent) »."
            case .encoding(let format, let error):
                "Impossible d’encoder l’image en \(format.rawValue)." + details(error)
            case .writing(let directory, let error):
                "Impossible d’enregistrer l’image dans « \(directory.lastPathComponent) »." + details(error)
            }
        }

        private func details(_ error: Error?) -> String {
            error.map { " \($0.localizedDescription)" } ?? ""
        }
    }
}
