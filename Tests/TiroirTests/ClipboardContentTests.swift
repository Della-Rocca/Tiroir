import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Tiroir

@MainActor
@Suite(.serialized)
struct ClipboardContentTests {
    // Ces anciens noms existent sur le tableau global, mais ne sont pas des UTI de NSPasteboardItem.
    @Test(arguments: ["NSFilenamesPboardType", "NSFilesPromisePboardType"])
    func ignoresLegacyFileTypes(marker: String) {
        #expect(ClipboardPrivacy.offersFile([.string, .png, .init(marker)]))
    }

    @Test(arguments: [
        "public.file-url",
        "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type",
        "com.apple.NSFilePromiseItemMetaData"
    ])
    func ignoresFileNamesAndPreviewsWithoutRequestingThem(marker: String) async throws {
        let fixture = ContentFixture()
        defer { fixture.close() }
        let provider = FilePreviewProvider(image: try imageData(UTType.png.identifier))
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string, .png])
        try #require(item.setString("file:///tmp/photographie.png", forType: .init(marker)))

        await fixture.poll(item)

        #expect(provider.requestCount == 0)
        #expect(fixture.history.recent.isEmpty)
    }

    @Test func ignoresFileURLsAndKeepsWebImages() async throws {
        let fixture = ContentFixture()
        defer { fixture.close() }
        let png = try imageData(UTType.png.identifier)
        for url in ["file:///tmp/photographie.png", "https://example.com/photographie.png"] {
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            item.setString(url, forType: .URL)
            await fixture.poll(item)
            #expect(fixture.history.recent.count == (url.hasPrefix("file:") ? 0 : 1))
        }
    }

    @Test(arguments: ClipboardImage.contentTypes.map(\.identifier))
    func savesImageDataWithoutText(type: String) async throws {
        let fixture = ContentFixture()
        defer { fixture.close() }
        let item = NSPasteboardItem()
        item.setData(try imageData(type), forType: .init(type))

        await fixture.poll(item)

        let clip = try #require(fixture.history.recent.first)
        guard case .image(let image) = clip.content else { Issue.record("Image attendue"); return }
        #expect(image.width == 160 && image.height == 80)
    }

    @Test func acceptsAnImageWithBlankTextButRejectsSensitiveCompanionText() async throws {
        let fixture = ContentFixture()
        defer { fixture.close() }
        let png = try imageData(UTType.png.identifier)
        for text in ["Mot de passe : exemple", "   "] {
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            item.setString(text, forType: .string)
            await fixture.poll(item)
            #expect(fixture.history.recent.count == (text == "   " ? 1 : 0))
        }
    }

    @Test func restoresNormalizedPNGWithItsOriginalBytes() throws {
        let png = try imageData(UTType.png.identifier)
        let image = try #require(ClipboardImage(data: png, storedPNG: true))
        #expect(image.png == png)
        #expect(image.width == 160 && image.height == 80)
        #expect(image.thumbnail.width == 96 && image.thumbnail.height == 48)
        #expect(ClipboardImage(data: Data(png.dropLast(2)), storedPNG: true) == nil)
        #expect(ClipboardImage(data: try imageData(UTType.jpeg.identifier), storedPNG: true) == nil)
    }

    private func imageData(_ type: String) throws -> Data {
        if type == UTType.webP.identifier {
            let fixture = "UklGRl4AAABXRUJQVlA4IFIAAADwBQCdASqgAFAAPpFIoUylpCMiIKgAsBIJaW7hc+lw"
                + "AAGGVANdTe4i8sA11N7iLywDXU3uIvK7gAD++uL//kkermOg//jebzWidiDoKHCAAAAA"
            return try #require(Data(base64Encoded: fixture))
        }
        let context = try #require(CGContext(
            data: nil, width: 160, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 80))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data as CFMutableData, type as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

@MainActor
private final class ContentFixture {
    private let board = NSPasteboard.withUniqueName()
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let suite = UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    lazy var history = ClipboardHistory(board: board, directory: directory, defaults: defaults,
                                        frontmostID: { "com.apple.finder" })

    func poll(_ item: NSPasteboardItem) async {
        if !history.recording { history.setRecording(true) }
        board.clearContents()
        #expect(board.writeObjects([item]))
        await history.poll()
    }

    func close() {
        history.setRecording(false)
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class FilePreviewProvider: NSObject, NSPasteboardItemDataProvider {
    private let image: Data
    private(set) var requestCount = 0

    init(image: Data) {
        self.image = image
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        requestCount += 1
        if type == .png {
            item.setData(image, forType: type)
        } else {
            item.setString("photographie.png", forType: type)
        }
    }
}
