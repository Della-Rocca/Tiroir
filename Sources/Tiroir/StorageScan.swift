import Darwin
import Foundation

struct StorageBreakdown: Sendable {
    let entries: [StorageEntry]
    let unreadableCount: Int

    var bytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }
}

struct StorageEntry: Identifiable, Sendable {
    let url: URL
    let name: String
    let bytes: Int64
    let isDirectory: Bool

    var id: URL { url }
}

enum StorageScan {
    static var root: URL {
        let data = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: data.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return data
        }
        return URL(fileURLWithPath: "/", isDirectory: true)
    }

    static func scan(_ directory: URL) throws -> StorageBreakdown {
        try Task.checkCancellation()
        guard directory.isFileURL else { throw POSIXError(.EINVAL) }
        let descriptor = try directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            let descriptor = open(path, directoryFlags)
            guard descriptor >= 0 else { throw posixError() }
            return descriptor
        }

        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            let error = posixError()
            close(descriptor)
            throw error
        }
        guard let stream = fdopendir(descriptor) else {
            let error = posixError()
            close(descriptor)
            throw error
        }
        defer { closedir(stream) }

        let scan = Walker(device: status.st_dev)
        var entries: [StorageEntry] = []
        try scan.read(stream) { parent, name, status in
            let isDirectory = (status.st_mode & S_IFMT) == S_IFDIR
            let bytes = try scan.allocatedBytes(parent: parent, name: name, status: status)
            let filename = String(cString: name)
            let url = directory.appendingPathComponent(filename, isDirectory: isDirectory)
            let displayName = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
            entries.append(StorageEntry(url: url, name: displayName ?? filename, bytes: bytes, isDirectory: isDirectory))
        }
        entries.sort { left, right in
            if left.bytes != right.bytes { return left.bytes > right.bytes }
            let comparison = left.name.localizedStandardCompare(right.name)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return left.url.lastPathComponent < right.url.lastPathComponent
        }
        try Task.checkCancellation()
        return StorageBreakdown(entries: entries, unreadableCount: scan.unreadableCount)
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private final class Walker {
        let device: dev_t
        var unreadableCount = 0
        // The device is fixed for the entire walk, so the inode identifies a hard link.
        private var hardLinks: Set<ino_t> = []

        init(device: dev_t) {
            self.device = device
        }

        func read(
            _ stream: UnsafeMutablePointer<DIR>,
            visit: (Int32, UnsafePointer<CChar>, stat) throws -> Void
        ) throws {
            let parent = dirfd(stream)
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { unreadableCount += 1 }
                    return
                }
                let nameCapacity = Int(entry.pointee.d_namlen) + 1
                try withUnsafePointer(to: &entry.pointee.d_name) { buffer in
                    try buffer.withMemoryRebound(to: CChar.self, capacity: nameCapacity) { name in
                        if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { return }
                        var status = stat()
                        guard fstatat(parent, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                            unreadableCount += 1
                            return
                        }
                        let type = status.st_mode & S_IFMT
                        guard status.st_dev == device, type == S_IFDIR || type == S_IFREG else { return }
                        try visit(parent, name, status)
                    }
                }
            }
        }

        func allocatedBytes(parent: Int32, name: UnsafePointer<CChar>, status: stat) throws -> Int64 {
            // POSIX reports st_blocks in 512-byte units, including for sparse files.
            let ownBytes = status.st_blocks * 512
            if (status.st_mode & S_IFMT) == S_IFREG {
                if status.st_nlink > 1, !hardLinks.insert(status.st_ino).inserted { return 0 }
                return ownBytes
            }

            let descriptor = openat(parent, name, StorageScan.directoryFlags)
            guard descriptor >= 0 else {
                unreadableCount += 1
                return ownBytes
            }
            var openedStatus = stat()
            // Recheck identity after opening in case the entry changed or became a mount point.
            guard fstat(descriptor, &openedStatus) == 0,
                  openedStatus.st_dev == device, openedStatus.st_ino == status.st_ino,
                  let stream = fdopendir(descriptor) else {
                close(descriptor)
                unreadableCount += 1
                return ownBytes
            }
            defer { closedir(stream) }

            var bytes = ownBytes
            try read(stream) { parent, name, status in
                bytes += try allocatedBytes(parent: parent, name: name, status: status)
            }
            return bytes
        }
    }
}
