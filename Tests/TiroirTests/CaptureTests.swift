import AppKit
import Testing
@testable import Tiroir

@Test @MainActor func recognizeTextWithoutCapturingScreen() throws {
    let data = try captureWithText(height: 180, lines: [(60, "Note de terrain 2026")])
    let result = try TextRecognition.readText(in: data)
    #expect(result.contains("terrain"))
    #expect(result.contains("2026"))
}

@Test @MainActor func directOCRKeepsOnlyTextWithoutReplacingThePreviousImage() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let captures = Captures(pasteboard: board)
    let selection = try captureWithText(height: 180, lines: [(60, "Note de terrain 2026")])
    let result = await captures.recognizeSelection(selection)
    let directText = try #require(result)
    #expect(directText.contains("terrain"))
    #expect(board.string(forType: .string) == directText)
    #expect(board.data(forType: .png) == nil)
    #expect(captures.last == nil)
    #expect(captures.text == nil)

    let image = try captureWithText(height: 180, lines: [(60, "Lecture précédente")])
    let shot = try Captures.Shot(png: image)
    captures.present(shot)
    await captures.copyText()
    let previousText = try #require(captures.text)
    let second = await captures.recognizeSelection(selection)
    #expect(second == directText)
    #expect(captures.last?.id == shot.id)
    #expect(captures.last?.png == image)
    #expect(captures.text == previousText)
}

@Test @MainActor func directOCRWithoutTextPreservesTheClipboardAndThePreviousCapture() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("Texte précédent", forType: .string)
    let captures = Captures(pasteboard: board)
    let blank = try captureWithText(height: 180, lines: [])
    let shot = try Captures.Shot(png: blank)
    captures.present(shot)

    let result = await captures.recognizeSelection(blank)
    #expect(result == nil)
    #expect(captures.last?.id == shot.id)
    #expect(captures.message == "Aucun texte détecté.")
    #expect(board.string(forType: .string) == "Texte précédent")
}

@Test @MainActor func directSavingKeepsExistingFilesWithTheSameTimestamp() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let date = Date(timeIntervalSince1970: 0)
    let first = try captureWithText(height: 180, lines: [(60, "Première capture")])
    let second = try captureWithText(height: 180, lines: [(60, "Seconde capture")])

    let firstURL = try Captures.writePNG(first, to: directory, at: date)
    let secondURL = try Captures.writePNG(second, to: directory, at: date)

    #expect(firstURL.lastPathComponent == "Capture 1970-01-01T00-00-00Z.png")
    #expect(secondURL.lastPathComponent == "Capture 1970-01-01T00-00-00Z-2.png")
    #expect(try Data(contentsOf: firstURL) == first)
    #expect(try Data(contentsOf: secondURL) == second)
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

@Test @MainActor func noticeIsBelowNotchOrMenuBarOnSelectedScreen() {
    let screen = CGRect(x: -1440, y: 120, width: 1440, height: 900)
    let size = CGSize(width: 330, height: 76)
    for (bar, notch) in [(0, 38), (24, 0), (40, 38)] {
        let visible = CGRect(x: -1440, y: 120, width: 1440, height: 900 - bar)
        let point = CaptureNotice.origin(size: size, frame: screen, visible: visible, safeTop: CGFloat(notch))
        #expect(point.x == -885)
        #expect(point.y + size.height == screen.maxY - CGFloat(max(bar, notch)) - 8)
    }
}

@Test @MainActor func ocrHandlesLineBreaksAtCopyTimeAndKeepsTheOriginalText() async throws {
    let domain = "local.tiroir.ocr.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: domain))
    let board = NSPasteboard.withUniqueName()
    defer { defaults.removePersistentDomain(forName: domain); board.releaseGlobally() }
    let captures = Captures(pasteboard: board, defaults: defaults)
    let image = try captureWithText(height: 300, lines: [(40, "Paris"), (180, "Marseille")])
    let settings = OCRSettings(defaults: defaults)
    #expect(settings.lineBreaks && !settings.precise)
    captures.present(try Captures.Shot(png: image))
    await captures.copyText()
    let original = try #require(captures.text)
    #expect(original.contains("\n"))
    #expect(board.string(forType: .string) == original)
    defaults.set(false, forKey: OCRSettings.lineBreaksKey)
    await captures.copyText()
    #expect(captures.text == original)
    #expect(board.string(forType: .string) == "Paris Marseille")
    #expect(OCRSettings(defaults: defaults).formatted(" Paris\r\n\t\n Marseille  ") == "Paris Marseille")
    defaults.set(true, forKey: OCRSettings.preciseKey)
    let direct = await captures.recognizeSelection(image)
    #expect(direct == "Paris Marseille")
    #expect(board.string(forType: .string) == direct)
    #expect(captures.text == original)
}
