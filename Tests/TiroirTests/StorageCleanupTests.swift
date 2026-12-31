import Darwin
import Foundation
import Testing
@testable import Tiroir

struct StorageCleanupTests {
    @Test func installersRequireAnOldRegularFileAtTheRoot() throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Downloads")
        let installer = try fixture.file("Downloads/Archive.DMG")
        _ = try fixture.file("Downloads/Install.pkg")
        _ = try fixture.file("Downloads/Install.mpkg")
        _ = try fixture.file("Downloads/new.pkg", age: 29)
        _ = try fixture.file("Downloads/boundary.dmg", age: 30)
        _ = try fixture.file("Downloads/notes.log")
        _ = try fixture.file("Downloads/Nested/inside.dmg")
        _ = try fixture.directory("Downloads/Bundle.pkg")
        try fixture.link("Downloads/Link.dmg", to: installer)
        try fixture.link("Downloads/Broken.dmg", to: fixture.home.appendingPathComponent("missing"))

        let results = try fixture.scan(.installers, root: root)
        #expect(Set(results.map(\.name)) == ["Archive.DMG", "Install.pkg", "Install.mpkg"])
        let archived = try #require(results.first { $0.url == installer })
        #expect(archived.id == installer)
        let allocated = try installer.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize
        #expect(archived.bytes == Int64(try #require(allocated)))
    }

    @Test func logsStayInTheirTreeAndSkipPackagesAndLinks() throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Library/Logs")
        _ = try fixture.file("Library/Logs/old.log")
        _ = try fixture.file("Library/Logs/Diagnostics/report.ips")
        _ = try fixture.file("Library/Logs/Diagnostics/rotated.LOG.GZ")
        _ = try fixture.file("Library/Logs/Diagnostics/failure.crash")
        _ = try fixture.file("Library/Logs/Diagnostics/new.log", age: 10)
        _ = try fixture.file("Library/Logs/Diagnostics/report.json")
        _ = try fixture.file("Library/Logs/Diagnostics/report.txt.gz")
        _ = try fixture.file("Library/Logs/Tool.app/Contents/inside.log")
        _ = try fixture.file("Library/Logs/.private/hidden.log")
        let outside = try fixture.file("Library/Application Support/Tool/outside.log")
        try fixture.link("Library/Logs/direct.log", to: outside)
        try fixture.link("Library/Logs/Linked", to: outside.deletingLastPathComponent())

        let results = try fixture.scan(.logs, root: root)
        #expect(Set(results.map(\.name)) == ["old.log", "report.ips", "rotated.LOG.GZ", "failure.crash"])
    }

    @Test func absentRootIsEmptyAndInvalidRootThrows() throws {
        let fixture = try Fixture()
        let missing = fixture.home.appendingPathComponent("Library/Logs")
        #expect(try fixture.scan(.logs, root: missing).isEmpty)
        let file = try fixture.file("Downloads")
        #expect(throws: (any Error).self) { try fixture.scan(.installers, root: file) }

        let external = try fixture.directory("external/Logs")
        try fixture.link("Library", to: external.deletingLastPathComponent())
        #expect(throws: (any Error).self) { try fixture.scan(.logs, root: missing) }
        let linkedRoot = fixture.home.appendingPathComponent("LinkedLogs")
        try fixture.link("LinkedLogs", to: external)
        #expect(throws: (any Error).self) { try fixture.scan(.logs, root: linkedRoot) }
    }

    @Test(.enabled(if: geteuid() != 0))
    func unreadableRootThrows() throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Downloads")
        try fixture.files.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        defer { try? fixture.files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        #expect(throws: (any Error).self) { try fixture.scan(.installers, root: root) }
    }

    @Test func trashMovesOnlySelectedUnchangedFilesAndCountsFailures() throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Downloads")
        let selected = try fixture.file("Downloads/Selected.dmg")
        let unselected = try fixture.file("Downloads/Unselected.pkg")
        let replaced = try fixture.file("Downloads/Replaced.dmg")
        let updated = try fixture.file("Downloads/Updated.dmg")
        let newer = try fixture.file("Downloads/Newer.dmg")
        let missing = try fixture.file("Downloads/Missing.dmg")
        let denied = try fixture.file("Downloads/Denied.pkg")
        let preview = try fixture.scan(.installers, root: root)
        #expect(preview.count == 7)

        try fixture.files.moveItem(at: replaced, to: fixture.home.appendingPathComponent("Original"))
        _ = try fixture.file("Downloads/Replaced.dmg")
        try Data("Fichier modifié".utf8).write(to: updated)
        try fixture.files.setAttributes([.modificationDate: fixture.oldDate], ofItemAtPath: updated.path)
        try fixture.files.setAttributes([.modificationDate: fixture.now], ofItemAtPath: newer.path)
        try fixture.files.removeItem(at: missing)

        let trash = try fixture.directory("FakeTrash")
        var attempted: Set<URL> = []
        let result = StorageCleanup.trash(preview.filter { $0.url != unselected }, now: fixture.now) { url in
            attempted.insert(url)
            if url == denied { throw CocoaError(.fileWriteNoPermission) }
            try fixture.files.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        }

        #expect(result.movedCount == 1)
        #expect(result.failedCount == 5)
        #expect(attempted == [selected, denied])
        #expect(fixture.files.fileExists(atPath: trash.appendingPathComponent("Selected.dmg").path))
        #expect(!fixture.files.fileExists(atPath: selected.path))
        for url in [unselected, replaced, updated, newer, denied] {
            #expect(fixture.files.fileExists(atPath: url.path))
        }
    }

    @Test func trashRefusesSymlinkIntroducedInAnIntermediateDirectory() throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Library/Logs")
        let entry = try fixture.file("Library/Logs/App/Diagnostics/report.ips")
        let preview = try fixture.scan(.logs, root: root)
        #expect(preview.map(\.url) == [entry])

        let movedDirectory = fixture.home.appendingPathComponent("App")
        try fixture.files.moveItem(at: root.appendingPathComponent("App"), to: movedDirectory)
        try fixture.link("Library/Logs/App", to: movedDirectory)
        var attempted = false
        let result = StorageCleanup.trash(preview, now: fixture.now) { _ in attempted = true }
        #expect(result.movedCount == 0)
        #expect(result.failedCount == 1)
        #expect(!attempted)
    }

    @Test func trashRejectsAReplacedRootEvenIfThePreviewedFileIsTheSame() throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Downloads")
        let entry = try fixture.file("Downloads/Old.pkg")
        let preview = try fixture.scan(.installers, root: root)
        #expect(preview.map(\.url) == [entry])

        let original = fixture.home.appendingPathComponent("OriginalDownloads", isDirectory: true)
        try fixture.files.moveItem(at: root, to: original)
        try fixture.files.createDirectory(at: root, withIntermediateDirectories: false)
        try fixture.files.linkItem(at: original.appendingPathComponent(entry.lastPathComponent), to: entry)
        var attempted = false
        let result = StorageCleanup.trash(preview, now: fixture.now) { _ in attempted = true }
        #expect(result.movedCount == 0)
        #expect(result.failedCount == 1)
        #expect(!attempted)
    }

    @Test func cancelledScanThrows() async throws {
        let fixture = try Fixture()
        let root = try fixture.directory("Downloads")
        let scan = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StorageCleanup.candidates(for: .installers, root: root, home: fixture.home, now: fixture.now)
        }
        await #expect(throws: CancellationError.self) { try await scan.value }
    }
}

private final class Fixture: Sendable {
    var files: FileManager { .default }
    let home: URL
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var oldDate: Date { now.addingTimeInterval(-31 * 86_400) }

    init() throws {
        home = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
    }

    deinit { try? files.removeItem(at: home) }

    func directory(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path, isDirectory: true)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func file(_ path: String, age: TimeInterval = 31) throws -> URL {
        let url = home.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Fixture".utf8).write(to: url)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-age * 86_400)], ofItemAtPath: url.path)
        return url
    }

    func link(_ path: String, to destination: URL) throws {
        try files.createSymbolicLink(at: home.appendingPathComponent(path), withDestinationURL: destination)
    }

    func scan(_ kind: StorageCleanupKind, root: URL) throws -> [StorageCleanupCandidate] {
        try StorageCleanup.candidates(for: kind, root: root, home: home, now: now)
    }
}
