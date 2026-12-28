import SwiftUI

struct PocketShelfView: View {
    let pocket: Pocket
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let items: [URL]
    let targeted: Bool
    let fold: () -> Void
    let clear: () -> Void
    let remove: (URL) -> Void
    let close: () -> Void
    let move: () -> Void

    static let size = CGSize(width: 216, height: 216)
    private static let rowHeight: CGFloat = 30
    private static let visibleRowLimit = 3

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if items.isEmpty {
                dropPrompt
            } else {
                stack
                actions
                list
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .background(.regularMaterial)
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: items)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: targeted)
        .ignoresSafeArea()
    }

    private var toolbar: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 56, height: 26)
            .overlay { ShelfMoveHandle(move: move) }
            .help("Déplacer le volet")
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if !items.isEmpty {
                    Button("Tout vider", action: clear)
                        .buttonStyle(.borderless)
                        .font(.callout)
                        .help("Retirer tous les éléments du volet sans supprimer les originaux")
                        .padding(.leading, 12)
                }
            }
            .overlay(alignment: .trailing) {
                Button("Fermer le volet", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .padding(.trailing, 5)
            }
    }

    private var dropPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: targeted ? "tray.and.arrow.down.fill" : "tray")
                .font(.system(size: 29))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)
            Text(targeted ? "Relâchez pour déposer" : "Déposer ici")
                .font(.headline)
            Text("Fichier, dossier ou lien")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var stack: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.offset) { index, url in
                    fileIcon(url, size: 40)
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .rotationEffect(.degrees([0, -14, 14][index]))
                        .offset(x: [0, -16, 16][index], y: index == 0 ? 2 : -2)
                }
            }
            .frame(width: 88, height: 47)
            Text(targeted ? "Relâchez pour déposer" : items.count == 1 ? "Glisser l’élément" : "Glisser le lot")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 144, height: 66)
        .overlay { PocketDragSource(urls: items) }
        .help("Glisser vers une autre app")
    }

    private var actions: some View {
        HStack(spacing: ToolLayout.gap) {
            Text(items.count == 1 ? "1 élément" : "\(items.count) éléments")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Vers Poche", action: fold)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Ranger dans Poche et fermer le volet")
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.self) { url in
                    row(url)
                }
            }
        }
        .scrollDisabled(items.count <= Self.visibleRowLimit)
        .overlay(alignment: .top) { Divider() }
    }

    private func row(_ url: URL) -> some View {
        PocketRow(pocket: pocket, url: url) {
            HStack(spacing: ToolLayout.gap) {
                fileIcon(url, size: 18)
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
        .padding(.horizontal, 12)
    }

    private func fileIcon(_ url: URL, size: CGFloat) -> some View {
        Group {
            if url.isFileURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
            } else {
                Image(systemName: "link").font(.system(size: size * 0.65))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct ShelfMoveHandle: NSViewRepresentable {
    let move: () -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.setAccessibilityLabel("Déplacer le volet")
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.move = move
    }

    final class HandleView: NSView {
        var move: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            move?()
            window.performDrag(with: event)
        }
    }
}
