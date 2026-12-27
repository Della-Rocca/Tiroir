import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Tiroir

@Test func pdfMergeAndSplitFollowSelectionOrderAcrossDocuments() throws {
    let fixture = try PDFFixture()
    let first = try fixture.textPDF(["Alpha", "Beta"], named: "PDF fusionné.pdf")
    let second = try fixture.textPDF(["Gamma"], named: "Autre.pdf")
    let original = try Data(contentsOf: first)
    let firstPages = try PDFEngine.pages(in: first)
    let secondPages = try PDFEngine.pages(in: second)
    #expect(firstPages.map(\.index) == [0, 1])
    let selection = [firstPages[1], secondPages[0], firstPages[0], firstPages[1]]

    let merged = try #require(PDFEngine.export(selection, operation: .merge, to: fixture.directory).first)
    #expect(merged != first)
    #expect(try Data(contentsOf: first) == original)
    #expect(try PDFFixture.pageText(at: merged) == ["Beta", "Gamma", "Alpha", "Beta"])

    let collision = fixture.directory.appendingPathComponent("Page 1.pdf")
    try Data("préexistant".utf8).write(to: collision)
    let split = try PDFEngine.export(selection, operation: .split, to: fixture.directory)
    #expect(try split.map { try PDFFixture.pageText(at: $0) } == [["Beta"], ["Gamma"], ["Alpha"], ["Beta"]])
    #expect(try String(contentsOf: collision, encoding: .utf8) == "préexistant")
}

@Test func pdfCompressionKeepsSelectableTextAndLimitsSizeForAFullDocument() throws {
    let fixture = try PDFFixture()
    let paddedContent = "BT /F1 14 Tf 10 30 Td (Texte intact) Tj ET\n%" + String(repeating: " ", count: 40_000)
    let source = try fixture.pdf(
        contents: [Data(paddedContent.utf8), Data("BT /F1 14 Tf 10 30 Td (Suite) Tj ET".utf8)],
        named: "Complet.pdf"
    )
    let pages = try PDFEngine.pages(in: source)
    let export = try PDFEngine.exportResult(pages, operation: .compress, to: fixture.directory)
    let result = try #require(export.files.first)
    let sourceLength = try Data(contentsOf: source).count
    #expect(try PDFFixture.pageText(at: result) == ["Texte intact", "Suite"])
    #expect(try Data(contentsOf: result).count <= sourceLength)
    #expect(export.inputBytes == Int64(sourceLength))

    let other = try fixture.textPDF(["Autre source"], named: "Autre.pdf")
    let otherPage = try #require(PDFEngine.pages(in: other).first)
    let reorderedExport = try PDFEngine.exportResult(
        [pages[1], otherPage, pages[0]], operation: .compress, to: fixture.directory
    )
    let reordered = try #require(reorderedExport.files.first)
    #expect(try PDFFixture.pageText(at: reordered) == ["Suite", "Autre source", "Texte intact"])
    #expect(reorderedExport.inputBytes == nil)
}

@Test func pdfCompressionReducesImageDataAndPreservesDocumentOutline() throws {
    let fixture = try PDFFixture()
    let image = PDFFixture.stream(
        "/Type /XObject /Subtype /Image /Width 1024 /Height 1024 /ColorSpace /DeviceRGB /BitsPerComponent 8",
        Data(repeating: 68, count: 1024 * 1024 * 3)
    )
    let source = try fixture.pdf(
        contents: [Data("q 100 0 0 55 0 0 cm /Photo Do Q".utf8)],
        xObjects: "/Photo 7 0 R",
        extraObjects: [
            image,
            Data("<< /Type /Outlines /First 9 0 R /Last 9 0 R /Count 1 >>".utf8),
            Data("<< /Title (Index) /Parent 8 0 R /Dest [4 0 R /Fit] >>".utf8)
        ],
        catalog: "/Outlines 8 0 R"
    )
    let result = try #require(PDFEngine.export(
        PDFEngine.pages(in: source), operation: .compress, to: fixture.directory
    ).first)
    #expect(try Data(contentsOf: result).count < Data(contentsOf: source).count)
    let compressed = try #require(PDFDocument(url: result))
    #expect(compressed.outlineRoot?.child(at: 0)?.label == "Index")
}

