import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Tiroir

@Suite struct ShotRendererTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    @Test func samplesOriginalFromTopLeftAcrossColorTiles() throws {
        let renderer = try ShotRenderer(png: fixture(width: 132, height: 131) { x, y in
            [UInt8(x), UInt8(y), 42, 255]
        })

        #expect(renderer.image.width == 132)
        #expect(renderer.bounds == CGRect(x: 0, y: 0, width: 132, height: 131))
        #expect(renderer.hex(at: CGPoint(x: 1.8, y: 2.9)) == "#01022A")
        #expect(renderer.hex(at: CGPoint(x: 3, y: 126)) == "#037E2A")
        #expect(renderer.hex(at: CGPoint(x: 130, y: 129)) == "#82812A")
        #expect(renderer.hex(at: CGPoint(x: 131, y: 130)) == "#83822A")
        #expect(renderer.hex(at: CGPoint(x: 0, y: 0)) == "#00002A")
        #expect(renderer.hex(at: CGPoint(x: 132, y: 4)) == nil)
        #expect(renderer.hex(at: CGPoint(x: 3, y: 131)) == nil)
        #expect(renderer.hex(at: CGPoint(x: -1, y: 0)) == nil)
    }

    @Test func samplesDisplayP3AsSRGB() throws {
        let displayP3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let renderer = try ShotRenderer(png: fixture(width: 2, height: 1, colorSpace: displayP3) { x, _ in
            x == 0 ? [190, 94, 40, 255] : [255, 0, 0, 128]
        })
        let color = try #require(CGColor(colorSpace: displayP3, components: [190.0 / 255, 94.0 / 255, 40.0 / 255, 1]))
        let converted = try #require(color.converted(to: Self.sRGB, intent: .defaultIntent, options: nil))
        let components = try #require(converted.components)
        let sampled = try #require(renderer.hex(at: .zero))
        #expect(sampled != "#BE5E28")
        for channel in 0..<3 {
            let value = try #require(Int(sampled.dropFirst(1 + 2 * channel).prefix(2), radix: 16))
            let expected = Int((components[channel] * 255).rounded())
            #expect(abs(value - expected) <= 1)
        }
        #expect(renderer.hex(at: CGPoint(x: 1, y: 0)) == "#FF0000")
    }

    @Test func exportRoundsCropToSourcePixelsAndFlattensMarksInOrder() throws {
        let renderer = try ShotRenderer(png: fixture(width: 12, height: 10) { x, y in
            [UInt8(x), UInt8(y), 42, 255]
        })
        let marks = [
            mark(.cover, x: 4, y: 2, width: 4, height: 3, color: NSColor.black.withAlphaComponent(0.1)),
            mark(.rectangle, x: 6, y: 3, width: 2, height: 2, color: .white, filled: true)
        ]
        let crop = CGRect(x: 2.5, y: 1.5, width: 12, height: 5)
        let exported = try ShotRenderer(png: renderer.png(marks: marks, crop: crop))

        #expect(exported.bounds.size == CGSize(width: 10, height: 6))
        #expect(exported.hex(at: CGPoint(x: 0, y: 0)) == "#02012A")
        #expect(exported.hex(at: CGPoint(x: 9, y: 5)) == "#0B062A")
        #expect(exported.hex(at: CGPoint(x: 2, y: 1)) == "#000000")
        #expect(exported.hex(at: CGPoint(x: 4, y: 2)) == "#FFFFFF")
        #expect(renderer.hex(at: CGPoint(x: 4, y: 2)) == "#04022A")

        #expect(throws: (any Error).self) {
            try renderer.png(marks: [], crop: CGRect(x: 1, y: 1, width: 0, height: 2))
        }
        #expect(throws: (any Error).self) {
            try renderer.png(marks: [], crop: CGRect(x: 20, y: 20, width: 1, height: 1))
        }
        #expect(throws: (any Error).self) { try ShotRenderer(png: Data()) }
    }

    @Test func flippedPreviewClipsOriginalAndMarksToVisibleSourceRect() throws {
        let renderer = try ShotRenderer(png: fixture(width: 8, height: 8) { x, y in
            [UInt8(x), UInt8(y), 42, 255]
        })
        let preview = try previewContext(width: 8, height: 8)
        let marks = [mark(.cover, x: 0, y: 0, width: 6, height: 4, color: .white)]
        renderer.draw(in: preview, marks: marks, visible: CGRect(x: 2, y: 1, width: 5, height: 5))

        #expect(pixel(preview, x: 1, y: 2) == [0, 0, 0, 0])
        #expect(pixel(preview, x: 3, y: 0) == [0, 0, 0, 0])
        #expect(pixel(preview, x: 3, y: 1) == [255, 255, 255, 255])
        #expect(pixel(preview, x: 6, y: 1) == [6, 1, 42, 255])
        #expect(pixel(preview, x: 3, y: 5) == [3, 5, 42, 255])
    }

    @Test func gaussianBlurUsesNeighborsAcrossTilesAndLeavesOutsidePixelsUntouched() throws {
        let renderer = try ShotRenderer(png: fixture(width: 540, height: 56) { x, y in
            [x < 512 ? 0 : 255, y < 28 ? 0 : 255, 26, 255]
        })
        let marks = [mark(.blur, x: 498, y: 2, width: 32, height: 22, strength: 6)]
        let rendered = try ShotRenderer(png: renderer.png(marks: marks, crop: renderer.bounds))

        let left = try #require(rendered.hex(at: CGPoint(x: 511, y: 8)))
        let right = try #require(rendered.hex(at: CGPoint(x: 512, y: 8)))
        let leftRed = try #require(Int(left.dropFirst().prefix(2), radix: 16))
        let rightRed = try #require(Int(right.dropFirst().prefix(2), radix: 16))
        #expect(leftRed > 40)
        #expect(rightRed < 240)
        #expect((1...45).contains(rightRed - leftRed))
        let leftGreen = try #require(Int(left.dropFirst(3).prefix(2), radix: 16))
        #expect(leftGreen < 30)
        #expect(rendered.hex(at: CGPoint(x: 512, y: 25)) == "#FF001A")
        #expect(rendered.hex(at: CGPoint(x: 511, y: 40)) == "#00FF1A")
    }

    @Test func pixelateKeepsGridAcrossTilesAndMatchesCroppedPreview() throws {
        let renderer = try ShotRenderer(png: fixture(width: 540, height: 34) { x, y in
            [UInt8((x % 64) * 4), UInt8(y * 6), 42, 255]
        })
        let marks = [mark(.pixelate, x: 500, y: 4, width: 34, height: 24, strength: 5)]
        let crop = CGRect(x: 507, y: 7, width: 22, height: 17)
        let preview = try previewContext(width: 22, height: 17, origin: crop.origin)
        renderer.draw(in: preview, marks: marks, visible: crop)
        let rendered = try ShotRenderer(png: renderer.png(marks: marks, crop: renderer.bounds))
        let exported = try ShotRenderer(png: renderer.png(marks: marks, crop: crop))
        let strongerMarks = [mark(.pixelate, x: 500, y: 4, width: 34, height: 24, strength: 12)]
        let stronger = try ShotRenderer(png: renderer.png(marks: strongerMarks, crop: renderer.bounds))

        #expect(pixel(preview, x: 6, y: 6) == pixel(preview, x: 7, y: 6))
        #expect(pixel(preview, x: 6, y: 6) != pixel(preview, x: 17, y: 6))
        #expect(rendered.hex(at: CGPoint(x: 513, y: 2)) == renderer.hex(at: CGPoint(x: 513, y: 2)))
        #expect(stronger.hex(at: CGPoint(x: 513, y: 13)) != rendered.hex(at: CGPoint(x: 513, y: 13)))
        for y in 0..<17 {
            for x in 0..<22 {
                let rgb = pixel(preview, x: x, y: y)
                #expect(rgb[3] == 255)
                let expected = String(format: "#%02X%02X%02X", Int(rgb[0]), Int(rgb[1]), Int(rgb[2]))
                #expect(exported.hex(at: CGPoint(x: x, y: y)) == expected)
                #expect(rendered.hex(at: CGPoint(x: 507 + x, y: 7 + y)) == expected)
            }
        }
    }

    private func mark(
        _ tool: MarkTool, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
        color: NSColor = .black, strength: CGFloat = 2, filled: Bool = false
    ) -> ShotMark {
        ShotMark(tool: tool, points: [CGPoint(x: x, y: y), CGPoint(x: x + width, y: y + height)],
                 color: color, width: strength, filled: filled)
    }

    private func fixture(
        width: Int, height: Int, colorSpace: CGColorSpace = Self.sRGB, pixel: (Int, Int) -> [UInt8]
    ) throws -> Data {
        var data = Data()
        for y in 0..<height {
            for x in 0..<width {
                data.append(contentsOf: pixel(x, y))
            }
        }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder32Big)
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: width * 4, space: colorSpace, bitmapInfo: format,
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            png as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return png as Data
    }

    private func previewContext(width: Int, height: Int, origin: CGPoint = .zero) throws -> CGContext {
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: Self.sRGB, bitmapInfo: format))
        context.translateBy(x: -origin.x, y: CGFloat(height) + origin.y)
        context.scaleBy(x: 1, y: -1)
        return context
    }

    private func pixel(_ bitmap: CGContext, x: Int, y: Int) -> [UInt8] {
        let address = bitmap.data!.advanced(by: y * bitmap.bytesPerRow + x * 4)
        return Array(UnsafeRawBufferPointer(start: address, count: 4))
    }
}
