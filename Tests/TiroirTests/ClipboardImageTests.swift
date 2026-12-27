import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Tiroir

@Test(arguments: [UTType.png.identifier, UTType.tiff.identifier, UTType.jpeg.identifier])
func clipboardImageConvertsToPNGAndSizesThumbnail(type: String) throws {
    let source = try makeClipboardImageData(width: 240, height: 120, type: type)
    let image = try #require(ClipboardImage(data: source))

    #expect(image.width == 240)
    #expect(image.height == 120)
    #expect(image.thumbnail.width == 96)
    #expect(image.thumbnail.height == 48)

    let png = try #require(CGImageSourceCreateWithData(image.png as CFData, nil))
    #expect(CGImageSourceGetType(png) as String? == UTType.png.identifier)
    let decoded = try #require(CGImageSourceCreateImageAtIndex(png, 0, nil))
    #expect(decoded.width == image.width)
    #expect(decoded.height == image.height)
}

@Test func clipboardImageAppliesOrientation() throws {
    let source = try makeClipboardImageData(
        width: 240, height: 120, type: UTType.jpeg.identifier, orientation: 6
    )
    let image = try #require(ClipboardImage(data: source))
    #expect(image.width == 120)
    #expect(image.height == 240)
    #expect(image.thumbnail.width == 48)
    #expect(image.thumbnail.height == 96)
}

@Test(arguments: [UTType.png.identifier, UTType.tiff.identifier, UTType.jpeg.identifier])
func clipboardImageRejectsTruncation(type: String) throws {
    let source = try makeClipboardImageData(width: 240, height: 120, type: type)
    #expect(ClipboardImage(data: Data(source.prefix(source.count / 2))) == nil)
    #expect(ClipboardImage(data: Data(source.dropLast(2))) == nil)
}

@Test func clipboardImageEnforcesSizeLimits() throws {
    #expect(ClipboardImage(data: Data("clipboard".utf8)) == nil)

    let tall = try makeClipboardImageData(width: 4, height: 30_000, type: UTType.png.identifier)
    #expect(ClipboardImage(data: tall)?.height == 30_000)
    let tooTall = try makeClipboardImageData(width: 4, height: 30_001, type: UTType.png.identifier)
    #expect(ClipboardImage(data: tooTall) == nil)

    var oversized = tall
    oversized.append(Data(repeating: 0, count: 16 * 1024 * 1024))
    #expect(ClipboardImage(data: oversized) == nil)
}

private func makeClipboardImageData(
    width: Int, height: Int, type: String, orientation: Int = 1
) throws -> Data {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        data as CFMutableData, type as CFString, 1, nil
    ))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}
