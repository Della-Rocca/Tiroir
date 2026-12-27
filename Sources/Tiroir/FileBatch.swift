import Foundation
import Combine

@MainActor
final class FileBatch<Item: Hashable>: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var progress: String?
    @Published private(set) var outputs: [URL] = []
    @Published private(set) var outputSize: String?
    @Published var message: String?
    private(set) var jobID: UUID?

    func resetResult() {
        outputs = []
        outputSize = nil
        message = nil
    }

    func append(_ additions: [Item]) {
        resetResult()
        var seen = Set(items)
        let newItems = additions.filter { seen.insert($0).inserted }
        if newItems.isEmpty && !additions.isEmpty { message = "Ces éléments sont déjà dans la liste." }
        items.append(contentsOf: newItems)
    }

    func remove(_ item: Item) {
        resetResult()
        items.removeAll { $0 == item }
    }

    func clear() {
        resetResult()
        items.removeAll()
    }

    func move(_ index: Int, by offset: Int) {
        guard items.indices.contains(index), items.indices.contains(index + offset) else { return }
        resetResult()
        let item = items.remove(at: index)
        items.insert(item, at: index + offset)
    }

    func run(_ label: String, work: @escaping @MainActor () async throws -> Void) {
        guard progress == nil else { return }
        resetResult()
        jobID = UUID()
        progress = label
        Task {
            defer {
                jobID = nil
                progress = nil
            }
            do { try await work() }
            catch { message = error.localizedDescription }
        }
    }

    func update(_ text: String) { progress = text }

    func finish(_ files: [URL], errors: [String] = []) async {
        if !files.isEmpty {
            outputSize = await Task.detached {
                var total: Int64 = 0
                for file in files {
                    guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                        return nil as String?
                    }
                    total += Int64(size)
                }
                return total.formatted(.byteCount(style: .file).locale(Locale(identifier: "fr_FR")))
            }.value
        }
        outputs = files
        if let first = errors.first {
            message = errors.count == 1 ? first : "\(errors.count) erreurs. \(first)"
        }
    }
}

struct ImageSettings: Equatable, Sendable {
    var format = ImageFormat.webp
    var resize = false
    var dimension = "1920"
    var quality = 0.85
    var strip = true

    var limit: Int? { resize ? Int(dimension) : nil }
    var valid: Bool { !resize || (1...100_000).contains(limit ?? 0) }
}

extension FileBatch where Item == URL {
    func addImages(_ urls: [URL]) {
        guard progress == nil else { return }
        let valid = urls.filter { $0.fileTool == .images }
        append(valid)
        if valid.count < urls.count { message = "Seuls les fichiers image sont acceptés." }
    }

    func convert(to directory: URL, settings: ImageSettings) {
        guard !items.isEmpty, settings.valid else { return }
        let files = items
        run("Conversion…") { [self] in
            var results: [URL] = []
            var errors: [String] = []
            for (index, file) in files.enumerated() {
                update("Conversion de l’image \(index + 1) sur \(files.count)…")
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try autoreleasepool {
                            try ImageEngine.convert(file, to: directory, format: settings.format,
                                                    maxDimension: settings.limit, quality: settings.quality,
                                                    stripMetadata: settings.strip)
                        }
                    }.value
                    results.append(result)
                } catch { errors.append(error.localizedDescription) }
            }
            await finish(results, errors: errors)
        }
    }
}

extension FileBatch where Item == PDFPageRef {
    func addPDFs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        run("Lecture des PDF…") { [self] in
            let (pages, errors) = await Task.detached(priority: .userInitiated) {
                var pages: [PDFPageRef] = []
                var errors: [String] = []
                for url in urls {
                    do { pages += try autoreleasepool { try PDFEngine.pages(in: url) } }
                    catch { errors.append(error.localizedDescription) }
                }
                return (pages, errors)
            }.value
            append(pages)
            if let error = errors.first { message = error }
        }
    }

    func export(to directory: URL, operation: PDFOperation) {
        guard !items.isEmpty else { return }
        let pages = items
        run("Export des pages…") { [self] in
            let files = try await Task.detached(priority: .userInitiated) {
                try autoreleasepool { try PDFEngine.export(pages, operation: operation, to: directory) }
            }.value
            await finish(files)
        }
    }
}
