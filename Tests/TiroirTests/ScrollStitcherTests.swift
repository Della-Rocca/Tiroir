import AppKit
import Testing
@testable import Tiroir

@Test @MainActor func stitchesTextPageInPixelOrder() throws {
    let page = try scrollTextPage()
    let stitcher = ScrollStitcher()
    let viewportHeight = 620
    let positions = [0, 125, 126, 391, 764, 1162]
    for position in positions {
        let capture = try slice(page, from: position, height: viewportHeight)
        #expect(try stitcher.append(capture) == .added)
        #expect(try stitcher.append(capture) == .unchanged)
        #expect(stitcher.height == position + viewportHeight)
    }
    let expected = try slice(page, from: 0, height: 1162 + viewportHeight)
    try expectSamePixels(stitcher.result(), expected)
}

@Test @MainActor func rejectsJumpAndReverseWithoutLosingAcceptedCapture() throws {
    let page = try scrollTextPage()
    let stitcher = ScrollStitcher()
    let viewportHeight = 490
    let first = try slice(page, from: 0, height: viewportHeight)
    let second = try slice(page, from: 211, height: viewportHeight)
    let jump = try slice(page, from: 870, height: viewportHeight)
    let third = try slice(page, from: 390, height: viewportHeight)
    #expect(try stitcher.append(first) == .added)
    #expect(try stitcher.append(second) == .added)
    #expect(try stitcher.append(jump) == .noMatch)
    #expect(try stitcher.append(first) == .noMatch)
    #expect(try stitcher.append(try slice(page, from: 0, height: 480)) == .noMatch)
    #expect(stitcher.height == 211 + viewportHeight)
    try expectSamePixels(stitcher.result(), slice(page, from: 0, height: 211 + viewportHeight))
    #expect(try stitcher.append(third) == .added)
    try expectSamePixels(stitcher.result(), slice(page, from: 0, height: 390 + viewportHeight))
}

@Test @MainActor func toleratesSmallChangesInTheOverlap() throws {
    let page = try scrollTextPage()
    let stitcher = ScrollStitcher()
    let viewportHeight = 560
    let offset = 182
    let first = try slice(page, from: 0, height: viewportHeight)
    let second = try slice(page, from: offset, height: viewportHeight)
    let modified = try bitmap(width: page.width, height: viewportHeight) { context in
        context.draw(second, in: CGRect(x: 0, y: 0, width: page.width, height: viewportHeight))
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 143, y: 421, width: 15, height: 17))
        context.fill(CGRect(x: page.width - 6, y: 345, width: 4, height: 185))
    }
    #expect(try stitcher.append(first) == .added)
    #expect(try stitcher.append(modified) == .added)
    #expect(try stitcher.append(second) == .unchanged)
    try expectSamePixels(stitcher.result(), slice(page, from: 0, height: offset + viewportHeight))
}

@Test func rejectsAmbiguousRepeatingPattern() throws {
    let page = try bitmap(width: 440, height: 880) { context in
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 440, height: 880))
        for y in stride(from: 0, to: 880, by: 110) {
            context.setFillColor(red: 0.77, green: 0.27, blue: 0.16, alpha: 1)
            context.fill(CGRect(x: 45, y: y + 8, width: 120, height: 28))
            context.setFillColor(gray: 0.16, alpha: 1)
            context.fill(CGRect(x: 73, y: y + 48, width: 280, height: 10))
            context.fill(CGRect(x: 21, y: y + 69, width: 230, height: 14))
        }
    }
    let stitcher = ScrollStitcher()
    let first = try slice(page, from: 0, height: 500)
    let next = try slice(page, from: 77, height: 500)
    #expect(try stitcher.append(first) == .added)
    #expect(try stitcher.append(next) == .noMatch)
    try expectSamePixels(stitcher.result(), first)
}

@Test func ignoresBlankPagesAndBoundsCaptureSize() throws {
    let stitcher = ScrollStitcher()
    let tooTall = try bitmap(width: 4, height: 30_001) { _ in }
    #expect(try stitcher.append(tooTall) == .limitReached)
    #expect(stitcher.height == 0)
    #expect(throws: ScrollStitcher.ImageError.noCapture) { try stitcher.result() }
    let blank = try bitmap(width: 360, height: 590) { context in
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 590))
    }
    let gray = try bitmap(width: 360, height: 590) { context in
        context.setFillColor(gray: 0.88, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 590))
    }
    #expect(try stitcher.append(blank) == .added)
    #expect(try stitcher.append(blank) == .unchanged)
    #expect(try stitcher.append(gray) == .noMatch)
    try expectSamePixels(stitcher.result(), blank)
}

@MainActor private func scrollTextPage() throws -> CGImage {
    let width = 720
    let height = 1900
    return try bitmap(width: width, height: height) { context in
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let phrases = [
            "The northern wall showed a shallow recess near the edge.",
            "Some fragments came from the layers beneath the threshold.",
            "The rain washed the exposed stones along the new trench.",
            "Three pieces of blue glass lay among the animal bones.",
            "Drawings and notes record the depth of the foundation.",
            "Small nails appeared along the outside of the timber frame."
        ]
        var y = height - 31
        var line = 0
        while y >= 0 {
            let heading = line % 13 == 0
            let text = heading ? "Field observations \(line / 13 + 1)" : phrases[(line * line + line / 3) % phrases.count]
            let x = line % 7 == 0 ? 58 : 40
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: heading ? 24 : 15, weight: heading ? .semibold : .regular),
                .foregroundColor: heading ? NSColor(calibratedRed: 0.16, green: 0.23, blue: 0.32, alpha: 1) : .black
            ])
            y -= heading ? 42 : 22 + (line * 7 % 6)
            line += 1
        }
    }
}

private func bitmap(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space, bitmapInfo: info))
    draw(context)
    return try #require(context.makeImage())
}

private func slice(_ image: CGImage, from top: Int, height: Int) throws -> CGImage {
    try #require(image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height)))
}

private func expectSamePixels(_ actual: CGImage, _ expected: CGImage) throws {
    try #require(actual.width == expected.width)
    try #require(actual.height == expected.height)
    let fullRect = CGRect(x: 0, y: 0, width: actual.width, height: actual.height)
    let actualPixels = try bitmap(width: actual.width, height: actual.height) { $0.draw(actual, in: fullRect) }
    let expectedPixels = try bitmap(width: expected.width, height: expected.height) { $0.draw(expected, in: fullRect) }
    let actualData = try #require(actualPixels.dataProvider?.data) as Data
    let expectedData = try #require(expectedPixels.dataProvider?.data) as Data
    #expect(actualData == expectedData)
}
