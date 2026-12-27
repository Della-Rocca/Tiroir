import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Pocket: ObservableObject {
    @Published private(set) var items: [URL] = []
    @Published var notice: String?
    private let folder = FileManager.default.temporaryDirectory.appending(path: "Tiroir-\(UUID())")
    private var temporary = Set<URL>()

    private let copyBoard: NSPasteboard

    init(copyBoard: NSPasteboard = .general) {
        self.copyBoard = copyBoard
    }

    func add(_ urls: [URL]) {
        var seen = Set(items)
        let additions = urls.filter { seen.insert($0).inserted }
        items.insert(contentsOf: additions, at: 0)
        notice = additions.isEmpty ? "Ces éléments sont déjà dans Poche." : nil
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        notice = nil
        // Une autre mini-app peut encore utiliser le fichier temporaire.
    }

    func clear() {
        items.removeAll()
        notice = nil
    }

    func copyItem(_ url: URL) -> Bool {
        let board = copyBoard
        if url.isFileURL { return copyFile(url, to: board) }
        board.clearContents()
        let success = board.setString(url.absoluteString, forType: .string)
        notice = success ? nil : "Impossible de copier le lien."
        return success
    }

    func copyFile(_ url: URL, to board: NSPasteboard = .general) -> Bool {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            notice = "Élément introuvable. Vérifiez son emplacement dans le Finder."
            return false
        }
        board.clearContents()
        guard board.writeObjects([url as NSURL]) else {
            notice = "Impossible de copier cet élément."
            return false
        }
        notice = nil
        return true
    }

    func detail(for url: URL) -> String {
        if temporary.contains(url) { return "Image temporaire" }
        return url.isFileURL ? url.deletingLastPathComponent().lastPathComponent : "Lien web"
    }

    func makeImage(_ data: Data) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: "Image \(temporary.count + 1).png")
        try data.write(to: file, options: .withoutOverwriting)
        temporary.insert(file)
        return file
    }

    func cleanUp() {
        guard !temporary.isEmpty else { return }
        for file in temporary { try? FileManager.default.removeItem(at: file) }
        temporary.removeAll()
        // Ne pas effacer de fichiers étrangers éventuellement ajoutés au dossier.
        _ = rmdir(folder.path)
    }
}

extension URL {
    var fileTool: Tool? {
        guard isFileURL, let type = UTType(filenameExtension: pathExtension) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        return type.conforms(to: .image) ? .images : nil
    }

    var pocketLabel: String {
        isFileURL ? lastPathComponent : absoluteString
    }
}

