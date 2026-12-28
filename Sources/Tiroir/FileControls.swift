import SwiftUI

struct FilePlaceholder: View {
    let icon: String
    let title: String
    let detail: String
    let choose: () -> Void

    var body: some View {
        ToolPlaceholder(icon: icon, title: title, detail: detail) {
            Button("Choisir des fichiers…", action: choose)
        }
    }
}

struct RemoveButton: View {
    let label: String
    var width: CGFloat = 20
    var height: CGFloat = 24
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: "xmark")
                .labelStyle(.iconOnly)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
    }
}

struct FileMessage: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading).help(text)
    }
}

struct BatchToolbar: View {
    let label: String
    let choose: () -> Void
    let clear: () -> Void

    var body: some View {
        ToolBarRow {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Button("Ajouter…", systemImage: "plus", action: choose)
                .controlSize(.regular)
            Button("Retirer tout", systemImage: "trash", action: clear)
                .labelStyle(.iconOnly)
                .controlSize(.regular)
                .help("Retirer tous les fichiers de la liste")
        }
    }
}

struct FileThumbnail: View {
    let source: ThumbnailSource
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
            } else {
                Image(systemName: "doc").foregroundStyle(.secondary)
            }
        }
        .frame(width: 36, height: 36)
        .task(id: source) {
            image = nil
            let thumbnail = await Thumbnails.shared.read(source)
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

enum ThumbnailSource: Hashable, Sendable {
    case image(URL)
    case pdf(PDFPageRef)

    // Les lignes affichent 36 points, y compris sur les écrans Retina.
    func render() -> CGImage? {
        switch self {
        case .image(let url): ImageEngine.thumbnail(for: url, maxPixels: 72)
        case .pdf(let page): PDFEngine.thumbnail(for: page, maxPixels: 72)
        }
    }

    fileprivate var cacheKey: NSString? {
        let url: URL
        let page: Int
        switch self {
        case .image(let file): (url, page) = (file, -1)
        case .pdf(let ref): (url, page) = (ref.url, ref.index)
        }
        // Un même chemin peut désigner une nouvelle version du fichier.
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let time = info.st_mtimespec
        return "\(page):\(info.st_ino):\(info.st_size):\(time.tv_sec):\(time.tv_nsec):\(url.path)" as NSString
    }
}

// Décoder les lignes visibles en série, hors du thread principal.
actor Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, CGImage>()

    init() {
        cache.totalCostLimit = 2 * 1024 * 1024
        cache.countLimit = 96
    }

    func read(_ source: ThumbnailSource) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = source.cacheKey
        if let key, let image = cache.object(forKey: key) { return image }
        guard !Task.isCancelled, let image = autoreleasepool(invoking: source.render) else { return nil }
        if let key {
            cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        }
        return image
    }
}

struct BatchFooter<Item: Hashable>: View {
    @ObservedObject var batch: FileBatch<Item>
    @ObservedObject var caffeine: Caffeine
    let toPocket: ([URL]) -> Void
    let export: () -> Void
    var valid = true
    var exportLabel = "Exporter…"

    var body: some View {
        VStack(spacing: 5) {
            if let message = batch.message { FileMessage(message) }
            if let size = batch.exportSize, let input = size.input, let change = size.change {
                let before = ExportSize.label(for: input)
                let after = ExportSize.label(for: size.output)
                HStack(spacing: 8) {
                    Text("\(before) → \(after)")
                        .monospacedDigit()
                        .accessibilityLabel("Avant \(before), après \(after)")
                    Spacer(minLength: 0)
                    Text(change)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if let progress = batch.progress {
                    ProgressView().progressViewStyle(.circular)
                    Text(progress).font(.callout)
                    Spacer()
                    if let id = batch.jobID, !caffeine.active {
                        Button("Caféine", systemImage: "cup.and.saucer") {
                            caffeine.start(.export { [weak batch] in batch?.jobID == id }, keepDisplayAwake: false)
                        }
                        .help("Garder le Mac éveillé jusqu’à la fin du traitement")
                    }
                } else {
                    if !batch.outputs.isEmpty {
                        let count = batch.outputs.count
                        VStack(alignment: .leading, spacing: 1) {
                            Text(count == 1 ? "1 fichier créé" : "\(count) fichiers créés")
                                .font(.callout)
                            if let size = batch.exportSize, size.input == nil {
                                Text(ExportSize.label(for: size.output)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button("Afficher") { NSWorkspace.shared.activateFileViewerSelecting(batch.outputs) }
                            .help("Afficher dans le Finder")
                        Button("Poche") { toPocket(batch.outputs) }
                            .help("Ajouter les fichiers créés à Poche")
                    }
                    Spacer(minLength: 0)
                    Button(exportLabel, action: export)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(!valid || batch.items.isEmpty)
                }
            }
            .controlSize(.small)
        }
    }
}
