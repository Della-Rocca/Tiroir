import Darwin
import Foundation
import Testing
@testable import Tiroir

struct StorageScanTests {
    @Test func aggregatesAllocatedBytesAndKeepsEmptyFoldersNavigable() throws {
        try withDirectory { root in
            let folder = try makeDirectory("Documents de test", in: root)
            let nested = try makeDirectory("Sous-dossier", in: folder)
            let empty = try makeDirectory("Vide", in: root)
            let hidden = folder.appendingPathComponent(".données")
            try Data(repeating: 65, count: 32_768).write(to: hidden)
            let sparse = root.appendingPathComponent("Disque")
            try Data([66]).write(to: sparse)
            let handle = try FileHandle(forWritingTo: sparse)
            try handle.truncate(atOffset: 32 * 1024 * 1024)
            try handle.close()

            let breakdown = try StorageScan.scan(root)
            let folderEntry = try #require(breakdown.entries.first { $0.url.lastPathComponent == folder.lastPathComponent })
            let sparseEntry = try #require(breakdown.entries.first { $0.url.lastPathComponent == sparse.lastPathComponent })
            let emptyEntry = try #require(breakdown.entries.first { $0.url.lastPathComponent == empty.lastPathComponent })
            let contents = try StorageScan.scan(folderEntry.url)
            let folderBytes = try allocatedBytes(folder)
            let nestedBytes = try allocatedBytes(nested)
            let hiddenBytes = try allocatedBytes(hidden)
            let emptyBytes = try allocatedBytes(empty)
            let sparseBytes = try allocatedBytes(sparse)

            #expect(breakdown.entries.count == 3)
            #expect(breakdown.unreadableCount == 0)
            #expect(breakdown.entries.map(\.bytes) == breakdown.entries.map(\.bytes).sorted(by: >))
            #expect(folderEntry.isDirectory)
            #expect(folderEntry.bytes == folderBytes + nestedBytes + hiddenBytes)
            #expect(contents.bytes == nestedBytes + hiddenBytes)
            #expect(contents.entries.contains { $0.url.lastPathComponent == hidden.lastPathComponent })
            #expect(emptyEntry.isDirectory)
            #expect(emptyEntry.bytes == emptyBytes)
            #expect(try StorageScan.scan(emptyEntry.url).entries.isEmpty)
            #expect(sparseEntry.bytes == sparseBytes)
            #expect(sparseEntry.bytes < 32 * 1024 * 1024)
            #expect(breakdown.bytes == folderBytes + nestedBytes + hiddenBytes + emptyBytes + sparseBytes)
        }
    }

    @Test func skipsSymlinksAndCountsHardLinksOncePerScan() throws {
        try withDirectory { root in
            let first = try makeDirectory("Premier", in: root)
            let second = try makeDirectory("Second", in: root)
            let file = first.appendingPathComponent("Source")
            let hardLink = second.appendingPathComponent("Lien physique")
            let symlink = root.appendingPathComponent("Boucle", isDirectory: true)
            try Data(repeating: 88, count: 16_384).write(to: file)
            try FileManager.default.linkItem(at: file, to: hardLink)
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: root)

            let breakdown = try StorageScan.scan(root)
            let firstBytes = try allocatedBytes(first)
            let secondBytes = try allocatedBytes(second)
            let fileBytes = try allocatedBytes(file)

            #expect(breakdown.entries.count == 2)
            #expect(breakdown.unreadableCount == 0)
            #expect(breakdown.bytes == firstBytes + secondBytes + fileBytes)
            #expect(try StorageScan.scan(first).bytes == fileBytes)
            #expect(try StorageScan.scan(second).bytes == fileBytes)
            #expect(throws: POSIXError.self) { try StorageScan.scan(symlink) }
        }
    }

    @Test func reportsAnUnreadableChildAlongsideReadableEntries() throws {
        guard geteuid() != 0 else { return }
        try withDirectory { root in
            let inaccessible = try makeDirectory("Privé", in: root)
            let readable = root.appendingPathComponent("Public")
            try Data([65]).write(to: readable)
            guard Darwin.chmod(inaccessible.path, 0) == 0 else { throw POSIXError(.EACCES) }
            defer { Darwin.chmod(inaccessible.path, 0o700) }

            let breakdown = try StorageScan.scan(root)
            #expect(breakdown.unreadableCount == 1)
            #expect(breakdown.entries.count == 2)
            #expect(throws: POSIXError.self) { try StorageScan.scan(inaccessible) }
        }
    }

    @Test func checksCancellationInTheScanningTask() async {
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StorageScan.scan(FileManager.default.temporaryDirectory)
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
    }

    private func withDirectory(_ test: (URL) throws -> Void) throws {
        let root = try makeDirectory(UUID().uuidString, in: FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try test(root)
    }

    private func makeDirectory(_ name: String, in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func allocatedBytes(_ url: URL) throws -> Int64 {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return metadata.st_blocks * 512
    }
}