@Test func pdfThumbnailIsSmallAndRespectsRotation() throws {
    let fixture = try PDFFixture()
    let source = try fixture.pdf(contents: [Data("0 0 0 rg 10 10 20 20 re f".utf8)], rotation: 90)
    let page = try #require(PDFEngine.pages(in: source).first)
    let thumbnail = try #require(PDFEngine.thumbnail(for: page))
    #expect(thumbnail.height > thumbnail.width)
    #expect(max(thumbnail.width, thumbnail.height) <= 144)
    #expect(PDFEngine.thumbnail(for: PDFPageRef(url: source, index: -1)) == nil)
}

@Test func pdfExtractionKeepsEmbeddedDimensionsAndFindsNestedImages() throws {
    let fixture = try PDFFixture()
    let raw = PDFFixture.stream(
        "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
        Data([120, 156, 251, 207, 0, 4, 255, 1, 6, 255, 1, 255]) // Red and blue RGB pixels.
    )
    let jpegBytes = try PDFFixture.jpeg()
    let jpeg = PDFFixture.stream(
        "/Type /XObject /Subtype /Image /Width 1 /Height 3 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode",
        jpegBytes
    )
    let form = PDFFixture.stream(
        "/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << /XObject << /Inner 12 0 R /Photo 10 0 R >> >>",
        Data("/Inner Do".utf8)
    )
    let inner = PDFFixture.stream(
        "/Type /XObject /Subtype /Form /BBox [0 0 1 1]",
        Data("/Photo Do".utf8)
    )
    let source = try fixture.pdf(
        contents: [Data("/Form Do /Raw Do /Raw Do".utf8), Data("/Raw Do".utf8)],
        xObjects: "/Raw 9 0 R /Form 11 0 R", extraObjects: [raw, jpeg, form, inner]
    )
    let pages = try PDFEngine.pages(in: source)
    let images = try PDFEngine.export([pages[1], pages[0]], operation: .extractImages, to: fixture.directory)
    try #require(images.map(\.pathExtension) == ["png", "jpg", "png"])
    let first = try PDFFixture.image(at: images[0])
    #expect(first.width == 2 && first.height == 1)
    #expect(try PDFFixture.pixels(first) == [255, 0, 0, 255, 0, 0, 255, 255])
    #expect(try Data(contentsOf: images[1]) == jpegBytes)
}

@Test func pdfExtractionKeepsIndexedColorsAndSoftMask() throws {
    let fixture = try PDFFixture()
    let indexed = PDFFixture.stream(
        "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /Colors /BitsPerComponent 1 /SMask 8 0 R",
        Data([0b0100_0000])
    )
    let alpha = PDFFixture.stream(
        "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8",
        Data([0, 255])
    )
    let source = try fixture.pdf(
        contents: [Data("/Indexed Do".utf8)], xObjects: "/Indexed 7 0 R",
        colorSpaces: "/Colors [/Indexed /DeviceRGB 1 <FF00000000FF>]",
        extraObjects: [indexed, alpha]
    )
    let result = try #require(PDFEngine.export(
        PDFEngine.pages(in: source), operation: .extractImages, to: fixture.directory
    ).first)
    let pixels = try PDFFixture.pixels(PDFFixture.image(at: result))
    #expect(pixels == [0, 0, 0, 0, 0, 0, 255, 255])
}

@Test func pdfBrokenImageLeavesNoPartialExport() throws {
    let fixture = try PDFFixture()
    let image = "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8"
    let source = try fixture.pdf(contents: [Data("/Good Do /Truncated Do".utf8)], xObjects: "/Good 7 0 R /Truncated 8 0 R",
        extraObjects: [PDFFixture.stream(image, Data([255, 0, 0])), PDFFixture.stream(image, Data([0]))])
    let output = fixture.directory.appendingPathComponent("Exports", isDirectory: true)
    #expect {
        try PDFEngine.export(PDFEngine.pages(in: source), operation: .extractImages, to: output)
    } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("Impossible de lire une image intégrée") == true
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
}

