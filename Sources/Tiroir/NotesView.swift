import AppKit
import SwiftUI

@MainActor
final class Notebook: ObservableObject {
    struct Page: Identifiable {
        let file: URL
        var id: String { file.lastPathComponent }
        fileprivate(set) var text = ""
        fileprivate(set) var unreadable = false
        fileprivate(set) var pending = false
        fileprivate(set) var failed = false
        fileprivate var stored: Bool

        fileprivate init(file: URL, stored: Bool) {
            self.file = file
            self.stored = stored
        }
    }

    @Published private(set) var pages: [Page] = []
    @Published private(set) var loadFailed = false
    private let directory: URL
    private var saveTask: Task<Void, Never>?
    private var lastTimestamp = 0

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Tiroir/Notes")) {
        self.directory = directory
        load()
    }

    private func load() {
        do {
            let files = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
            )
            let loaded = files
                .filter { $0.pathExtension.lowercased() == "txt"
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { file in
                    var page = Page(file: file, stored: true)
                    do {
                        page.text = try String(contentsOf: file, encoding: .utf8)
                    } catch {
                        page.unreadable = true
                    }
                    return page
                }
            for page in loaded {
                let name = page.file.deletingPathExtension().lastPathComponent
                let parts = name.split(separator: "-", maxSplits: 2)
                if parts.count == 3, parts[0] == "Note", parts[1].count == 13,
                   let timestamp = Int(parts[1]), UUID(uuidString: String(parts[2])) != nil {
                    lastTimestamp = max(lastTimestamp, timestamp)
                }
            }
            pages = loaded.isEmpty ? [newPage()] : loaded
            loadFailed = false
        } catch CocoaError.fileReadNoSuchFile {
            pages = [newPage()]
            loadFailed = false
        } catch {
            if pages.isEmpty { pages = [newPage()] }
            loadFailed = true
        }
    }

    func retryLoading() {
        if loadFailed { load() }
    }

    private func newPage() -> Page {
        let timestamp = Int(Date.now.timeIntervalSince1970 * 1000)
        lastTimestamp = max(timestamp, lastTimestamp + 1)
        let file = directory.appending(path: "Note-\(lastTimestamp)-\(UUID().uuidString).txt")
        return Page(file: file, stored: false)
    }

    @discardableResult
    func create() throws -> Page.ID {
        guard !loadFailed else { throw CocoaError(.fileReadUnknown) }
        if !pages[0].stored { try save(at: 0) }
        var page = newPage()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: page.file, options: .withoutOverwriting)
        page.stored = true
        pages.append(page)
        return page.id
    }

    func edit(_ text: String, on index: Int) {
        guard pages.indices.contains(index) else { return }
        edit(text, on: pages[index].id)
    }

    func edit(_ text: String, on id: Page.ID) {
        guard !loadFailed, let index = pages.firstIndex(where: { $0.id == id }),
              !pages[index].unreadable, pages[index].text != text else { return }
        var page = pages[index]
        page.text = text
        page.pending = true
        pages[index] = page
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.flush()
        }
    }

    func trash(_ id: Page.ID, moveToTrash: (URL) throws -> Void = { file in
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
    }) throws {
        guard !loadFailed, let index = pages.firstIndex(where: { $0.id == id }) else { return }
        if pages[index].pending { try save(at: index, keepEmpty: false) }
        if pages[index].stored { try moveToTrash(pages[index].file) }
        if pages.count == 1 {
            pages[0] = newPage()
        } else {
            pages.remove(at: index)
        }
    }

    @discardableResult
    func flush() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        for index in pages.indices where pages[index].pending {
            try? save(at: index, keepEmpty: false)
        }
        return !pages.contains(where: \.pending)
    }

    private func save(at index: Int, keepEmpty: Bool = true) throws {
        var page = pages[index]
        do {
            if keepEmpty || page.stored || !page.text.isEmpty {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try page.text.write(to: page.file, atomically: true, encoding: .utf8)
                page.stored = true
            }
            page.pending = false
            page.failed = false
        } catch {
            page.failed = true
            pages[index] = page
            throw error
        }
        pages[index] = page
    }
}

struct NotesView: View {
    @ObservedObject var notebook: Notebook
    let createReminder: (String) -> Void
    @AppStorage("notes.selectedFile") private var selectedID = ""
    @AppStorage("notes.selected") private var legacySelection = 0
    @FocusState private var focus: Field?
    @State private var shouldFocusEditor = true
    @State private var copied = false
    @State private var confirmingTrash = false
    @State private var actionError: String?

    private enum Field: Hashable {
        case editor
        case note(Notebook.Page.ID)
    }

    private var current: Notebook.Page? {
        notebook.pages.first { $0.id == selectedID } ?? notebook.pages.first
    }

