import SwiftUI
import UniformTypeIdentifiers

enum CaptureMode: String, CaseIterable {
    case region = "Zone"
    case window = "Fenêtre"
    case display = "Écran"
    case text = "Texte (OCR)"
    case scroll = "Défilement"

    var symbol: String {
        switch self {
        case .region: "rectangle.dashed"
        case .window: "macwindow"
        case .display: "display"
        case .text: "text.viewfinder"
        case .scroll: "arrow.down.to.line"
        }
    }

    var help: String {
        switch self {
        case .region: "Capturer une zone"
        case .window: "Capturer une fenêtre"
        case .display: "Capturer l’écran principal"
        case .text: "Sélectionner une zone et copier son texte"
        case .scroll: "Sélectionner une zone puis la faire défiler vers le bas"
        }
    }

    func readPNG() throws -> Data? {
        let arguments: [String]
        switch self {
        case .region, .text: arguments = ["-i", "-s"]
        case .window: arguments = ["-i", "-w", "-o"]
        case .display: arguments = ["-m"]
        case .scroll: return nil // La capture défilante utilise ScreenCaptureKit.
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-t", "png"] + arguments + [file.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return try Data(contentsOf: file)
    }
}

enum CaptureDestination: String, CaseIterable {
    case downloads, desktop, pictures

    var directory: FileManager.SearchPathDirectory {
        switch self {
        case .downloads: .downloadsDirectory
        case .desktop: .desktopDirectory
        case .pictures: .picturesDirectory
        }
    }
}

@MainActor
final class Captures: ObservableObject {
    struct Shot {
        let id: UUID
        let png: Data
        let image: NSImage
        let isScrolling: Bool

        init(id: UUID = UUID(), png: Data, isScrolling: Bool = false) throws {
            self.id = id
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: isScrolling ? 8192 : 800
                  ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
            self.png = png
            self.image = NSImage(cgImage: preview, size: .zero)
            self.isScrolling = isScrolling
        }
    }

    @Published private(set) var last: Shot?
    @Published private(set) var text: String?
    @Published var showingText = false
    @Published var message: String?
    @Published private(set) var reading = false
    @Published private(set) var needsPermission = false
    private let pasteboard: NSPasteboard
    let notice = CaptureNotice()
    private let pins: ShotPins
    private var editors: [UUID: ShotEditor] = [:]
    private var revision = 0
    var toPocket: ((Data) throws -> Void)?
    var hasVisibleWindows: Bool { pins.hasVisiblePanels || editors.values.contains { $0.isOpen } }
    var currentEditor: ShotEditor? { last.flatMap { editors[$0.id] } }

    @discardableResult
    func edit() -> Bool {
        guard let last else { return false }
        do {
            let editor = try currentEditor ?? ShotEditor(shot: last, board: pasteboard, pins: pins)
            editors[last.id] = editor
            editor.toPocket = toPocket
            editor.noticePanel = notice
            let id = last.id
            editor.onChange = { [weak self] in
                guard let self, self.last?.id == id else { return }
                self.revision += 1
                self.text = nil
                self.showingText = false
                self.message = nil
            }
            editor.onClose = { [weak self] closed in
                guard let self else { return }
                if self.last?.id == id { self.refreshPreview() }
                else { self.editors[id] = nil }
            }
            editor.open()
            return true
        } catch {
            message = "Impossible d’ouvrir l’éditeur pour cette capture."
            return false
        }
    }

    private var suspended: [ShotEditor] = []

    func suspendEditors() {
        suspended = editors.values.filter { $0.suspend() }
    }

    func restoreEditors() {
        for editor in suspended { editor.restoreAfterCapture() }
        suspended.removeAll()
    }

    func refreshPreview() {
        guard let editor = currentEditor, let png = editor.output(), png != last?.png,
              let updated = try? Shot(id: editor.source.id, png: png, isScrolling: editor.source.isScrolling) else { return }
        last = updated
    }

    private func exportData() -> Data? {
        if let currentEditor { return currentEditor.output() }
        return last?.png
    }

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.pins = ShotPins(pasteboard: pasteboard)
    }

    enum Result {
        case image, copied(String), cancelled, failed
    }

    func take(_ mode: CaptureMode) async -> Result {
        guard !reading else { return .cancelled }
        message = nil
        needsPermission = !(CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess())
        guard !needsPermission else {
            message = "Autorisez l’enregistrement de l’écran pour Tiroir dans Réglages Système, puis relancez l’app."
            return .failed
        }
        do {
            if mode == .scroll {
                guard let capture = try await ScrollCapture().run() else { return .cancelled }
                present(try Shot(png: capture.png, isScrolling: true))
                message = capture.notice
            } else {
                guard let png = try await Task.detached(operation: { try mode.readPNG() }).value else {
                    guard mode == .display else { return .cancelled }
                    message = "Impossible de capturer l’écran."
                    return .failed
                }
                if mode == .text {
                    guard let text = await recognizeSelection(png) else { return .failed }
                    return .copied(text)
                }
                present(try Shot(png: png))
            }
            return .image
        } catch {
            message = mode == .scroll
                ? "Capture interrompue. Vérifiez la zone et l’accès à l’écran, puis réessayez."
                : "Impossible de lire la capture. Réessayez."
            return .failed
        }
    }

