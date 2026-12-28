import SwiftUI

struct ClipboardView: View {
    @ObservedObject var history: ClipboardHistory
    let visible: Bool
    let didCopy: () -> Void
    let openSettings: () -> Void
    @State private var query = ""
    @State private var composing = false
    @State private var draft = ""
    @State private var confirmingClear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied: CopyFeedback<UUID>?
    private enum Field { case search, draft }
    @FocusState private var focus: Field?

    var body: some View {
        ToolStack {
            if composing {
                pinEditor
            } else {
                toolbar
                if history.accessBlocked {
                    Label("Autorisez Tiroir à lire le presse-papiers dans Réglages Système, puis faites une nouvelle copie.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if history.recent.isEmpty && history.pins.isEmpty {
                    emptyState
                } else {
                    entries
                }
                if history.recording {
                    Text("Le filtre peut manquer un mot de passe. Désactivez l’historique avant une copie sensible.")
                        .toolHint()
                }
            }

            if let error = history.error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: visible) {
            if !visible {
                cancelEditor()
                confirmingClear = false
                query = ""
                copied = nil
            }
        }
        .task(id: copied) {
            guard let receipt = copied else { return }
            do {
                try await Task.sleep(for: .milliseconds(180))
                guard visible, copied == receipt else { return }
                didCopy()
                try await Task.sleep(for: .seconds(1))
                if copied == receipt { copied = nil }
            } catch { return }
        }
    }

    private var toolbar: some View {
        ToolBarRow {
            if confirmingClear {
                Text("Vider les copies récentes ?")
                Spacer()
                Button("Vider", role: .destructive) {
                    history.clearRecent()
                    confirmingClear = false
                    query = ""
                }
                Button("Annuler") { confirmingClear = false }
            } else {
                if !history.recording, !history.recent.isEmpty || !history.pins.isEmpty {
                    Text("Historique désactivé").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Épingler un texte", systemImage: "plus") {
                    history.error = nil
                    focus = nil
                    composing = true
                }
                Button {
                    confirmingClear = true
                } label: {
                    Label("Vider les copies récentes", systemImage: "trash")
                        .labelStyle(.iconOnly)
                }
                .help("Vider l’historique sans supprimer les textes épinglés")
                .disabled(history.recent.isEmpty)
            }
        }
    }

    private var emptyState: some View {
        ToolPlaceholder(icon: "doc.on.clipboard",
                        title: history.recording ? "En attente d’une copie" : "Historique désactivé",
                        detail: history.recording
                            ? "Copiez du texte ou une image. Cliquez ensuite sur sa ligne pour le réutiliser."
                            : "Activez l’historique pour retrouver vos prochaines copies.") {
            if !history.recording { Button("Réglages de l’historique", action: openSettings) }
        }
    }

    private var entries: some View {
        let pins = history.pins.filter(matches)
        let recent = history.recent.filter(matches)
        return VStack(spacing: 8) {
            TextField("Rechercher dans les copies", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Rechercher dans les copies")
                .focused($focus, equals: .search)
            if pins.isEmpty && recent.isEmpty {
                ContentUnavailableView {
                    Label("Aucun résultat", systemImage: "magnifyingglass")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    section("Épinglés", clips: pins, pinned: true)
                    section("Récents (\(history.retention.title))", clips: recent, pinned: false)
                }
                .toolList()
            }
            Text(copied == nil ? "Cliquez pour copier, puis collez avec ⌘V." : "Copié dans le presse-papiers.")
                .toolHint()
        }
    }

    private func matches(_ clip: Clip) -> Bool {
        guard !query.isEmpty else { return true }
        return (clip.text ?? "Image").localizedCaseInsensitiveContains(query)
    }

    @ViewBuilder
    private func section(_ title: String, clips: [Clip], pinned: Bool) -> some View {
        if !clips.isEmpty {
            Section(title) {
                ForEach(clips) { clip in
                    clipRow(clip, pinned: pinned)
                }
            }
        }
    }

    private func clipRow(_ clip: Clip, pinned: Bool) -> some View {
        HStack(spacing: 5) {
            Button {
                if history.copy(clip) {
                    copied = CopyFeedback(item: clip.id)
                }
            } label: {
                HStack(spacing: 9) {
                    switch clip.content {
                    case .text(let value):
                        Text(verbatim: String(value.prefix(200)))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    case .image(let image):
                        Image(decorative: image.thumbnail, scale: 2)
                            .resizable().scaledToFit()
                            .frame(width: 46, height: 38)
                        Text("Image de \(image.width) × \(image.height) px")
                            .font(.callout.monospacedDigit())
                    }
                    Spacer(minLength: 0)
                    CopySymbol(copied: copied?.item == clip.id)
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .copyHighlight(copied?.item == clip.id ? copied?.token : nil, reduceMotion: reduceMotion)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copier dans le presse-papiers")

            if let text = clip.text {
                Button {
                    if pinned { history.unpin(clip) } else { history.pin(text) }
                } label: {
                    Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.fill" : "pin")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(pinned ? "Désépingler ce texte" : "Épingler ce texte sur ce Mac")
            }
            if !pinned {
                Button { history.remove(clip) } label: {
                    Label("Retirer de l’historique", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Retirer de l’historique")
            }
        }
        .controlSize(.small)
    }

    private var pinEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Épingler un texte").font(.headline)
            Text("Le texte sera enregistré sur ce Mac. N’y mettez pas de mot de passe.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.body)
                .focused($focus, equals: .draft)
                .accessibilityLabel("Texte à épingler")
                .task {
                    await Task.yield()
                    focus = .draft
                }
            HStack {
                Spacer()
                Button("Annuler") { cancelEditor() }
                Button("Épingler") {
                    if history.pin(draft) {
                        query = ""
                        cancelEditor()
                    } else if draft.utf8.count <= 65_536 && ClipboardTextFilter.isSensitive(draft) {
                        draft = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func cancelEditor() {
        focus = nil
        composing = false
        draft = ""
        history.error = nil
    }
}
