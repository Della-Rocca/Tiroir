import AppKit
import ScreenCaptureKit
import Testing
@testable import Tiroir

@Test func scrollRegionUsesDisplayLocalCoordinates() {
    let screen = CGRect(x: -1600, y: 180, width: 1600, height: 900)
    let region = ScrollRegion(displayID: 2, screenFrame: screen, visibleFrame: screen,
                              rect: CGRect(x: -1320, y: 240, width: 720, height: 620))
    #expect(region.sourceRect == CGRect(x: 280, y: 220, width: 720, height: 620))
    let size = CGSize(width: 440, height: 52)
    let controls = CGRect(origin: region.controlsOrigin(size: size), size: size)
    #expect(screen.contains(controls))
    #expect(!region.rect.intersects(controls))
}

@Test @MainActor func scrollSessionKeepsTheLastGoodFrameAndCancels() async throws {
    let page = try makeScrollPage()
    let region = try #require(page.cropping(to: CGRect(x: 0, y: 0, width: 600, height: 550)))
    let capture = ScrollCapture()
    try await capture.accept(region)
    try await capture.accept(page)
    #expect(capture.missed)
    #expect(capture.height == 550)
    capture.finish()
    let partial = try await capture.result()
    #expect(partial?.notice != nil)
    let cancelled = ScrollCapture()
    try await cancelled.accept(region)
    cancelled.cancel()
    let output = try await cancelled.result()
    #expect(output == nil)
}

@Test @MainActor func scrollPNGAndOCRShareTheFullImage() async throws {
    let page = try makeScrollPage()
    let capture = ScrollCapture()
    for top in [0, 200, 425] {
        let crop = try #require(page.cropping(to: CGRect(x: 0, y: top, width: 600, height: 550)))
        try await capture.accept(crop)
        #expect(!capture.missed)
    }
    capture.finish()
    let assembled = try await capture.result()
    let output = try #require(assembled)
    #expect(output.notice == nil)
    let png = try #require(CGImageSourceCreateWithData(output.png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(png, 0, nil))
    #expect(image.width == 600)
    #expect(image.height == 975)

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let captures = Captures(pasteboard: board)
    captures.present(try Captures.Shot(png: output.png, isScrolling: true))
    await captures.copyText()
    let recognized = try #require(board.string(forType: .string))
    #expect(recognized.contains("Paris"))
    #expect(recognized.contains("Marseille"))
    #expect(captures.text == recognized)
    #expect(captures.showingText)
    captures.copyImage()
    #expect(board.data(forType: .png) == output.png)
    captures.present(nil)
    #expect(captures.last == nil && captures.text == nil && !captures.showingText)
}

@MainActor private func makeScrollPage() throws -> CGImage {
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 975, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ))
    let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 600, height: 975).fill()
    let cities = ["Paris", "Grenoble", "Lyon", "Nantes", "La Rochelle", "Rouen", "Dijon",
                  "Bordeaux", "Lille", "Rennes", "Toulouse", "Marseille"]
    for (index, city) in cities.enumerated() {
        (city as NSString).draw(at: CGPoint(x: 45, y: 890 - 78 * index), withAttributes: [
            .font: NSFont.systemFont(ofSize: 45), .foregroundColor: NSColor.black
        ])
    }
    return try #require(rep.cgImage)
}

@Test func streamConvertsOnlyCompleteFramesAndDropsBacklog() async throws {
    let source = ScrollFrames()
    source.receive(try videoSample(width: 64, status: .complete))
    source.receive(try videoSample(width: 96, status: .complete))
    source.receive(try videoSample(width: 128, status: .idle))
    source.finish()
    var widths = [Int]()
    for try await image in source.images { widths.append(image.width) }
    #expect(widths == [96])
}

private func videoSample(width: Int, status: SCFrameStatus) throws -> CMSampleBuffer {
    var pixelBuffer: CVPixelBuffer?
    let code = CVPixelBufferCreate(nil, width, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
    try #require(code == kCVReturnSuccess)
    let buffer = try #require(pixelBuffer)
    CVPixelBufferLockBaseAddress(buffer, [])
    memset(CVPixelBufferGetBaseAddress(buffer), 255, CVPixelBufferGetBytesPerRow(buffer) * 64)
    CVPixelBufferUnlockBaseAddress(buffer, [])
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                                                  formatDescriptionOut: &description)
    let format = try #require(description)
    var sample: CMSampleBuffer?
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 8),
                                    presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                             sampleTiming: &timing, sampleBufferOut: &sample)
    let frame = try #require(sample)
    let info = try #require(CMSampleBufferGetSampleAttachmentsArray(frame, createIfNecessary: true)
                            as? [NSMutableDictionary])
    info[0][SCStreamFrameInfo.status.rawValue] = status.rawValue
    return frame
}