struct PocketView: View {
    @ObservedObject var pocket: Pocket
    let choose: () -> Void
    let send: ([URL], Tool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirming = false

    var body: some View {
        ToolStack {
            if pocket.items.isEmpty {
                FilePlaceholder(icon: "tray", title: "Déposer dans Poche",
                                detail: "Glissez un fichier ou un dossier ici ou sur l’icône de Tiroir.",
                                choose: choose)
            } else {
                ToolBarRow {
                    if confirming {
                        Text("Retirer tous les éléments ?")
                        Spacer()
                        Button("Annuler") { confirming = false }
                        Button("Vider", role: .destructive) {
                            pocket.clear()
                            confirming = false
                        }
                    } else {
                        let count = pocket.items.count
                        Text(count == 1 ? "1 élément" : "\(count) éléments")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Ajouter…", systemImage: "plus", action: choose)
                        Menu("Envoyer à") {
                            ForEach([Tool.images, .pdf], id: \.self) { tool in
                                let urls = pocket.items.filter { $0.fileTool == tool }
                                Button("\(tool.rawValue) (\(urls.count))") { send(urls, tool) }
                                    .disabled(urls.isEmpty)
                            }
                        }
                        .fixedSize()
                        .disabled(!pocket.items.contains { $0.fileTool != nil })
                        Button { confirming = true } label: {
                            Label("Vider Poche", systemImage: "trash").labelStyle(.iconOnly)
                        }
                        .help("Retirer tous les éléments sans supprimer les originaux")
                    }
                }
                List(pocket.items, id: \.self) { url in
                    row(url)
                }
                .toolList()
                Text("Cliquez pour copier ou glissez un élément vers une autre app.")
                    .toolHint()
            }
            if let notice = pocket.notice { FileMessage(notice) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: pocket.items)
        .onChange(of: pocket.items) { confirming = false }
    }

    private func row(_ url: URL) -> some View {
        PocketRow(pocket: pocket, url: url) {
            HStack(spacing: 9) {
                if url.fileTool == .images {
                    FileThumbnail(source: .image(url))
                } else if url.isFileURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 30, height: 30)
                } else {
                    Image(systemName: "link").font(.title2).frame(width: 30)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: url.pocketLabel).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: pocket.detail(for: url))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
        } actions: {
            if let tool = url.fileTool {
                Button { send([url], tool) } label: {
                    Label("Ouvrir dans \(tool.rawValue)", systemImage: tool.icon).labelStyle(.iconOnly)
                }
                .help("Ouvrir dans \(tool.rawValue)")
            }
            Button {
                if url.isFileURL {
                    if FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else { pocket.notice = "Ce fichier a été déplacé ou supprimé." }
                } else {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label(url.isFileURL ? "Afficher dans le Finder" : "Ouvrir le lien",
                      systemImage: url.isFileURL ? "magnifyingglass" : "arrow.up.right")
                    .labelStyle(.iconOnly)
            }
            .help(url.isFileURL ? "Afficher dans le Finder" : "Ouvrir le lien")
        } remove: {
            RemoveButton(label: "Retirer de Poche") { pocket.remove(url) }
        }
    }
}

struct PocketDragSource: NSViewRepresentable {
    let urls: [URL]
    var click: (() -> Void)? = nil
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.urls = urls
        view.click = click
    }

    final class DragView: NSView, NSDraggingSource {
        var urls: [URL] = []
        var click: (() -> Void)?
        private var start: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            guard start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            click?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard !urls.isEmpty, let origin = start,
                  hypot(event.locationInWindow.x - origin.x, event.locationInWindow.y - origin.y) >= 3 else { return }
            start = nil
            let point = convert(event.locationInWindow, from: nil)
            let items = urls.map { url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let icon = url.isFileURL ? NSWorkspace.shared.icon(forFile: url.path)
                    : NSImage(systemSymbolName: "link", accessibilityDescription: "Lien")
                item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                                      contents: icon)
                return item
            }
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.draggingFormation = .stack
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
            -> NSDragOperation { .copy }
    }
}

struct PocketRow<Content: View, Actions: View, Remove: View>: View {
    let pocket: Pocket
    let url: URL
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let remove: () -> Remove
    @State private var receipt: CopyFeedback<Bool>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: ToolLayout.gap) {
            content()
                .overlay { PocketDragSource(urls: [url], click: copy) }
                .help("Cliquez pour copier ou glissez vers une autre app.\n\(url.isFileURL ? url.path : url.absoluteString)")
            actions()
            Button(action: copy) {
                if receipt?.item == false {
                    Image(systemName: "exclamationmark.triangle").frame(width: 20)
                } else {
                    CopySymbol(copied: receipt?.item == true)
                }
            }
            .help(receipt?.item == false ? "Copie impossible. Vérifiez l’emplacement de l’élément." : "Copier \(url.pocketLabel)")
            .accessibilityLabel(receipt?.item == false ? "Copie impossible" : "Copier \(url.pocketLabel)")
            remove()
        }
        .buttonStyle(.borderless)
        .copyHighlight(receipt?.item == true ? receipt?.token : nil, reduceMotion: reduceMotion)
        .task(id: receipt) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            receipt = nil
        }
    }

    private func copy() {
        receipt = CopyFeedback(item: pocket.copyItem(url))
    }
}
