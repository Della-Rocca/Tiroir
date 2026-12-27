import Foundation

enum CopyRetention: Int, CaseIterable {
    case hour = 1, threeHours = 3, sixHours = 6, twelveHours = 12, day = 24, twoDays = 48, threeDays = 72

    var seconds: TimeInterval { TimeInterval(rawValue * 3600) }
    var title: String {
        switch self {
        case .hour: "1 heure"
        case .day: "1 jour"
        case .twoDays, .threeDays: "\(rawValue / 24) jours"
        default: "\(rawValue) heures"
        }
    }
}

// Un fichier par copie pour ne pas réécrire les images à chaque nouveau texte.
struct ClipboardStore {
    let directory: URL
    private let manager = FileManager.default

    private func url(for clip: Clip) -> URL {
        directory.appending(path: clip.id.uuidString).appendingPathExtension(clip.text == nil ? "png" : "txt")
    }

    func save(_ clip: Clip) throws {
        var folder = directory
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let file = url(for: clip)
        let data: Data
        switch clip.content {
        case .text(let text): data = Data(text.utf8)
        case .image(let image): data = image.png
        }
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600, .modificationDate: clip.copiedAt],
                                  ofItemAtPath: file.path)
    }

    func remove(_ clip: Clip) throws {
        do { try manager.removeItem(at: url(for: clip)) }
        catch CocoaError.fileNoSuchFile { }
    }

    func load(since cutoff: Date) throws -> [Clip] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let files: [URL]
        do {
            files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        } catch CocoaError.fileReadNoSuchFile { return [] }
        var entries: [(URL, UUID, Date, Int)] = []
        for url in files {
            guard ["txt", "png"].contains(url.pathExtension),
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let date = values.contentModificationDate, let size = values.fileSize else { continue }
            entries.append((url, id, date, size))
        }
        var remaining = Clip.byteLimit
        var clips: [Clip] = []
        for (url, id, date, size) in entries.sorted(by: { $0.2 > $1.2 }) {
            let isImage = url.pathExtension == "png"
            guard date > cutoff, clips.count < Clip.countLimit, size <= remaining,
                  size <= (isImage ? 16 * 1024 * 1024 : 65_536) else {
                try manager.removeItem(at: url)
                continue
            }
            let data = try Data(contentsOf: url)
            let content: Clip.Content
            if isImage, let image = ClipboardImage(data: data, storedPNG: true) {
                content = .image(image)
            } else if !isImage, let text = String(data: data, encoding: .utf8), ClipboardPrivacy.allows(text) {
                content = .text(text)
            } else {
                try manager.removeItem(at: url)
                continue
            }
            clips.append(Clip(id: id, content: content, copiedAt: date))
            remaining -= size
        }
        return clips
    }
}