@Test func pdfErrorsAreLocalizedAndPublishNoIncompleteFiles() throws {
    let fixture = try PDFFixture()
    let source = try fixture.textPDF(["Texte"], named: "Texte.pdf")
    let invalid = fixture.directory.appendingPathComponent("Invalide.pdf")
    let locked = fixture.directory.appendingPathComponent("Verrouillé.pdf")
    let output = fixture.directory.appendingPathComponent("Exports", isDirectory: true)
    try Data("fichier invalide".utf8).write(to: invalid)
    let options = [kCGPDFContextOwnerPassword: "proprietaire", kCGPDFContextUserPassword: "lecteur"]
    var bounds = CGRect(x: 0, y: 0, width: 120, height: 60)
    let writer = try #require(CGContext(locked as CFURL, mediaBox: &bounds, options as CFDictionary))
    writer.beginPDFPage(nil)
    writer.endPDFPage()
    writer.closePDF()
    #expect(try #require(PDFDocument(url: locked)).isLocked)

    #expect { try PDFEngine.pages(in: invalid) } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("Impossible de lire le PDF") == true
    }
    #expect { try PDFEngine.pages(in: locked) } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("verrouillé par un mot de passe") == true
    }
    #expect { try PDFEngine.export([], operation: .merge, to: output) } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("Sélectionnez") == true
    }
    #expect {
        try PDFEngine.export([PDFPageRef(url: source, index: Int.max)], operation: .split, to: output)
    } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("introuvable") == true
    }
    #expect {
        try PDFEngine.export(PDFEngine.pages(in: source), operation: .extractImages, to: output)
    } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("Aucune image intégrée") == true
    }
    #expect {
        try PDFEngine.export(PDFEngine.pages(in: source), operation: .merge, to: invalid)
    } throws: {
        ($0 as? LocalizedError)?.errorDescription?.contains("Impossible d’écrire") == true
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
    #expect(try String(contentsOf: invalid, encoding: .utf8) == "fichier invalide")
}

@Test func pdfConcurrentExportsUseDistinctPaths() async throws {
    let fixture = try PDFFixture()
    let source = try fixture.textPDF(["Export simultané"], named: "Source.pdf")
    let pages = try PDFEngine.pages(in: source)
    let directory = fixture.directory.appendingPathComponent("Exports", isDirectory: true)
    let results = try await withThrowingTaskGroup(of: [URL].self) { group in
        for _ in 0..<4 {
            group.addTask { try PDFEngine.export(pages, operation: .merge, to: directory) }
        }
        var urls: [URL] = []
        for try await files in group { urls.append(contentsOf: files) }
        return urls
    }
    #expect(Set(results).count == 4)
    #expect(try results.map { try PDFFixture.pageText(at: $0).count } == [1, 1, 1, 1])
}

private final class PDFFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TiroirTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func textPDF(_ lines: [String], named name: String) throws -> URL {
        try pdf(contents: lines.map { Data("BT /F1 14 Tf 10 30 Td (\($0)) Tj ET".utf8) }, named: name)
    }

    func pdf(
        contents: [Data], named name: String = "Images.pdf", rotation: Int = 0,
        xObjects: String = "", colorSpaces: String = "", extraObjects: [Data] = [], catalog: String = ""
    ) throws -> URL {
        let kids = contents.indices.map { "\(4 + 2 * $0) 0 R" }.joined(separator: " ")
        var objects = [
            Data("<< /Type /Catalog /Pages 2 0 R \(catalog) >>".utf8),
            Data("<< /Type /Pages /Count \(contents.count) /Kids [\(kids)] >>".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8)
        ]
        for (index, content) in contents.enumerated() {
            let resources = "/Font << /F1 3 0 R >> /XObject << \(xObjects) >> /ColorSpace << \(colorSpaces) >>"
            objects.append(Data(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 60] /Rotate \(rotation) /Resources << \(resources) >> /Contents \(5 + 2 * index) 0 R >>".utf8
            ))
            objects.append(Self.stream("", content))
        }
        // Keep image object numbers stable for one- and two-page test documents.
        if !extraObjects.isEmpty { objects.append(Data("null".utf8)) }
        objects.append(contentsOf: extraObjects)
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n".utf8))
            pdf.append(object)
            pdf.append(Data("\nendobj\n".utf8))
        }
        let xref = pdf.count
        pdf.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        pdf.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        let url = directory.appendingPathComponent(name)
        try pdf.write(to: url)
        return url
    }

    static func stream(_ dictionary: String, _ bytes: Data) -> Data {
        Data("<< \(dictionary) /Length \(bytes.count) >>\nstream\n".utf8) + bytes + Data("\nendstream".utf8)
    }

    static func pageText(at url: URL) throws -> [String] {
        let document = try #require(PDFDocument(url: url))
        return try (0..<document.pageCount).map { try #require(document.page(at: $0)?.string) }
    }

    static func image(at url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    static func jpeg() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 3))
        let buffer = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(encoder))
        return buffer as Data
    }

    static func pixels(_ image: CGImage) throws -> [UInt8] {
        let stride = image.width * 4
        var pixels = [UInt8](repeating: 0, count: stride * image.height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }
}
