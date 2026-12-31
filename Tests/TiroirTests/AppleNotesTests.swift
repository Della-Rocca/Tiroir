import AppKit
import Foundation
import Testing
@testable import Tiroir

@MainActor
struct AppleNotesTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func automaticSyncNeverLaunchesClosedNotes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "TiroirTests.Notes.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "notes.appleNotesSync")
        let client = TestAppleNotesClient()
        await client.setRunning(false)
        let book = Notebook(directory: directory, appleNotesClient: client, appleNotesDefaults: defaults)
        book.appleNotes.synchronize()
        try await waitForSync { book.appleNotes.status == .waitingForNotes }
        book.edit("Texte local", on: 0)
        book.leaveNotes()
        #expect(try String(contentsOf: book.pages[0].file, encoding: .utf8) == "Texte local")
        await book.appleNotes.synchronizeNow(allowLaunch: false)
        #expect(book.appleNotes.status == .waitingForNotes)
        #expect(book.appleNotes.enabled)
        #expect(await client.snapshotCount == 0)
        await client.setRunning(true)
        book.appleNotes.notesDidLaunch()
        try await waitForSync { book.appleNotes.status == .completed }
        #expect(await client.creationCount == 1)
        #expect(await client.note(id: "new-1")?.plaintext == "Texte local")
    }

    @Test func disabledNotebookUsesOnlyLocalFiles() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        let book = Notebook(directory: directory, appleNotesClient: client)
        book.edit("Sur ce Mac", on: 0)
        book.leaveNotes()
        #expect(!book.pages[0].pending)
        #expect(try String(contentsOf: book.pages[0].file, encoding: .utf8) == "Sur ce Mac")
        await book.appleNotes.synchronizeNow()
        #expect(await client.snapshotCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
    }

    @Test func leavingNotesSavesAndRefreshesEvenWhenThereIsNoLocalEdit() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        let book = await openBook(client)
        let local = try #require(book.pages.first).id
        book.edit("Relevé de terrain", on: local)
        book.leaveNotes()
        #expect(!book.pages[0].pending)
        #expect(try String(contentsOf: book.pages[0].file, encoding: .utf8) == "Relevé de terrain")
        try await waitForSync { await client.note(id: "new-1") != nil && book.appleNotes.status == .completed }

        await client.setNote(id: "from-iphone", text: "Relevé iPhone")
        book.leaveNotes()
        book.leaveNotes()
        try await waitForSync { book.pages.contains { $0.text == "Relevé iPhone" } && book.appleNotes.status == .completed }

        #expect(Set(book.pages.map(\.text)) == ["Relevé de terrain", "Relevé iPhone"])
        #expect(book.pages.count == 2)
        #expect(await client.creationCount == 1)
    }

    private func waitForSync(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await !condition() {
            try #require(ContinuousClock.now < deadline, "La synchronisation doit se terminer.")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func syncImportsAndUpdatesOneCopyOfALocalNoteAcrossRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        await client.setNote(id: "existing", text: "Note iCloud")
        let book = await openBook(client)
        let local = try book.create()
        book.edit("Église < 2 h & cour", on: local)
        #expect(book.flush())
        await book.appleNotes.synchronizeNow()
        #expect(book.appleNotes.status == .completed)
        #expect(Set(book.pages.map(\.text)) == ["Église < 2 h & cour", "Note iCloud"])
        #expect(await client.creationCount == 1)

        let reopened = await openBook(client)
        #expect(reopened.pages.count == 2)
        reopened.edit("Église\nCour", on: local)
        #expect(reopened.flush())
        await reopened.appleNotes.synchronizeNow()
        #expect(await client.snapshotCount >= 3)
        #expect(await client.creationCount == 1)
        #expect(await client.updatedIDs == ["new-1"])
        #expect(await client.note(id: "existing")?.plaintext == "Note iCloud")
        #expect(await client.note(id: "new-1")?.plaintext == "Église\nCour")
    }

    @Test func keepsExistingNoteWithAttachmentsAndBothConcurrentVersions() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        await client.setNote(id: "original", text: "Original", hasAttachments: true)
        let book = await openBook(client)
        let local = try #require(book.pages.first).id
        book.edit("Version Tiroir", on: local)
        #expect(book.flush())
        await client.setNote(id: "original", text: "Version Notes avec une image", hasAttachments: true)
        await book.appleNotes.synchronizeNow()
        #expect(book.appleNotes.status == .conflict)
        #expect(Set(book.pages.map(\.text)) == ["Version Tiroir", "Version Notes avec une image"])
        #expect(await client.updatedIDs.isEmpty)
        #expect(await client.note(id: "original")?.hasAttachments == true)
        #expect(await client.note(id: "new-1")?.plaintext == "Version Tiroir")
    }

    @Test func importsEditsFromAnotherDeviceAndKeepsTrashedRemoteNote() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        await client.setNote(id: "original", text: "Avant")
        let book = await openBook(client)
        let pageID = try #require(book.pages.first).id
        await client.setNote(id: "original", text: "Modification iPhone")
        await book.appleNotes.synchronizeNow()
        #expect(book.pages.first?.id == pageID)
        #expect(book.pages.first?.text == "Modification iPhone")
        book.appleNotes.setEnabled(false)
        try book.trash(pageID, moveToTrash: { try FileManager.default.removeItem(at: $0) })
        let reopened = await openBook(client)
        #expect(reopened.pages.map(\.text) == [""])
        #expect(await client.note(id: "original")?.plaintext == "Modification iPhone")
    }

    @Test func movedNoteOrFolderCannotBeRecreatedOrOverwritten() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        let book = await openBook(client)
        let pageID = try #require(book.pages.first).id
        book.edit("Premier relevé", on: pageID)
        #expect(book.flush())
        await book.appleNotes.synchronizeNow()
        await client.removeNote(id: "new-1")
        book.edit("Relevé de ce Mac", on: pageID)
        #expect(book.flush())
        await book.appleNotes.synchronizeNow()
        #expect(book.appleNotes.status == .linkedNoteMissing)
        #expect(await client.creationCount == 1)
        #expect(await client.updatedIDs.isEmpty)
        #expect(book.pages.first?.text == "Relevé de ce Mac")
        await client.setFolder(id: "elsewhere")
        await book.appleNotes.synchronizeNow()
        #expect(book.appleNotes.status == .failed(AppleNotesError.folderChanged.localizedDescription))
        #expect(await client.creationCount == 1)
    }

    @Test func recoversANoteCreatedBeforeAnAppleEventFailure() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        let book = await openBook(client)
        book.edit("Note à reprendre", on: 0)
        #expect(book.flush())
        await client.loseNextCreationReply()
        await book.appleNotes.synchronizeNow()
        #expect(book.appleNotes.status == .failed(AppleNotesError.unavailable.localizedDescription))
        await book.appleNotes.synchronizeNow()
        #expect(book.appleNotes.status == .completed)
        #expect(book.pages.map(\.text) == ["Note à reprendre"])
        #expect(await client.creationCount == 1)
    }

    @Test func formattingOnlyChangeUpdatesLinkedNoteOnce() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = TestAppleNotesClient()
        let book = await openBook(client)
        let id = book.pages[0].id
        book.edit("Titre", on: id)
        #expect(book.flush())
        await book.appleNotes.synchronizeNow()
        let rich = NSAttributedString(string: "Titre", attributes: [.font: NoteFormat.title])
        book.edit("Titre", on: id, rich: rich)
        #expect(book.flush())
        await book.appleNotes.synchronizeNow()
        #expect(await client.note(id: "new-1")?.body == "<div><h1><b>Titre</b></h1></div>")
        let reopened = await openBook(client)
        #expect(reopened.pages.count == 1)
        #expect(await client.updatedIDs == ["new-1"])
        #expect(await client.creationCount == 1)
    }

    private func openBook(_ client: TestAppleNotesClient) async -> Notebook {
        let book = Notebook(directory: directory, appleNotesClient: client)
        book.appleNotes.setEnabled(true)
        await book.appleNotes.synchronizeNow()
        return book
    }
}

