import SwiftUI

struct Dashboard: View {
    @ObservedObject var app: Tiroir

    var body: some View {
        ToolStack {
            Text("Actions rapides").font(.headline)
            Grid(horizontalSpacing: ToolLayout.gap, verticalSpacing: ToolLayout.gap) {
                GridRow {
                    action("Capturer une zone", .capture(.region))
                    action("Capturer une fenêtre", .capture(.window))
                }
                GridRow {
                    action("Copier du texte (OCR)", .capture(.text))
                    action("Prélever une couleur", .sample)
                }
                GridRow {
                    ToolAction(title: "Mode Nettoyage", icon: "keyboard", alignment: .center, action: app.startCleaning)
                        .gridCellColumns(2)
                        .help("Bloquer le clavier et les clics pendant deux minutes. Appuyez sur les deux touches Maj pour quitter.")
                }
            }
            Spacer(minLength: 0)
            Activity(notebook: app.notebook, clipboard: app.clipboard, pocket: app.pocket,
                     caffeine: app.caffeine) { app.tool = $0 }
            Spacer(minLength: 0)
        }
    }

    private func action(_ title: String, _ action: LaunchAction) -> some View {
        ToolAction(title: title, icon: action.symbol) { app.perform(action) }
    }
}

private struct Activity: View {
    @ObservedObject var notebook: Notebook
    @ObservedObject var clipboard: ClipboardHistory
    @ObservedObject var pocket: Pocket
    @ObservedObject var caffeine: Caffeine
    let open: (Tool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            let count = notebook.pages.count
            let singleNote = notebook.pages.first?.text.isEmpty == true ? "Écrire une note" : "1 note"
            row(.notes, notebook.loadFailed ? "Lecture impossible" : (count > 1 ? "\(count) notes" : singleNote))
            Divider()
            row(.clipboard, clipboard.accessBlocked ? "Accès bloqué" : (clipboard.recording ? quantity(clipboard.recent.count) : "Historique désactivé"))
            Divider()
            row(.pocket, pocket.items.isEmpty ? "Déposer des fichiers" : quantity(pocket.items.count))
            Divider()
            row(.caffeine, caffeine.active ? (caffeine.keepsDisplayAwake ? "Écran allumé" : "Mac éveillé") : "Veille automatique")
        }
    }

    private func quantity(_ count: Int) -> String {
        count > 1 ? "\(count) éléments" : "\(count) élément"
    }

    private func row(_ tool: Tool, _ detail: String) -> some View {
        Button { open(tool) } label: {
            HStack {
                Label(tool.menuTitle, systemImage: tool.icon)
                Spacer()
                Text(detail).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(height: ToolLayout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
