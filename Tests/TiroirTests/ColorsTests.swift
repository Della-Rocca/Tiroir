import AppKit
import Testing
@testable import Tiroir

struct ColorsTests {
    @Test func hexNormalization() {
        #expect(HexColor(hex: " #2aB7f0\n")?.hex == "#2AB7F0")
        #expect(HexColor(hex: "323232")?.hex == "#323232")
        for invalid in ["", "#123", "##123456", "#12345678", "123_45", "+12345", "#abcdefg"] {
            #expect(HexColor(hex: invalid) == nil)
        }
    }

    @Test func sRGBSampleRoundsToEightBitChannels() {
        let sample = NSColor(srgbRed: 0.5, green: 0.25, blue: 1, alpha: 1)
        #expect(HexColor(sample)?.hex == "#8040FF")
    }

    @Test func contrastIsSymmetricAndHasExpectedExtremes() {
        #expect(HexColor.black.contrast(with: .black) == 1)
        #expect(abs(HexColor.black.contrast(with: .white) - 21) < 1e-12)
        #expect(HexColor.white.contrast(with: .black) == HexColor.black.contrast(with: .white))
    }

    @Test func relativeLuminanceUsesSRGBLinearization() throws {
        let red = try #require(HexColor(hex: "#FF0000"))
        let blue = try #require(HexColor(hex: "#0000FF"))
        #expect(abs(red.contrast(with: .white) - 3.99847677) < 1e-8)
        #expect(abs(blue.contrast(with: .white) - 8.59247136) < 1e-8)
    }

    @Test func thresholdsUseUnroundedContrast() {
        #expect(!ContrastLevel.aa.passes(4.499, largeText: false))
        #expect(ContrastLevel.aa.passes(4.5, largeText: false))
        #expect(!ContrastLevel.aa.passes(2.999, largeText: true))
        #expect(ContrastLevel.aa.passes(3, largeText: true))
        #expect(!ContrastLevel.aaa.passes(6.999, largeText: false))
        #expect(ContrastLevel.aaa.passes(7, largeText: false))
        #expect(!ContrastLevel.aaa.passes(4.499, largeText: true))
        #expect(ContrastLevel.aaa.passes(4.5, largeText: true))
    }
}

private final class TestColorSampler: NSColorSampler {
    var selection: NSColor?
    override func show(selectionHandler: @escaping (NSColor?) -> Void) {
        selectionHandler(selection)
    }
}

@Test @MainActor func pinnedSamplerUpdatesOnlyItsTargetAndNeverOpensThePanel() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let domain = "local.tiroir.colors.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: domain))
    let board = NSPasteboard.withUniqueName()
    defer {
        defaults.removePersistentDomain(forName: domain)
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }
    let sampler = TestColorSampler()
    let app = Tiroir(notebook: Notebook(directory: directory.appending(path: "Notes")),
                     clipboard: ClipboardHistory(board: board, directory: directory.appending(path: "Copies"),
                                                 defaults: defaults),
                     defaults: defaults, sampler: sampler, pocket: Pocket(copyBoard: board))
    for (flags, color) in [(NSEvent.ModifierFlags(), NSColor.white), (.shift, .black), (.shift, nil)] {
        sampler.selection = color
        app.sampleColor(.target(for: flags))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { DispatchQueue.main.async { continuation.resume() } }
        }
        #expect(!app.visible)
        #expect(app.tool == .dashboard)
        #expect(defaults.string(forKey: "colors.textHex") == "#FFFFFF")
        #expect(defaults.string(forKey: "colors.backgroundHex") == (flags.contains(.shift) ? "#000000" : nil))
    }
}
