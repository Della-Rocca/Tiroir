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
        let id = UUID()
        let png: Data
        let isScrolling: Bool

        init(png: Data, isScrolling: Bool = false) throws {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
            else { throw CocoaError(.fileReadCorruptFile) }
            self.png = png
            self.isScrolling = isScrolling
        }
    }

    @Published private(set) var last: Shot?
    @Published private(set) var text: String?
    private var textIsPrecise = false
    private let defaults: UserDefaults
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
                self.message = nil
            }
            editor.onClose = { [weak self] closed in
                guard let self else { return }
                if self.last?.id != id { self.editors[id] = nil }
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

    private func exportData() -> Data? {
        if let currentEditor { return currentEditor.output() }
        return last?.png
    }

    init(pasteboard: NSPasteboard = .general, defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
            let settings = OCRSettings(defaults: defaults)
            let result = settings.formatted(try await settings.read(png))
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
        guard !reading, last != nil else { return }
        let settings = OCRSettings(defaults: defaults)
        let expected = revision
        reading = true
        defer { reading = false }
        do {
            if text == nil || textIsPrecise != settings.precise {
                guard let png = exportData() else { return }
                let result = try await settings.read(png)
                guard expected == revision else { return }
                guard !result.isEmpty else {
                    message = "Aucun texte détecté."
                    return
                }
                text = result
                textIsPrecise = settings.precise
            }
            guard let text else { return }
            _ = copyRecognizedText(settings.formatted(text))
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
    @AppStorage(OCRSettings.lineBreaksKey) private var lineBreaks = true
    let take: (CaptureMode) -> Void

    var body: some View {
        ToolStack {
            VStack(spacing: ToolLayout.gap) {
                modeButton(.region, title: "Capturer une zone")
                modeButton(.window, title: "Capturer une fenêtre")
                modeButton(.display, title: "Capturer l’écran")
            }
            HStack(spacing: ToolLayout.gap) {
                modeButton(.text, title: "Copier du texte (OCR)")
                modeButton(.scroll, title: "Capture défilante")
            }
            Toggle("Conserver les retours à la ligne (OCR)", isOn: $lineBreaks)
                .disabled(captures.reading)

            if captures.reading {
                ProgressView("Lecture du texte…").controlSize(.small)
            } else if let message = captures.message {
                Text(message).toolHint()
                if captures.needsPermission {
                    Button("Ouvrir les réglages") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }

            if captures.last != nil {
                Spacer(minLength: 0)
                Divider()
                ToolBarRow {
                    Button("Rouvrir la dernière capture", systemImage: "photo") { captures.edit() }
                    Spacer()
                    Menu("Actions de la dernière capture", systemImage: "ellipsis.circle") {
                        Button("Copier l’image") { captures.copyImage() }
                        Button("Copier le texte (OCR)") { Task { await captures.copyText() } }
                        Button("Enregistrer sous…") { captures.save() }
                        Divider()
                        Button("Retirer la dernière capture") { captures.present(nil) }
                    }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                .disabled(captures.reading)
            }
        }
    }

    private func modeButton(_ mode: CaptureMode, title: String) -> some View {
        ToolAction(title: title, icon: mode.symbol, height: 32) { take(mode) }
            .disabled(captures.reading)
            .help(mode.help)
    }
}
