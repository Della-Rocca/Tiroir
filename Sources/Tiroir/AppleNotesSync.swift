import CryptoKit
import AppKit
import Combine
import SwiftUI

@MainActor
final class AppleNotesSync: ObservableObject {
    enum Status: Equatable {
        case idle
        case waitingForNotes
        case running
        case completed
        case conflict
        case linkedNoteMissing
        case failed(String)
    }

    private struct Link: Codable, Equatable {
        let noteID: String
        let localText: String
        let remoteBody: String
        let remoteText: String
        let canWrite: Bool

        init(note: AppleNotesRemoteNote, text: String, canWrite: Bool) {
            noteID = note.id
            localText = AppleNotesContent.digest(text)
            remoteBody = AppleNotesContent.digest(note.body)
            remoteText = AppleNotesContent.digest(note.plaintext)
            self.canWrite = canWrite && !note.hasAttachments
        }
    }

    private struct PendingNote: Codable, Equatable {
        let text: String
        let existingIDs: Set<String>
    }

    private struct Journal: Codable, Equatable {
        var folderID: String?
        var links: [String: Link] = [:]
        var hidden: Set<String> = []
        var pending: [String: PendingNote] = [:]
    }

    private static let preferenceKey = "notes.appleNotesSync"
    @Published private(set) var enabled: Bool
    @Published private(set) var status = Status.idle
    private weak var notebook: Notebook?
    private let journalFile: URL
    private let client: any AppleNotesClient
    private let defaults: UserDefaults?
    private var journal: Journal?
    private var scheduled: Task<Void, Never>?
    private var running = false
    private var requested = false
    private var generation = 0
    private var launchObserver: AnyCancellable?

    init(notebook: Notebook, directory: URL, client: any AppleNotesClient, defaults: UserDefaults?) {
        self.notebook = notebook
        journalFile = directory.appending(path: ".apple-notes.json")
        self.client = client
        self.defaults = defaults
        enabled = defaults?.bool(forKey: Self.preferenceKey) ?? false
        launchObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { $0.bundleIdentifier == ScriptAppleNotesClient.bundleID }
            .sink { [weak self] _ in self?.notesDidLaunch() }
    }

    func notesDidLaunch() {
        if status == .waitingForNotes || running { synchronize() }
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        defaults?.set(enabled, forKey: Self.preferenceKey)
        generation += 1
        if enabled {
            synchronize(allowLaunch: true)
        } else {
            scheduled?.cancel()
            scheduled = nil
            requested = false
            status = .idle
        }
    }

