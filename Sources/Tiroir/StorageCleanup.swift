import Darwin
import Foundation

enum StorageCleanupKind: String, CaseIterable, Identifiable, Sendable {
    case installers, logs

    var id: Self { self }

    var title: String {
        switch self {
        case .installers: "Installateurs"
        case .logs: "Journaux et rapports"
        }
    }

    var detail: String {
        switch self {
        case .installers: "DMG et paquets à la racine de Téléchargements, modifiés il y a plus de 30 jours."
        case .logs: "Fichiers dans ~/Library/Logs, modifiés il y a plus de 30 jours."
        }
    }

    var icon: String {
        switch self {
        case .installers: "shippingbox"
        case .logs: "doc.text"
        }
    }

    fileprivate func matches(_ name: String) -> Bool {
        let name = name.lowercased()
        switch self {
        case .installers:
            return [".dmg", ".pkg", ".mpkg"].contains { name.hasSuffix($0) }
        case .logs:
            let basename = name.hasSuffix(".gz") ? String(name.dropLast(3)) : name
            return [".log", ".ips", ".crash", ".diag", ".hang", ".spin", ".panic", ".spindump"]
                .contains { basename.hasSuffix($0) }
        }
    }
}

struct StorageCleanupCandidate: Identifiable, Sendable {
    let url: URL
    let name: String
    let bytes: Int64
    var id: URL { url }

    fileprivate let kind: StorageCleanupKind
    fileprivate let home: URL
    fileprivate let root: URL
    fileprivate let rootIdentity: CleanupIdentity
    fileprivate let snapshot: CleanupFileSnapshot
}

struct StorageCleanupResult: Sendable {
    let movedCount: Int
    let failedCount: Int
}

enum StorageCleanup {
    private static let minimumAge: TimeInterval = 30 * 24 * 60 * 60

    static func candidates(for kind: StorageCleanupKind) throws -> [StorageCleanupCandidate] {
        try Task.checkCancellation()
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let root: URL
        switch kind {
        case .installers:
            guard let downloads = files.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                return []
            }
            root = downloads
        case .logs:
            root = home.appendingPathComponent("Library/Logs", isDirectory: true)
        }

