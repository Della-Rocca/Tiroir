import SwiftUI

struct StorageView: View {
    let close: () -> Void
    @State private var section = Section.distribution
    @State private var page = StoragePage.root
    @State private var previousPages: [StoragePage] = []
    @State private var movingFiles = false

    private enum Section { case distribution, cleanup }

    var body: some View {
        ToolStack {
            HStack {
                Button("Accueil", systemImage: "chevron.left", action: close)
                    .accessibilityLabel("Revenir à l’accueil")
                Spacer()
                Text("Stockage du Mac").font(.headline)
            }
            .controlSize(.small)
            .disabled(movingFiles)

            Picker("Stockage du Mac", selection: $section) {
                Text("Répartition").tag(Section.distribution)
                Text("Nettoyage").tag(Section.cleanup)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(movingFiles)

            if section == .distribution {
                explorer
                    .task(id: page.id) { await scan() }
            } else {
                StorageCleanupView(moving: $movingFiles) {
                    previousPages.removeAll()
                    page = .root
                }
            }
        }
    }

    private var explorer: some View {
        VStack(alignment: .leading, spacing: ToolLayout.gap) {
            ToolBarRow {
                if !previousPages.isEmpty {
                    Button("Niveau précédent", systemImage: "chevron.left", action: goBack)
                        .labelStyle(.iconOnly)
                        .help("Revenir au niveau précédent")
                }
                Text(page.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .help(page.locationLabel)
                Spacer(minLength: 0)
                if case .folder(let url) = page.source {
                    Button("Relancer l’analyse", systemImage: "arrow.clockwise") {
                        page = StoragePage(name: page.name, source: .folder(url))
                    }
                    .labelStyle(.iconOnly)
                    .help("Relancer l’analyse")
                    .disabled(page.snapshot == nil && !page.failed)
                }
            }

            switch page.source {
            case .folder:
                if let snapshot = page.snapshot {
                    if snapshot.entries.isEmpty {
                        if snapshot.unreadableCount > 0 {
                            ToolPlaceholder(icon: "lock", title: "Aucun élément mesuré",
                                            detail: "Certains emplacements sont inaccessibles.") {
                                Button("Réglages d’accès", action: openAccessSettings)
                            }
                        } else {
                            ToolPlaceholder(icon: "folder", title: "Dossier vide", detail: "")
                        }
                    } else {
                        distribution(snapshot.entries[...], bytes: snapshot.bytes, unreadable: snapshot.unreadableCount)
                    }
                } else if page.failed {
                    ToolPlaceholder(icon: "folder.badge.questionmark", title: "Analyse impossible",
                                    detail: "Vérifiez que le dossier existe et que Tiroir y a accès.") {
                        Button("Réglages d’accès", action: openAccessSettings)
                    }
                } else {
                    VStack(spacing: ToolLayout.gap) {
                        ProgressView().controlSize(.small)
                        Text(previousPages.isEmpty ? "Analyse du volume…" : "Analyse du dossier…")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .other(let entries):
                distribution(entries, bytes: entries.reduce(0) { $0 + $1.bytes })
            case .file(let entry):
                HStack(spacing: 18) {
                    if entry.bytes > 0 {
                        Circle().fill(Color(nsColor: .systemBlue)).frame(width: 128, height: 128)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: ToolLayout.gap) {
                        total(entry.bytes, caption: "Taille sur le disque")
                        Button("Afficher dans le Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func distribution(_ entries: ArraySlice<StorageEntry>, bytes: Int64, unreadable: Int = 0) -> some View {
        let chart = StorageChartLayout(entries: entries, bytes: bytes)
        return VStack(alignment: .leading, spacing: ToolLayout.gap) {
            HStack(spacing: 18) {
                if !chart.parts.isEmpty {
                    StorageChart(layout: chart, open: open, showOther: {
                        push(StoragePage(name: "Autres éléments", source: .other(chart.other)))
                    })
                    .frame(width: 120, height: 120)
                }
                VStack(alignment: .leading, spacing: ToolLayout.gap) {
                    total(bytes, caption: "Espace mesuré")
                    if unreadable > 0 {
                        Button("Accès limité", systemImage: "lock", action: openAccessSettings)
                            .controlSize(.small)
                            .help("Certains emplacements ne sont pas lisibles. Ouvrir Accès complet au disque.")
                    }
                }
                Spacer(minLength: 0)
            }

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        let portion = StorageFormat.portion(entry.bytes, of: bytes)
                        Button { open(entry) } label: {
                            HStack(spacing: ToolLayout.gap) {
                                Circle().fill(chart.color(for: entry)).frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Image(systemName: entry.isDirectory ? "folder" : "doc")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14)
                                    .accessibilityHidden(true)
                                Text(entry.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text(portion).foregroundStyle(.secondary)
                                Text(StorageFormat.size(entry.bytes))
                                    .frame(minWidth: 67, alignment: .trailing)
                            }
                            .font(.callout.monospacedDigit())
                            .padding(.horizontal, ToolLayout.gap)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.primary)
                        .help(entry.url.path)
                        .accessibilityLabel("\(entry.name), \(entry.isDirectory ? "dossier" : "fichier"), \(StorageFormat.size(entry.bytes)), \(portion)")
                    }
                }
            }
            .id(page.id)
            .accessibilityLabel("Éléments par taille")
        }
    }

    private func total(_ bytes: Int64, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(StorageFormat.size(bytes)).font(.title2.weight(.semibold).monospacedDigit())
            Text(caption).font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func open(_ entry: StorageEntry) {
        let source: StoragePage.Source = entry.isDirectory ? .folder(entry.url) : .file(entry)
        push(StoragePage(name: entry.name, source: source))
    }

    private func push(_ next: StoragePage) {
        previousPages.append(page)
        page = next
    }

    private func goBack() {
        if let previous = previousPages.popLast() { page = previous }
    }

    private func scan() async {
        guard case .folder(let directory) = page.source, page.snapshot == nil, !page.failed else { return }
        let id = page.id
        let worker = Task.detached(priority: .utility) { try StorageScan.scan(directory) }
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, page.id == id else { return }
        switch result {
        case .success(let snapshot): page.snapshot = snapshot
        case .failure: page.failed = true
        }
    }

    private func openAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct StoragePage: Identifiable {
    enum Source {
        case folder(URL)
        case file(StorageEntry)
        case other(ArraySlice<StorageEntry>)
    }

    let id = UUID()
    let name: String
    let source: Source
    var snapshot: StorageBreakdown?
    var failed = false

    static var root: Self { Self(name: "Volume de données", source: .folder(StorageScan.root)) }

    var locationLabel: String {
        switch source {
        case .folder(let url): url.path
        case .file(let entry): entry.url.path
        case .other: name
        }
    }
}

enum StorageFormat {
    private static let french = Locale(identifier: "fr_FR")

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(french))
    }

    static func portion(_ bytes: Int64, of total: Int64) -> String {
        let fraction = total > 0 ? Double(bytes) / Double(total) : 0
        if fraction > 0 && fraction < 0.01 { return "< 1 %" }
        return fraction.formatted(.percent.precision(.fractionLength(0)).locale(french))
    }
}
