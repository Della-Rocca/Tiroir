import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Testing
@testable import Tiroir

@Suite(.serialized)
@MainActor
struct ShotPinTests {
    @Test func testFrameFitsScreenAndKeepsImageRatio() {
        let screen = NSRect(x: -1600, y: 120, width: 1400, height: 900)
        let landscape = ShotPinGeometry.clamp(
            NSRect(x: -2000, y: 750, width: 2000, height: 1000), to: screen
        )
        #expect(landscape == NSRect(x: -1600, y: 320, width: 1400, height: 700))

        let portrait = ShotPinGeometry.clamp(
            NSRect(x: -280, y: -100, width: 200, height: 2000), to: screen
        )
        #expect(portrait == NSRect(x: -290, y: 120, width: 90, height: 900))
    }

    @Test func testPinRejectsCorruptAndNonPNGData() async throws {
        let pins = ShotPins()
        #expect(throws: (any Error).self) { try pins.pin(Data([1, 2, 3])) }
        let jpeg = try imageData(as: .jpeg)
        #expect(throws: (any Error).self) { try pins.pin(jpeg) }
        let png = try imageData()
        #expect(throws: (any Error).self) { try pins.pin(Data(png.prefix(png.count / 2))) }
    }

    @Test func testPinKeepsMultipleIndependentPanels() async throws {
        let application = NSApplication.shared
        try #require(NSScreen.main != nil)
        let existing = Set(application.windows.map(ObjectIdentifier.init))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pins = ShotPins(pasteboard: board)
        defer { pins.closeAll() }
        let png = try imageData()
        try pins.pin(png)
        try pins.pin(png)
        let visible = application.windows.filter { $0.isVisible && !existing.contains(ObjectIdentifier($0)) }
        #expect(visible.count == 2)
        for panel in visible {
            #expect(panel.level == .floating)
            #expect(panel.styleMask.contains(.resizable))
            #expect(panel.isMovableByWindowBackground)
            #expect(panel.contentAspectRatio == NSSize(width: 256, height: 128))
            let screen = try #require(panel.screen)
            #expect(screen.visibleFrame.contains(panel.frame))
        }
        let first = try #require(visible.first)
        let content = try #require(first.contentView)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero,
                                                     modifierFlags: [], timestamp: 0,
                                                     windowNumber: first.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(content.menu(for: event))
        let copy = try #require(menu.item(withTitle: "Copier le PNG"))
        let copyAction = try #require(copy.action)
        #expect(application.sendAction(copyAction, to: copy.target, from: copy))
        #expect(board.data(forType: .png) == png)
        let opacity = try #require(menu.item(withTitle: "Opacité")?.submenu)
        let halfOpacity = try #require(opacity.item(withTag: 50))
        let changeOpacity = try #require(halfOpacity.action)
        #expect(application.sendAction(changeOpacity, to: halfOpacity.target, from: halfOpacity))
        #expect(first.alphaValue == 0.5)

        let close = try #require(content.subviews.compactMap { $0 as? NSButton }.first)
        content.mouseEntered(with: event)
        #expect(!close.isHidden)
        content.mouseExited(with: event)
        #expect(close.isHidden)
        content.mouseEntered(with: event)
        close.performClick(nil)
        #expect(visible.filter(\.isVisible).count == 1)
        pins.closeAll()
        #expect(visible.allSatisfy { !$0.isVisible })
    }

    @Test func testDragHandleSizesToToolbarWithoutRenderingPNG() async {
        _ = NSApplication.shared
        var pngRequests = 0
        let handle = NSHostingView(rootView: ShotDragHandle {
            pngRequests += 1
            return nil
        })
        #expect(handle.fittingSize == NSSize(width: 42, height: 28))
        #expect(pngRequests == 0)
    }

    @Test func testDragAdvertisesPNGAndFilePromiseOnSameItem() async throws {
        let png = try imageData()
        let provider = ShotPNGDragProvider(png: png)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let types = Set(provider.writableTypes(for: pasteboard))
        #expect(types.contains(.png))
        #expect(!types.isDisjoint(with: NSFilePromiseReceiver.readableDraggedTypes.map {
            NSPasteboard.PasteboardType($0)
        }))
        #expect(provider.fileType == UTType.png.identifier)
        #expect(provider.pasteboardPropertyList(forType: .png) as? Data == png)
        #expect(pasteboard.writeObjects([provider]))
        #expect(pasteboard.pasteboardItems?.count == 1)
        #expect(pasteboard.pasteboardItems?.first?.data(forType: .png) == png)
    }

    @Test func testPromiseWritesOriginalBytesWithoutOverwriting() async throws {
        let png = try imageData()
        let provider = ShotPNGDragProvider(png: png)
        let delegate = try #require(provider.delegate)
        let filename = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
        #expect(URL(fileURLWithPath: filename).pathExtension == "png")
        #expect(URL(fileURLWithPath: filename).lastPathComponent == filename)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent(filename)
        let existing = directory.appendingPathComponent("existant.png")
        let existingData = Data([13, 37])
        try existingData.write(to: existing)

        let first = await fulfill(delegate, provider: provider, at: destination)
        #expect(first == nil)
        #expect(try Data(contentsOf: destination) == png)
        let collision = await fulfill(delegate, provider: provider, at: existing)
        #expect(collision != nil)
        #expect(try Data(contentsOf: existing) == existingData)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == Set([filename, existing.lastPathComponent]))
    }

    private func fulfill(_ delegate: NSFilePromiseProviderDelegate, provider: NSFilePromiseProvider,
                         at url: URL) async -> Error? {
        await withCheckedContinuation { continuation in
            delegate.filePromiseProvider(provider, writePromiseTo: url) { error in
                continuation.resume(returning: error)
            }
        }
    }

    private func imageData(as type: UTType = .png) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 256, height: 128,
                                               bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 128))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
