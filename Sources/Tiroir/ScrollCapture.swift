import ScreenCaptureKit
import SwiftUI
import VideoToolbox

// Une seule image en attente pour ne pas accumuler les buffers d’écran pendant l’assemblage.
final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    private let channel = AsyncThrowingStream<CGImage, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var images: AsyncThrowingStream<CGImage, Error> { channel.stream }

    func finish() { channel.continuation.finish() }

    func start(in region: ScrollRegion, excluding windows: Set<CGWindowID>) async throws -> SCStream {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw CocoaError(.fileReadUnknown)
        }
        let ownApps = content.applications.filter { $0.processID == getpid() }
        let filter: SCContentFilter
        if ownApps.isEmpty {
            let excluded = content.windows.filter { windows.contains($0.windowID) || $0.owningApplication?.processID == getpid() }
            filter = SCContentFilter(display: display, excludingWindows: excluded)
        } else {
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        }
        let config = SCStreamConfiguration()
        config.sourceRect = region.sourceRect
        config.width = Int((region.rect.width * CGFloat(filter.pointPixelScale)).rounded())
        config.height = Int((region.rect.height * CGFloat(filter.pointPixelScale)).rounded())
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 8)
        config.queueDepth = 4
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "Tiroir.capture"))
        try await stream.startCapture()
        return stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        receive(sample)
    }

    func receive(_ sample: CMSampleBuffer) {
        guard sample.isValid, let buffer = sample.imageBuffer,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
              let image else {
            channel.continuation.finish(throwing: CocoaError(.fileReadCorruptFile))
            return
        }
        channel.continuation.yield(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        channel.continuation.finish(throwing: error)
    }
}

private actor Assembly {
    private let stitcher = ScrollStitcher()

    func append(_ image: CGImage) throws -> (ScrollStitcher.Update, Int) {
        let change = try stitcher.append(image)
        return (change, stitcher.height)
    }

    func png() throws -> Data {
        let image = try stitcher.result()
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}

@MainActor
final class ScrollCapture: ObservableObject {
    struct Result {
        let png: Data
        let notice: String?
    }

    @Published private(set) var height = 0
    @Published private(set) var missed = false
    @Published private(set) var ending = false
    private var cancelled = false
    private let frames = ScrollFrames()
    private let picker = ScrollSelection()
    private let assembly = Assembly()

    func run() async throws -> Result? {
        // Une autre configuration d’écrans ou un changement d’espace invalide la zone choisie.
        let notifications: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didChangeScreenParametersNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification)
        ]
        let observers = notifications.map { center, name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.cancel() }
            }
            return (center, token)
        }
        defer { for (center, token) in observers { center.removeObserver(token) } }
        guard let region = await picker.select(), !cancelled else { return nil }
        let windows = showControls(around: region)
        defer { windows.forEach { $0.orderOut(nil) } }

        // Laisser disparaître le masque de sélection avant la première vue.
        try await Task.sleep(for: .milliseconds(120))
        guard !cancelled else { return nil }
        let stream = try await frames.start(in: region, excluding: Set(windows.map { CGWindowID($0.windowNumber) }))
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            if height == 0 { frames.finish() }
        }
        defer { timeout.cancel() }
        do {
            for try await image in frames.images {
                if cancelled { break }
                try await accept(image)
                if ending { break }
            }
        } catch {
            guard height > 0, !cancelled else {
                try? await stream.stopCapture()
                if cancelled { return nil }
                throw error
            }
            notice = "Capture interrompue. L’image s’arrête au dernier raccord."
        }
        try? await stream.stopCapture()
        return try await result()
    }

    private var notice: String?

    func accept(_ image: CGImage) async throws {
        let (update, pixels) = try await assembly.append(image)
        switch update {
        case .added, .unchanged:
            missed = false
            height = pixels
        case .noMatch:
            missed = true
        case .limitReached:
            notice = "Limite atteinte. L’image s’arrête au dernier raccord."
            finish()
        }
    }

    func finish() {
        ending = true
        frames.finish()
    }

    func cancel() {
        cancelled = true
        picker.finish(nil)
        finish()
    }

    func result() async throws -> Result? {
        guard !cancelled else { return nil }
        ending = true
        if missed && notice == nil { notice = "L’image s’arrête au dernier raccord réussi." }
        let png = try await assembly.png()
        return cancelled ? nil : Result(png: png, notice: notice)
    }

    private func showControls(around region: ScrollRegion) -> [NSPanel] {
        let border = overlay()
        border.ignoresMouseEvents = true
        border.setFrame(region.rect.insetBy(dx: -2, dy: -2), display: false)
        border.contentView?.wantsLayer = true
        border.contentView?.layer?.borderColor = NSColor.controlAccentColor.cgColor
        border.contentView?.layer?.borderWidth = 2
        border.orderFrontRegardless()

        let controls = overlay()
        controls.hasShadow = true
        controls.title = "Capture défilante"
        let view = NSHostingView(rootView: ScrollControls(capture: self))
        controls.contentView = view
        let size = view.fittingSize
        controls.setFrame(CGRect(origin: region.controlsOrigin(size: size), size: size), display: false)
        controls.orderFrontRegardless()
        return [border, controls]
    }

    private func overlay() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        return window
    }
}

struct ScrollControls: View {
    @ObservedObject var capture: ScrollCapture

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(capture.height == 0 ? "Préparation…" : "Hauteur de \(capture.height) px")
                    .font(.body.weight(.medium).monospacedDigit())
                if capture.ending {
                    Text("Assemblage en cours…")
                } else if capture.missed {
                    Text("Remontez un peu pour retrouver le raccord.")
                } else if capture.height > 0 {
                    Text("Faites défiler lentement vers le bas.")
                }
            }
            .font(.callout)
            .frame(width: 247, height: 38, alignment: .leading)
            Button("Annuler") { capture.cancel() }
            Button("Terminer") { capture.finish() }
                .buttonStyle(.borderedProminent)
                .disabled(capture.height == 0 || capture.ending)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
        .captureOverlay()
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }
}

extension View {
    @ViewBuilder func captureOverlay() -> some View {
        if #available(macOS 26, *) {
            glassEffect()
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
