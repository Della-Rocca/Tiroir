import SwiftUI

struct PocketShelfView: View {
    let pocket: Pocket
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let items: [URL]
    let targeted: Bool
    let fold: () -> Void
    let remove: (URL) -> Void

    static let rowHeight: CGFloat = 44
    static let visibleRowLimit = 4
    static let headerHeight: CGFloat = 92
    static func height(for count: Int) -> CGFloat {
        headerHeight + rowHeight * CGFloat(min(count, visibleRowLimit))
    }

    private var listHeight: CGFloat {
        Self.height(for: items.count) - Self.headerHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !items.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items, id: \.self) { url in
                            row(url)
                        }
                    }
                }
                .transition(reduceMotion ? .identity : .opacity)
                .scrollDisabled(items.count <= Self.visibleRowLimit)
                .frame(height: listHeight)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .frame(width: 360, height: Self.height(for: items.count))
        .background(.regularMaterial)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: items)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: targeted)
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: targeted ? "tray.and.arrow.down.fill" : "tray")
                .font(.title2)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(items.isEmpty ? "Déposer ici" : (items.count == 1 ? "1 élément" : "\(items.count) éléments"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                if targeted {
                    Text("Relâchez pour déposer")
                        .font(.caption)
                } else if items.count > 1 {
                    Label("Glisser tout le lot", systemImage: "square.on.square")
                        .font(.caption)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        .overlay { PocketDragSource(urls: items) }
                        .help("Glisser tous les éléments vers une autre app")
                } else {
                    Text(items.isEmpty ? "Fichier, dossier ou lien" : "Cliquez pour copier ou glissez")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)

            if !items.isEmpty {
                Button("Ranger dans Poche", systemImage: "tray.and.arrow.down", action: fold)
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .help("Ranger dans Poche et fermer le volet")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Self.headerHeight)
        .background(targeted ? Color.accentColor.opacity(0.13) : Color.clear)
    }

    private func row(_ url: URL) -> some View {
        PocketRow(pocket: pocket, url: url) {
            HStack(spacing: 9) {
                if url.isFileURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "link")
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
                Text(verbatim: url.pocketLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .frame(height: Self.rowHeight)
        } actions: {
            EmptyView()
        } remove: {
            RemoveButton(label: "Retirer \(url.pocketLabel)") { remove(url) }
        }
        .padding(.horizontal, 16)
    }
}
