import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import Tiroir

@Suite struct ImageEngineTests {
    @Test func testJPEGAppliesOrientationBeforeResizingAndKeepsMetadataOnRequest() throws {
        try withDirectory { directory in
            let input = try fixture(in: directory, type: .jpeg, orientation: 6)

            let output = try ImageEngine.convert(
                input, to: directory, format: .jpeg, maxDimension: 80, quality: 0.8, stripMetadata: false
            )
            let source = try read(output, type: .jpeg)
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 40)
            #expect(image.height == 80)

            let properties = try properties(of: source)
            #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
            let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
            #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:06:01 12:00:00")
            #expect(exif[kCGImagePropertyExifPixelXDimension] as? Int == 40)
            #expect(exif[kCGImagePropertyExifPixelYDimension] as? Int == 80)
            let gps = try #require(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
            #expect(gps[kCGImagePropertyGPSLatitude] as? Double == 48.5)
            let metadata = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
            let creator = CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:CreatorTool" as CFString)
            #expect(creator as String? == "Tiroir tests")

            let thumbnail = try #require(ImageEngine.thumbnail(for: input))
            #expect(thumbnail.width == 80)
            #expect(thumbnail.height == 160)
        }
    }

    @Test func testJPEGStripsSourceMetadataAndPreservesOriginal() throws {
        try withDirectory { directory in
            let input = try fixture(in: directory, type: .jpeg, orientation: 6)
            let original = try Data(contentsOf: input)
            let output = try ImageEngine.convert(
                input, to: directory, format: .jpeg, maxDimension: 1000, quality: 0.8, stripMetadata: true
            )

            #expect(output.lastPathComponent == "original (2).jpg")
            #expect(try Data(contentsOf: input) == original)
            let source = try read(output, type: .jpeg)
            let properties = try properties(of: source)
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == 120)
            #expect(properties[kCGImagePropertyPixelHeight] as? Int == 240)
            #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
            #expect(properties[kCGImagePropertyGPSDictionary] == nil)
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
            if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
                #expect(CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:CreatorTool" as CFString) == nil)
            }
        }
    }

    @Test func testPNGHEICAndWebPPreserveTransparentPixels() throws {
        try withDirectory { directory in
            let input = try fixture(in: directory, type: .png)
            for (format, type) in [(ImageFormat.png, UTType.png), (.heic, .heic), (.webp, .webP)] {
                let output = try ImageEngine.convert(
                    input, to: directory, format: format, maxDimension: nil, quality: 0.75, stripMetadata: true
                )
                let source = try read(output, type: type)
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                #expect(image.width == 240)
                #expect(image.height == 120)
                #expect(try alpha(in: image, atX: 180) == 0, "\(format.rawValue)")
                #expect(try alpha(in: image, atX: 60) == 255, "\(format.rawValue)")
            }
        }
    }

    @Test func testWebPResizesAndOnlyWritesRequestedMetadata() throws {
        try withDirectory { directory in
            let input = try fixture(in: directory, type: .jpeg, orientation: 6)
            for strip in [true, false] {
                let file = try ImageEngine.convert(input, to: directory, format: .webp,
                                                   maxDimension: 88, quality: 0.9, stripMetadata: strip)
                let source = try read(file, type: .webP)
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                #expect(image.width == 44 && image.height == 88)
                let data = try Data(contentsOf: file)
                #expect((data.range(of: Data("XMP ".utf8)) == nil) == strip)
            }
        }
    }

    @Test func testConcurrentConversionsDoNotOverwriteOccupiedNames() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = try fixture(in: directory, type: .png)
        let first = directory.appendingPathComponent("original.jpg")
        let occupied = Data("Fichier à conserver".utf8)
        try occupied.write(to: first)

        let outputs = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try ImageEngine.convert(
                        input, to: directory, format: .jpeg, maxDimension: 64, quality: 0.5, stripMetadata: true
                    )
                }
            }
            var urls: [URL] = []
            for try await url in group { urls.append(url) }
            return urls
        }

        #expect(Set(outputs.map(\.lastPathComponent)) == Set((2...5).map { "original (\($0)).jpg" }))
        #expect(try Data(contentsOf: first) == occupied)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 6)
        for url in outputs { _ = try read(url, type: .jpeg) }
    }

    @Test func testWebPRejectsOversizeImageUnlessResultFits() throws {
        try withDirectory { directory in
            let width = ImageEngine.webPMaxDimension + 1
            let context = try #require(CGContext(
                data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            let input = directory.appendingPathComponent("Large.png")
            let encoder = try #require(CGImageDestinationCreateWithURL(input as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(encoder, try #require(context.makeImage()), nil)
            try #require(CGImageDestinationFinalize(encoder))

            var settings = ImageSettings()
            settings.resize = true
            settings.dimension = String(width)
            #expect(!settings.valid)
            #expect(ImageEngine.maxDimension(at: input) == width)
            #expect(throws: (any Error).self) {
                try ImageEngine.convert(input, to: directory, format: .webp, maxDimension: nil, quality: 0.8, stripMetadata: true)
            }
            let result = try ImageEngine.convert(
                input, to: directory, format: .webp, maxDimension: ImageEngine.webPMaxDimension,
                quality: 0.8, stripMetadata: true
            )
            #expect(ImageEngine.maxDimension(at: result) == ImageEngine.webPMaxDimension)
        }
    }

    @Test func flatGraphicsUseSmallerLosslessWebP() throws {
        try withDirectory { directory in
            let input = try fixture(in: directory, type: .png)
            let output = try ImageEngine.convert(
                input, to: directory, format: .webp, maxDimension: nil, quality: 0.85, stripMetadata: true
            )
            let bytes = try Data(contentsOf: output)
            let inputSize = try Data(contentsOf: input).count
            #expect(bytes.count < inputSize)
            #expect(String(decoding: bytes[12..<16], as: UTF8.self) == "VP8L")
            _ = try read(output, type: .webP)
        }
    }

    @Test func testInvalidInputAndOptionsFailWithoutCreatingOutput() throws {
        try withDirectory { directory in
            let broken = directory.appendingPathComponent("illisible.png")
            try Data("illisible".utf8).write(to: broken)
            #expect(ImageEngine.thumbnail(for: broken) == nil)
            #expect(throws: (any Error).self) {
                try ImageEngine.convert(
                    broken, to: directory, format: .jpeg, maxDimension: nil, quality: 0.8, stripMetadata: true
                )
            }
            let input = try fixture(in: directory, type: .png)
            for (dimension, quality) in [(0, 0.8), (20, Double.nan)] {
                #expect(throws: (any Error).self) {
                    try ImageEngine.convert(
                        input, to: directory, format: .jpeg, maxDimension: dimension, quality: quality, stripMetadata: true
                    )
                }
            }
            let missing = directory.appendingPathComponent("absent", isDirectory: true)
            #expect(throws: (any Error).self) {
                try ImageEngine.convert(
                    input, to: missing, format: .jpeg, maxDimension: nil, quality: 0.8, stripMetadata: true
                )
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
        }
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func fixture(in directory: URL, type: UTType, orientation: Int = 1) throws -> URL {
        let fileExtension = type == .jpeg ? "jpg" : try #require(type.preferredFilenameExtension)
        let url = directory.appendingPathComponent("original").appendingPathExtension(fileExtension)
        let context = try #require(CGContext(
            data: nil, width: 240, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil
        ))
        if type == .jpeg {
            let metadata = CGImageMetadataCreateMutable()
            #expect(CGImageMetadataSetValueWithPath(
                metadata, nil, "xmp:CreatorTool" as CFString, "Tiroir tests" as CFString
            ))
            #expect(CGImageMetadataSetValueMatchingImageProperty(
                metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal,
                "2024:06:01 12:00:00" as CFString
            ))
            for (key, value) in [(kCGImagePropertyGPSLatitude, "48.5"), (kCGImagePropertyGPSLatitudeRef, "N")] {
                #expect(CGImageMetadataSetValueMatchingImageProperty(
                    metadata, kCGImagePropertyGPSDictionary, key, value as CFString
                ))
            }
            #expect(CGImageMetadataSetValueMatchingImageProperty(
                metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, orientation as NSNumber
            ))
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, nil)
        } else {
            CGImageDestinationAddImage(destination, image, nil)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func read(_ url: URL, type: UTType) throws -> CGImageSource {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == type.identifier)
        #expect(CGImageSourceGetStatus(source) == .statusComplete)
        return source
    }

    private func properties(of source: CGImageSource) throws -> [CFString: Any] {
        try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func alpha(in image: CGImage, atX x: Int) throws -> UInt8 {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: image.height / 2, width: 1, height: 1)))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.data).load(fromByteOffset: 3, as: UInt8.self)
    }
}

extension ImageEngineTests {
    @Test func listThumbnailsAreSizedForRetinaAndInvalidateOnReplacement() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = try fixture(in: directory, type: .jpeg, orientation: 6)
        let cache = Thumbnails()
        let first = await cache.read(.image(input))
        let thumbnail = try #require(first)
        #expect(thumbnail.width == 36)
        #expect(thumbnail.height == 72)
        let second = await cache.read(.image(input))
        #expect(second === thumbnail)
        try Data("invalid".utf8).write(to: input, options: .atomic)
        let replaced = await cache.read(.image(input))
        #expect(replaced == nil)
    }
}