        let volume = try home.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey])
        guard volume.volumeIsLocal == true, volume.volumeIsInternal == true else {
            throw pathError(ENODEV, at: home)
        }
        return try candidates(for: kind, root: root, home: home, now: .now)
    }

    static func trash(_ candidates: [StorageCleanupCandidate]) -> StorageCleanupResult {
        trash(candidates, now: .now) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    static func candidates(
        for kind: StorageCleanupKind, root: URL, home: URL, now: Date
    ) throws -> [StorageCleanupCandidate] {
        try Task.checkCancellation()
        guard let rootStatus = try rootStatus(at: root, home: home) else { return [] }
        let rootIdentity = CleanupIdentity(rootStatus)
        let cutoff = now.addingTimeInterval(-minimumAge)
        let files = FileManager.default
        var results: [StorageCleanupCandidate] = []
        var directories = [root]
        while let directory = directories.popLast() {
            try Task.checkCancellation()
            let isRoot = directory == root
            if !isRoot {
                guard (try? logDirectory(at: directory, root: root, device: rootIdentity.device)) == true else {
                    continue
                }
            }

            let children: [URL]
            do {
                children = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles])
            } catch {
                if isRoot { throw error }
                continue
            }
            for url in children {
                try Task.checkCancellation()
                guard let status = try? status(at: url), status.st_dev == rootIdentity.device else { continue }
                if kind == .logs, fileType(status) == S_IFDIR {
                    directories.append(url)
                    continue
                }
                guard fileType(status) == S_IFREG, kind.matches(url.lastPathComponent) else { continue }
                let snapshot = CleanupFileSnapshot(status)
                guard snapshot.modifiedDate < cutoff else { continue }
                results.append(StorageCleanupCandidate(
                    url: url, name: url.lastPathComponent, bytes: snapshot.allocatedBytes,
                    kind: kind, home: home, root: root, rootIdentity: rootIdentity, snapshot: snapshot
                ))
            }
        }
        try Task.checkCancellation()
        let sorted = results.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.url.path < $1.url.path
        }
        try Task.checkCancellation()
        return sorted
    }

    static func trash(
        _ candidates: [StorageCleanupCandidate], now: Date, move: (URL) throws -> Void
    ) -> StorageCleanupResult {
        let cutoff = now.addingTimeInterval(-minimumAge)
        var movedCount = 0
        for candidate in candidates {
            do {
                guard try canMove(candidate, before: cutoff) else { continue }
                try move(candidate.url)
                movedCount += 1
            } catch {
                continue
            }
        }
        return StorageCleanupResult(movedCount: movedCount, failedCount: candidates.count - movedCount)
    }

    private static func canMove(_ candidate: StorageCleanupCandidate, before cutoff: Date) throws -> Bool {
        guard let rootStatus = try rootStatus(at: candidate.root, home: candidate.home),
              CleanupIdentity(rootStatus) == candidate.rootIdentity,
              candidate.kind.matches(candidate.url.lastPathComponent) else { return false }
        let parent = candidate.url.deletingLastPathComponent()
        if parent.path != candidate.root.path {
            guard candidate.kind == .logs,
                  try logDirectory(at: parent, root: candidate.root, device: rootStatus.st_dev) else { return false }
        }
        guard let status = try status(at: candidate.url), fileType(status) == S_IFREG else { return false }
        let snapshot = CleanupFileSnapshot(status)
        return snapshot == candidate.snapshot && snapshot.modifiedDate < cutoff
    }

    private static func rootStatus(at root: URL, home: URL) throws -> stat? {
        guard let components = relativeComponents(of: root, in: home), !components.isEmpty else {
            throw pathError(EINVAL, at: root)
        }
        var ancestor = URL(fileURLWithPath: "/", isDirectory: true)
        var homeStatus: stat?
        for component in home.pathComponents.dropFirst() {
            ancestor.appendPathComponent(component, isDirectory: true)
            guard let status = try status(at: ancestor) else { return nil }
            guard fileType(status) == S_IFDIR else { throw pathError(ENOTDIR, at: ancestor) }
            homeStatus = status
        }
        guard let homeStatus else { throw pathError(EINVAL, at: home) }

        var rootStatus = homeStatus
        for component in components {
            ancestor.appendPathComponent(component, isDirectory: true)
            guard let status = try status(at: ancestor) else { return nil }
            guard fileType(status) == S_IFDIR else { throw pathError(ENOTDIR, at: ancestor) }
            guard status.st_dev == homeStatus.st_dev else { throw pathError(EXDEV, at: ancestor) }
            rootStatus = status
        }
        return rootStatus
    }

    private static func logDirectory(at directory: URL, root: URL, device: dev_t) throws -> Bool {
        guard let components = relativeComponents(of: directory, in: root) else { return false }
        var ancestor = root
        for component in components {
            guard !component.hasPrefix(".") else { return false }
            ancestor.appendPathComponent(component, isDirectory: true)
            guard let status = try status(at: ancestor), fileType(status) == S_IFDIR, status.st_dev == device else {
                return false
            }
            // Use a fresh URL so the package flag cannot come from an earlier directory listing.
            let flags = try ancestor.resourceValues(forKeys: [.isPackageKey])
            guard flags.isPackage == false else { return false }
        }
        return true
    }

    private static func relativeComponents(of url: URL, in directory: URL) -> [String]? {
        let base = directory.pathComponents
        let path = url.pathComponents
        guard url.isFileURL, directory.isFileURL, base.first == "/", path.starts(with: base),
              !path.contains("."), !path.contains("..") else { return nil }
        return Array(path.dropFirst(base.count))
    }

    private static func status(at url: URL) throws -> stat? {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw pathError(EINVAL, at: url) }
            var value = stat()
            guard lstat(path, &value) == 0 else {
                let code = errno
                if code == ENOENT { return nil }
                throw pathError(code, at: url)
            }
            return value
        }
    }

    private static func fileType(_ status: stat) -> mode_t {
        status.st_mode & S_IFMT
    }

    private static func pathError(_ code: Int32, at url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}

fileprivate struct CleanupIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanoseconds: Int

    init(_ status: stat) {
        device = status.st_dev
        inode = status.st_ino
        birthSeconds = status.st_birthtimespec.tv_sec
        birthNanoseconds = status.st_birthtimespec.tv_nsec
    }
}

fileprivate struct CleanupFileSnapshot: Equatable, Sendable {
    let identity: CleanupIdentity
    let size: Int64
    let blocks: Int64
    let mode: mode_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ status: stat) {
        identity = CleanupIdentity(status)
        size = status.st_size
        blocks = status.st_blocks
        mode = status.st_mode
        modifiedSeconds = status.st_mtimespec.tv_sec
        modifiedNanoseconds = status.st_mtimespec.tv_nsec
        changedSeconds = status.st_ctimespec.tv_sec
        changedNanoseconds = status.st_ctimespec.tv_nsec
    }

    var modifiedDate: Date {
        Date(timeIntervalSince1970: Double(modifiedSeconds) + Double(modifiedNanoseconds) / 1_000_000_000)
    }

    var allocatedBytes: Int64 {
        // Darwin reports st_blocks in 512-byte units, including zero for an unallocated file.
        guard blocks >= 0, blocks <= Int64.max / 512 else { return max(0, size) }
        return blocks * 512
    }
}