    func present(_ shot: Shot?) {
        if let old = currentEditor, !old.isOpen && !suspended.contains(where: { $0 === old }) {
            editors[old.source.id] = nil
        }
        revision += 1
        last = shot
        needsPermission = false
        text = nil
        showingText = false
        message = nil
    }

    func copyImage() {
        guard let png = exportData() else { return }
        pasteboard.clearContents()
        message = pasteboard.setData(png, forType: .png) ? "Image copiée." : "Impossible de copier l’image."
    }

    func save() {
        guard let png = exportData() else { return }
        if let result = Self.savePNG(png) { message = result }
    }

    static func savePNG(_ png: Data) -> String? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(filename(for: .now)).png"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try png.write(to: url, options: .atomic)
            return "Image enregistrée."
        } catch {
            return "Enregistrement impossible. Choisissez un autre emplacement."
        }
    }

    static func writePNG(_ png: Data, to directory: URL, at date: Date = .now) throws -> URL {
        let name = filename(for: date)
        var index = 1
        while true {
            let suffix = index == 1 ? "" : "-\(index)"
            let url = directory.appending(path: "\(name)\(suffix).png", directoryHint: .notDirectory)
            do {
                try png.write(to: url, options: .withoutOverwriting)
                return url
            } catch {
                let details = error as NSError
                guard details.domain == NSCocoaErrorDomain,
                      details.code == CocoaError.Code.fileWriteFileExists.rawValue else { throw error }
                index += 1
            }
        }
    }

    private static func filename(for date: Date) -> String {
        "Capture \(date.formatted(.iso8601).replacingOccurrences(of: ":", with: "-"))"
    }

    func recognizeSelection(_ png: Data) async -> String? {
        guard !reading else { return nil }
        reading = true
        defer { reading = false }
        do {
            let result = try await Task.detached { try TextRecognition.readText(in: png) }.value
            guard !result.isEmpty else {
                message = "Aucun texte détecté."
                return nil
            }
            return copyRecognizedText(result) ? result : nil
        } catch {
            message = "Impossible de lire le texte de la capture."
            return nil
        }
    }

    func copyText() async {
        guard !reading, let png = exportData() else { return }
        let expected = revision
        reading = true
        defer { reading = false }
        do {
            if text == nil {
                let result = try await Task.detached { try TextRecognition.readText(in: png) }.value
                guard expected == revision else { return }
                guard !result.isEmpty else {
                    message = "Aucun texte détecté."
                    return
                }
                text = result
            }
            guard let text else { return }
            showingText = true
            _ = copyRecognizedText(text)
        } catch {
            message = "Impossible de lire le texte de la capture."
        }
    }

    private func copyRecognizedText(_ text: String) -> Bool {
        pasteboard.clearContents()
        let copied = pasteboard.setString(text, forType: .string)
        message = copied ? "Texte copié." : "Copie impossible."
        return copied
    }
}

struct CaptureView: View {
    @ObservedObject var captures: Captures
    let take: (CaptureMode) -> Void

    var body: some View {
        ToolStack {
            HStack(spacing: 8) {
                modeButton(.region)
                modeButton(.window)
                modeButton(.display)
            }
            HStack(spacing: 8) {
                modeButton(.text)
                modeButton(.scroll)
            }

            if let shot = captures.last {
                if captures.text != nil {
                    Picker("Aperçu", selection: $captures.showingText) {
                        Text("Image").tag(false)
                        Text("Texte").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                }
                preview(shot)
                    .id(shot.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    Button("Annoter", systemImage: "pencil.tip") { captures.edit() }
                        .help("Ouvrir l’éditeur de capture")
                    Button("Copier") { captures.copyImage() }
                        .help("Copier l’image")

                    Button("OCR") { Task { await captures.copyText() } }
                        .help("Copier le texte de l’image")
                    Button("Enregistrer…") { captures.save() }
                    closePreview { captures.present(nil) }
                }
                .controlSize(.small)
                .disabled(captures.reading)
            } else {
                ToolPlaceholder(icon: "viewfinder", title: "Capturer l’écran",
                                detail: "Défilement capture une page longue. Texte (OCR) copie le texte de la zone sélectionnée.")
            }

            if captures.reading {
                ProgressView("Lecture du texte…").controlSize(.small)
            } else if let message = captures.message {
                Text(message).font(.callout).multilineTextAlignment(.center)
                if captures.needsPermission {
                    Button("Ouvrir les réglages") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    private func modeButton(_ mode: CaptureMode) -> some View {
        ToolAction(title: mode.rawValue, icon: mode.symbol, alignment: .center) { take(mode) }
            .disabled(captures.reading)
            .help(mode.help)
    }

    private func closePreview(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Fermer l’aperçu", systemImage: "xmark").labelStyle(.iconOnly)
        }
        .help("Fermer l’aperçu")
    }

    private func textPreview(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func preview(_ shot: Captures.Shot) -> some View {
        if captures.showingText, let text = captures.text {
            textPreview(text)
        } else if shot.isScrolling {
            ScrollView {
                Image(nsImage: shot.image).resizable().scaledToFit()
                    .accessibilityLabel("Capture défilante")
            }
        } else {
            Image(nsImage: shot.image).resizable().scaledToFit()
                .accessibilityLabel("Dernière capture")
        }
    }
}