    func synchronize(after delay: Duration = .zero, allowLaunch: Bool = false) {
        guard enabled else { return }
        if running {
            requested = true
            return
        }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.scheduled = nil
            await self.synchronizeNow(allowLaunch: allowLaunch)
        }
    }

    func hideFromNotebook(_ pageID: String) throws {
        var next = try loadJournal()
        guard let link = next.links[pageID] else { return }
        next.hidden.insert(link.noteID)
        try saveJournal(next)
    }

    func hasLinkedNote(_ pageID: String) -> Bool {
        (try? loadJournal())?.links[pageID] != nil
    }

    var hasFolder: Bool { (try? loadJournal())?.folderID != nil }

    func openFolder() {
        guard enabled, let folderID = try? loadJournal().folderID else { return }
        Task {
            do { try await client.openFolder(id: folderID) }
            catch { status = .failed(error.localizedDescription) }
        }
    }

    func open(_ pageID: String) {
        guard enabled, let link = try? loadJournal().links[pageID] else { return }
        Task {
            do { try await client.open(id: link.noteID) }
            catch { status = .failed(error.localizedDescription) }
        }
    }

    func synchronizeNow(allowLaunch: Bool = false) async {
        guard enabled, !running else { return }
        scheduled?.cancel()
        scheduled = nil
        running = true
        status = .running
        let startingGeneration = generation
        defer {
            running = false
            if requested {
                requested = false
                synchronize(after: .milliseconds(500))
            }
        }
        do {
            let result = try await reconcile(generation: startingGeneration, allowLaunch: allowLaunch)
            try checkActive(startingGeneration)
            status = result
        } catch AppleNotesError.notRunning {
            if enabled, generation == startingGeneration { status = .waitingForNotes }
        } catch is CancellationError {
            if enabled { status = .idle }
        } catch {
            guard enabled, generation == startingGeneration else { return }
            status = .failed((error as? AppleNotesError ?? .localNotesUnavailable).localizedDescription)
        }
    }

    private func reconcile(generation: Int, allowLaunch: Bool) async throws -> Status {
        guard let notebook, !notebook.loadFailed, notebook.flush(scheduleSync: false) else {
            throw AppleNotesError.localNotesUnavailable
        }
        let original = try loadJournal()
        let snapshot = try await client.snapshot(expectedFolderID: original.folderID, allowLaunch: allowLaunch)
        try checkActive(generation)
        guard original.folderID == nil || original.folderID == snapshot.folderID else { throw AppleNotesError.folderChanged }
        var next = try loadJournal()
        next.folderID = snapshot.folderID
        try saveJournal(next)

        let remoteByID = Dictionary(snapshot.notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        try recoverCreations(from: remoteByID, in: notebook)

        var conflict = false
        var linkedNoteMissing = false
        for pageID in notebook.pages.map(\.id) {
            try checkActive(generation)
            guard let page = notebook.pages.first(where: { $0.id == pageID }),
                  page.isStored, !page.unreadable, !page.pending else { continue }
            next = try loadJournal()
            guard let link = next.links[page.id] else { continue }
            let localChanged = AppleNotesContent.digest(page.syncContent) != link.localText
            guard let remote = remoteByID[link.noteID] else {
                linkedNoteMissing = true
                continue
            }
            let remoteTextChanged = AppleNotesContent.digest(remote.plaintext) != link.remoteText
            let remoteBodyChanged = AppleNotesContent.digest(remote.body) != link.remoteBody || remote.hasAttachments

            if localChanged && (remoteTextChanged || remoteBodyChanged || !link.canWrite) {
                if page.rich == nil && AppleNotesContent.comparableText(page.text) == AppleNotesContent.comparableText(remote.plaintext) {
                    next.links[page.id] = Link(note: remote, text: page.text, canWrite: link.canWrite && !remoteBodyChanged)
                    try saveJournal(next)
                } else {
                    try preserveBoth(page: page, remote: remote, in: notebook)
                    conflict = true
                }
            } else if remoteTextChanged && page.rich != nil {
                try preserveBoth(page: page, remote: remote, in: notebook)
                conflict = true
            } else if remoteTextChanged || remoteBodyChanged {
                let text = remoteTextChanged ? remote.plaintext : page.text
                try notebook.applyAppleNotesText(text, replacing: page)
                next.links[page.id] = Link(note: remote, text: page.rich == nil ? text : page.syncContent, canWrite: false)
                try saveJournal(next)
            } else if localChanged {
                if let written = try await client.update(body: page.html, replacing: remote, in: snapshot.folderID) {
                    guard written.id == link.noteID else { throw AppleNotesError.invalidReply }
                    next = try loadJournal()
                    if next.links[page.id] == link {
                        next.links[page.id] = Link(note: written, text: page.syncContent, canWrite: true)
                        try saveJournal(next)
                    }
                } else {
                    linkedNoteMissing = true
                }
            }
        }

        try checkActive(generation)
        next = try loadJournal()
        let linkedIDs = Set(next.links.values.map(\.noteID)).union(next.hidden)
        for remote in snapshot.notes where !linkedIDs.contains(remote.id) {
            let page = try notebook.addAppleNotesText(remote.plaintext, identity: remote.id)
            next.links[page.id] = Link(note: remote, text: page.text, canWrite: false)
            try saveJournal(next)
        }

        var knownIDs = Set(remoteByID.keys)
        for page in notebook.pages where page.isStored && !page.text.isEmpty && !page.unreadable && !page.pending {
            try checkActive(generation)
            next = try loadJournal()
            guard next.links[page.id] == nil else { continue }
            guard notebook.pages.contains(where: { $0.id == page.id && $0.text == page.text && !$0.pending }) else { continue }
            next.pending[page.id] = PendingNote(text: AppleNotesContent.digest(AppleNotesContent.comparableText(page.text)), existingIDs: knownIDs)
            try saveJournal(next)
            let written = try await client.create(body: page.html, in: snapshot.folderID)
            knownIDs.insert(written.id)
            next = try loadJournal()
            next.pending.removeValue(forKey: page.id)
            if notebook.pages.contains(where: { $0.id == page.id }) {
                next.links[page.id] = Link(note: written, text: page.syncContent, canWrite: true)
            } else {
                next.hidden.insert(written.id)
            }
            try saveJournal(next)
        }
        if linkedNoteMissing { return .linkedNoteMissing }
        return conflict ? .conflict : .completed
    }

    private func preserveBoth(page: Notebook.Page, remote: AppleNotesRemoteNote, in notebook: Notebook) throws {
        let copy = try notebook.addAppleNotesText(remote.plaintext, identity: remote.id + " " + AppleNotesContent.digest(remote.plaintext), excluding: page.id)
        var next = try loadJournal()
        next.links.removeValue(forKey: page.id)
        next.links[copy.id] = Link(note: remote, text: copy.text, canWrite: false)
        try saveJournal(next)
    }

    private func recoverCreations(from remote: [String: AppleNotesRemoteNote], in notebook: Notebook) throws {
        var next = try loadJournal()
        var linkedIDs = Set(next.links.values.map(\.noteID)).union(next.hidden)
        for (pageID, pending) in next.pending {
            let matches = remote.values.filter {
                !pending.existingIDs.contains($0.id) && !linkedIDs.contains($0.id) &&
                    AppleNotesContent.digest(AppleNotesContent.comparableText($0.plaintext)) == pending.text
            }
            guard matches.count == 1, let match = matches.first else { continue }
            if let page = notebook.pages.first(where: { $0.id == pageID }) {
                let text = AppleNotesContent.digest(AppleNotesContent.comparableText(page.text)) == pending.text ? page.syncContent : match.plaintext
                next.links[pageID] = Link(note: match, text: text, canWrite: false)
            } else {
                next.hidden.insert(match.id)
            }
            next.pending.removeValue(forKey: pageID)
            linkedIDs.insert(match.id)
        }
        try saveJournal(next)
    }

    private func checkActive(_ startingGeneration: Int) throws {
        guard enabled, generation == startingGeneration else { throw CancellationError() }
    }

    private func loadJournal() throws -> Journal {
        if let journal { return journal }
        let loaded: Journal
        do {
            loaded = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalFile))
        } catch CocoaError.fileReadNoSuchFile {
            loaded = Journal()
        }
        journal = loaded
        return loaded
    }

    private func saveJournal(_ next: Journal) throws {
        guard next != journal else { return }
        try FileManager.default.createDirectory(at: journalFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: journalFile, options: .atomic)
        journal = next
    }
}

enum AppleNotesContent {
    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func comparableText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .trimmingCharacters(in: .newlines)
    }

    static func html(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { line in
                let escaped = line.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                    .replacingOccurrences(of: " ", with: "&nbsp;")
                return "<div>\(escaped.isEmpty ? "<br>" : escaped)</div>"
            }
            .joined()
    }
}