    var body: some View {
        ToolStack {
            if notebook.loadFailed {
                ContentUnavailableView {
                    Label("Impossible de charger les notes", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Réessayer") { notebook.retryLoading() }
                }
            } else if let page = current {
                toolbar(for: page)
                editor(for: page)
            }

            if let actionError {
                Label(actionError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .controlSize(.small)
        .onAppear {
            let legacyID = "Note \(legacySelection + 1).txt"
            if selectedID.isEmpty, notebook.pages.contains(where: { $0.id == legacyID }) {
                selectedID = legacyID
            }
        }
        .onDisappear { notebook.flush() }
        .alert("Mettre la note à la corbeille ?", isPresented: $confirmingTrash, presenting: current) { page in
            Button("Annuler", role: .cancel) {}
            Button("Mettre à la corbeille", role: .destructive) { trash(page) }
        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.3)) } catch { return }
            copied = false
        }
    }

    private func toolbar(for page: Notebook.Page) -> some View {
        ToolBarRow {
            notePicker(selected: page.id)

            Button("Nouvelle note", systemImage: "plus", action: createNote)
                .labelStyle(.iconOnly)
                .help("Nouvelle note")
                .fixedSize()

            Button(copied ? "Note copiée" : "Copier la note", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(page.text, forType: .string)
            }
            .labelStyle(.iconOnly)
            .disabled(page.text.isEmpty)
            .help("Copier la note")
            .fixedSize()

            let reminderTitle = Self.reminderTitle(from: page.text)
            Button("Créer un rappel", systemImage: "checklist") {
                if let reminderTitle { createReminder(reminderTitle) }
            }
            .labelStyle(.iconOnly)
            .disabled(reminderTitle == nil)
            .help("Créer un rappel avec la première ligne non vide")
            .fixedSize()

            Button("Mettre à la corbeille", systemImage: "trash") {
                confirmingTrash = true
            }
            .labelStyle(.iconOnly)
            .help("Mettre la note à la corbeille")
            .fixedSize()
        }
    }

    private func notePicker(selected: Notebook.Page.ID) -> some View {
        let visibleID: Notebook.Page.ID
        if case let .note(id) = focus {
            visibleID = id
        } else {
            visibleID = selected
        }

        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(Array(notebook.pages.enumerated()), id: \.element.id) { index, page in
                        noteButton(for: page, number: index + 1, selected: page.id == selected)
                            .id(page.id)
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
            .frame(height: 27)
            .accessibilityLabel("Notes")
            .task(id: visibleID) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(visibleID)
            }
        }
    }

    private func noteButton(for page: Notebook.Page, number: Int, selected: Bool) -> some View {
        let hasContent = page.unreadable || !page.text.isEmpty
        let label = page.unreadable ? "Note illisible" : hasContent ? "Note avec du texte" : "Note vide"
        return Button {
            select(page.id)
            focus = .note(page.id)
        } label: {
            Text(String(number))
                .font(.callout.monospacedDigit().weight(selected ? .bold : .medium))
                .foregroundStyle(selected ? Color(nsColor: .selectedMenuItemTextColor) : hasContent ? .primary : .secondary)
                .padding(.horizontal, 5)
                .frame(minWidth: 25, minHeight: 23)
                .background {
                    Capsule().fill(selected ? Color(nsColor: .selectedContentBackgroundColor) : hasContent ? Color.primary.opacity(0.09) : .clear)
                }
                .overlay {
                    if focus == .note(page.id) {
                        Capsule().inset(by: -2).strokeBorder(Color.accentColor)
                    } else if !selected && !hasContent {
                        Capsule().strokeBorder(.quaternary)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .note(page.id))
        .onKeyPress(.leftArrow) { moveSelection(from: page.id, by: -1) }
        .onKeyPress(.rightArrow) { moveSelection(from: page.id, by: 1) }
        .help("Note \(number)")
        .accessibilityLabel("Note \(number)")
        .accessibilityValue(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func moveSelection(from id: Notebook.Page.ID, by offset: Int) -> KeyPress.Result {
        guard let index = notebook.pages.firstIndex(where: { $0.id == id }),
              notebook.pages.indices.contains(index + offset) else { return .handled }
        let next = notebook.pages[index + offset].id
        select(next)
        focus = .note(next)
        return .handled
    }

    @ViewBuilder
    private func editor(for page: Notebook.Page) -> some View {
        if page.unreadable {
            ContentUnavailableView {
                Label("Impossible de lire la note", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Le fichier de la note a été conservé.")
            }
        } else {
            VStack(spacing: 8) {
                TextEditor(text: Binding(
                    get: { notebook.pages.first { $0.id == page.id }?.text ?? "" },
                    set: { notebook.edit($0, on: page.id) }
                ))
                .font(.body)
                .lineSpacing(2)
                .scrollContentBackground(.hidden)
                .focused($focus, equals: .editor)
                .accessibilityLabel("Contenu de la note")
                .overlay(alignment: .topLeading) {
                    if page.text.isEmpty {
                        Text("Écrire une note…")
                            .foregroundStyle(.secondary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .task(id: page.id) {
                    await Task.yield()
                    guard !Task.isCancelled, shouldFocusEditor else { return }
                    shouldFocusEditor = false
                    focus = .editor
                }

                HStack {
                    if page.failed {
                        Label("Note non enregistrée", systemImage: "exclamationmark.triangle")
                        Button("Réessayer") { notebook.flush() }
                    }
                    Spacer()
                    let count = Self.wordCount(page.text)
                    Text(count > 1 ? "\(count) mots" : "\(count) mot")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .id(page.id)
        }
    }

    static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for character in text {
            if character.isWhitespace { inWord = false }
            else if !inWord {
                count += 1
                inWord = true
            }
        }
        return count
    }

    static func reminderTitle(from text: String) -> String? {
        let line = text.drop(while: \.isWhitespace).prefix { !$0.isNewline }
        return line.isEmpty ? nil : line.trimmingCharacters(in: .whitespaces)
    }

    private func createNote() {
        do {
            select(try notebook.create())
            shouldFocusEditor = true
        } catch {
            actionError = "Impossible de créer la note. Réessayez."
        }
    }

    private func select(_ id: Notebook.Page.ID) {
        selectedID = id
        shouldFocusEditor = false
        copied = false
        actionError = nil
    }

    private func trash(_ page: Notebook.Page) {
        do {
            let index = notebook.pages.firstIndex { $0.id == page.id } ?? 0
            try notebook.trash(page.id)
            let nextIndex = min(index, notebook.pages.count - 1)
            select(notebook.pages[nextIndex].id)
        } catch {
            actionError = "Impossible de mettre la note à la corbeille. Réessayez."
        }
    }
}
