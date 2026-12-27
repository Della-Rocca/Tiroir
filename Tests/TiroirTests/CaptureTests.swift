import AppKit
import Testing
@testable import Tiroir

@Test @MainActor func recognizeTextWithoutCapturingScreen() throws {
    let data = try captureWithText(height: 180, lines: [(60, "Note de terrain 2026")])
    let result = try TextRecognition.readText(in: data)
    #expect(result.contains("terrain"))
    #expect(result.contains("2026"))
}

@Test @MainActor func recognizeLongCaptureThroughBandEdges() throws {
    let data = try captureWithText(height: 30_000, lines: [
        (60, "Premier relevé"),
        (2_660, "Limite supérieure"),
        (2_790, "Texte répété"),
        (2_910, "Texte répété"),
        (3_044, "Limite inférieure"),
        (29_870, "Last observation")
    ])
    let lines = try TextRecognition.readText(in: data).components(separatedBy: "\n")
    #expect(lines.count == 6)
    #expect(lines.map { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) } == [
        "premier releve", "limite superieure", "texte repete", "texte repete",
        "limite inferieure", "last observation"
    ])
}

@MainActor
private func captureWithText(height: Int, lines: [(top: Int, text: String)]) throws -> Data {
    let width = 1_066
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black
    ]
    for (top, text) in lines {
        (text as NSString).draw(at: NSPoint(x: 60, y: height - top - 75), withAttributes: attributes)
    }
    return try #require(bitmap.representation(using: .png, properties: [:]))
}
