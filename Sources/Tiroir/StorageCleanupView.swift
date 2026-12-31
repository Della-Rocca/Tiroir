import SwiftUI

struct StorageCleanupView: View {
    @Binding var moving: Bool
    let didMove: () -> Void
    @State private var kind: StorageCleanupKind?
    @State private var candidates: [StorageCleanupCandidate]?
    @State private var selected: Set<URL> = []
    @State private var failed = false
    @State private var confirming = false
    @State private var result: StorageCleanupResult?
    @State private var request = UUID()

    var body: some View {
        if let kind {
            VStack(alignment: .leading, spacing: ToolLayout.gap) {
                ToolBarRow {
                    Button("Outils de nettoyage", systemImage: "chevron.left") { self.kind = nil }
                        .labelStyle(.iconOnly)
                        .help("Revenir aux outils de nettoyage")
                        .disabled(moving)
                    Text(kind.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button("Rechercher à nouveau", systemImage: "arrow.clockwise") {
                        result = nil
                        reload()
                    }
                    .labelStyle(.iconOnly)
                    .help("Rechercher à nouveau")
                    .disabled(moving || (candidates == nil && !failed))
                }
                Text(kind.detail).toolHint()
                if let result { report(result) }

                if let candidates {
                    if candidates.isEmpty {
                        ToolPlaceholder(icon: "checkmark.circle", title: "Aucun fichier à proposer", detail: "")
                    } else {
                        review(candidates)
                    }
                } else if failed {
                    ToolPlaceholder(icon: "folder.badge.questionmark", title: "Recherche impossible",
                                    detail: "Vérifiez que Tiroir a accès au dossier, puis réessayez.") {
                        Button("Réessayer", action: reload)
                    }
                } else {
                    VStack(spacing: ToolLayout.gap) {
                        ProgressView().controlSize(.small)
                        Text("Recherche des fichiers…").font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: request) { await search(kind, request: request) }
            .alert("Déplacer les fichiers sélectionnés à la corbeille ?", isPresented: $confirming) {
                Button("Annuler", role: .cancel) {}
                Button("Mettre à la corbeille", role: .destructive, action: moveSelection)
            } message: {
                Text("Vous pourrez les restaurer depuis la corbeille.")
            }
        } else {
            VStack(spacing: ToolLayout.gap) {
                ForEach(StorageCleanupKind.allCases) { option in
                    HStack {
                        ControlLabel(option.title, icon: option.icon) {
                            Text(option.detail).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: ToolLayout.gap)
                        Button("Examiner") {
                            result = nil
                            reload()
                            kind = option
                        }
                        .accessibilityLabel("Examiner \(option.title.lowercased())")
                    }
                    if option != StorageCleanupKind.allCases.last { Divider() }
                }
            }
        }
    }

    private func review(_ candidates: [StorageCleanupCandidate]) -> some View {
        let allSelected = selected.count == candidates.count
        let size = candidates.lazy.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 5) {
            ToolBarRow {
                Text(candidates.count == 1 ? "1 fichier" : "\(candidates.count) fichiers")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(allSelected ? "Tout désélectionner" : "Tout sélectionner") {
                    selected = allSelected ? [] : Set(candidates.map(\.id))
                }
            }
            .disabled(moving)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(candidates) { candidate in
                        Toggle(isOn: Binding(
                            get: { selected.contains(candidate.id) },
                            set: { if $0 { selected.insert(candidate.id) } else { selected.remove(candidate.id) } }
                        )) {
                            HStack {
                                Text(candidate.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: ToolLayout.gap)
                                Text(StorageFormat.size(candidate.bytes))
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .font(.callout)
                        .padding(.horizontal, 4)
                        .frame(minHeight: 28)
                        .help(candidate.url.path)
                        .contextMenu {
                            Button("Afficher dans le Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([candidate.url])
                            }
                        }
                    }
                }
            }
            .disabled(moving)
            .accessibilityLabel("Fichiers proposés au nettoyage")
            Divider()
            ToolBarRow {
                if moving {
                    ProgressView().controlSize(.small)
                    Text("Déplacement en cours…").font(.callout)
                } else if !selected.isEmpty {
                    Text(StorageFormat.size(size)).font(.callout.monospacedDigit())
                        .accessibilityLabel("Taille de la sélection, \(StorageFormat.size(size))")
                }
                Spacer(minLength: 0)
                Button("Mettre à la corbeille", systemImage: "trash") { confirming = true }
                    .disabled(selected.isEmpty || moving)
            }
        }
    }

    private func report(_ result: StorageCleanupResult) -> some View {
        let moved = switch result.movedCount {
        case 0: "Aucun fichier déplacé."
        case 1: "1 fichier mis à la corbeille."
        default: "\(result.movedCount) fichiers mis à la corbeille."
        }
        let failures = switch result.failedCount {
        case 0: ""
        case 1: " 1 fichier n’a pas pu être déplacé."
        default: " \(result.failedCount) fichiers n’ont pas pu être déplacés."
        }
        return Text(moved + failures).toolHint()
    }

    private func reload() {
        selected.removeAll()
        candidates = nil
        failed = false
        request = UUID()
    }

    private func search(_ kind: StorageCleanupKind, request: UUID) async {
        let worker = Task.detached(priority: .utility) { try StorageCleanup.candidates(for: kind) }
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, self.kind == kind, self.request == request else { return }
        switch result {
        case .success(let candidates): self.candidates = candidates
        case .failure: failed = true
        }
    }

    private func moveSelection() {
        guard !moving, let chosen = candidates?.filter({ selected.contains($0.id) }), !chosen.isEmpty else { return }
        moving = true
        Task {
            let result = await Task.detached(priority: .utility) { StorageCleanup.trash(chosen) }.value
            moving = false
            self.result = result
            if result.movedCount > 0 { didMove() }
            reload()
        }
    }
}
