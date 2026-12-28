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
                    Button(action: app.startCleaning) {
                        Label("Mode Nettoyage", systemImage: "keyboard")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .gridCellColumns(2)
                    .help("Bloquer le clavier et les clics pendant deux minutes. Appuyez sur les deux touches Maj pour quitter.")
                }
            }
            Activity(notebook: app.notebook, clipboard: app.clipboard, pocket: app.pocket,
                     caffeine: app.caffeine) { app.tool = $0 }
        }
    }

    private func action(_ title: String, _ action: LaunchAction) -> some View {
        ToolAction(title: title, icon: action.symbol, height: 33) { app.perform(action) }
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
            let count = notebook.pages.count(where: { $0.isStored || !$0.text.isEmpty })
            row(.notes, notebook.loadFailed ? "Lecture impossible" : (count == 1 ? "1 note" : "\(count) notes"))
            Divider()
            let copies = clipboard.recent.count + clipboard.pins.count
            row(.clipboard, clipboard.accessBlocked ? "Accès bloqué" : (copies == 1 ? "1 copie" : "\(copies) copies"))
            Divider()
            let files = pocket.items.count
            let hasLinks = pocket.items.contains { !$0.isFileURL }
            row(.pocket, hasLinks ? (files == 1 ? "1 lien" : "\(files) éléments") : (files == 1 ? "1 fichier" : "\(files) fichiers"))
            Divider()
            row(.caffeine, caffeine.active ? (caffeine.keepsDisplayAwake ? "Écran allumé" : "Mac éveillé") : "Veille automatique")
        }
    }

    private func row(_ tool: Tool, _ detail: String) -> some View {
        Button { open(tool) } label: {
            HStack {
                Label(tool.menuTitle, systemImage: tool.icon)
                Spacer()
                Text(detail).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(height: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