private actor TestAppleNotesClient: AppleNotesClient {
    func open(id: String) async throws {}
    func openFolder(id: String) async throws {}
    private var running = true
    func setRunning(_ value: Bool) { running = value }
    private var folderID = "folder"
    private var notes: [String: AppleNotesRemoteNote] = [:]
    private var failAfterNextCreation = false
    private(set) var snapshotCount = 0
    private(set) var creationCount = 0
    private(set) var updatedIDs: [String] = []

    func note(id: String) -> AppleNotesRemoteNote? { notes[id] }

    func setNote(id: String, text: String, hasAttachments: Bool = false) {
        notes[id] = AppleNotesRemoteNote(id: id, plaintext: text, body: AppleNotesContent.html(text), hasAttachments: hasAttachments)
    }

    func setFolder(id: String) { folderID = id }

    func removeNote(id: String) { notes.removeValue(forKey: id) }

    func loseNextCreationReply() { failAfterNextCreation = true }

    func snapshot(expectedFolderID: String?, allowLaunch: Bool) async throws -> AppleNotesSnapshot {
        guard running || allowLaunch else { throw AppleNotesError.notRunning }
        snapshotCount += 1
        guard expectedFolderID == nil || expectedFolderID == folderID else { throw AppleNotesError.folderChanged }
        return AppleNotesSnapshot(folderID: folderID, notes: notes.values.sorted { $0.id < $1.id })
    }

    func create(body: String, in folderID: String) async throws -> AppleNotesRemoteNote {
        guard folderID == self.folderID else { throw AppleNotesError.folderChanged }
        creationCount += 1
        let note = makeNote(id: "new-\(creationCount)", body: body)
        notes[note.id] = note
        if failAfterNextCreation {
            failAfterNextCreation = false
            throw AppleNotesError.unavailable
        }
        return note
    }

    func update(body: String, replacing note: AppleNotesRemoteNote, in folderID: String) async throws -> AppleNotesRemoteNote? {
        guard folderID == self.folderID, notes[note.id]?.body == note.body else { return nil }
        updatedIDs.append(note.id)
        let updated = makeNote(id: note.id, body: body)
        notes[note.id] = updated
        return updated
    }

    private func makeNote(id: String, body: String) -> AppleNotesRemoteNote {
        let text = String(body.dropFirst("<div>".count).dropLast("</div>".count))
            .replacingOccurrences(of: "</div><div>", with: "\n")
            .replacingOccurrences(of: "<br>", with: "")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
        return AppleNotesRemoteNote(id: id, plaintext: text, body: body, hasAttachments: false)
    }
}
