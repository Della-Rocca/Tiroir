import SwiftUI

struct Dashboard: View {
    @ObservedObject var app: Tiroir

    var body: some View {
        ToolStack {
            VStack(alignment: .leading, spacing: ToolLayout.section) {
                Text("Actions rapides").font(.headline)
                Grid(horizontalSpacing: ToolLayout.gap, verticalSpacing: ToolLayout.section) {
                    GridRow {
                        action("Capturer une zone", .capture(.region))
                        action("Capturer une fenêtre", .capture(.window))
                    }
                    GridRow {
                        action("Copier du texte (OCR)", .capture(.text))
                        action("Prélever une couleur", .sample)
                    }
                }
            }

            VStack(spacing: ToolLayout.section) {
                CaffeineControl(caffeine: app.caffeine) { app.tool = .caffeine }
                Divider()
                HStack {
                    ControlLabel("Nettoyer le Mac", icon: "keyboard") {
                        Text("Clavier et clics bloqués pendant 2 min")
                    }
                    Spacer(minLength: ToolLayout.gap)
                    Button("Démarrer", action: app.startCleaning)
                        .accessibilityLabel("Démarrer le mode Nettoyage")
                        .help("Appuyez sur les deux touches Maj pour quitter avant la fin.")
                }
            }
            .padding(.top, ToolLayout.section)

            Spacer(minLength: 0)

            Activity(notebook: app.notebook, clipboard: app.clipboard, pocket: app.pocket) {
                app.tool = $0
            }
            .padding(.bottom, ToolLayout.gap)
        }
    }

    private func action(_ title: String, _ action: LaunchAction) -> some View {
        ToolAction(title: title, icon: action.symbol, height: ToolLayout.rowHeight) { app.perform(action) }
    }
}

private struct ControlLabel<Detail: View>: View {
    let title: String
    let icon: String
    let detail: Detail

    init(_ title: String, icon: String, @ViewBuilder detail: () -> Detail) {
        self.title = title
        self.icon = icon
        self.detail = detail()
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                detail.font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: ToolLayout.rowHeight, alignment: .leading)
    }
}

private struct CaffeineControl: View {
    @ObservedObject var caffeine: Caffeine
    let configure: () -> Void

    var body: some View {
        HStack {
            Button(action: configure) {
                ControlLabel("Caféine", icon: caffeine.active ? "cup.and.saucer.fill" : Tool.caffeine.icon) {
                    if let error = caffeine.error {
                        Text(error).fixedSize(horizontal: false, vertical: true)
                    } else if let start = caffeine.countdownTimelineStart {
                        TimelineView(.periodic(from: start, by: 1)) { _ in
                            Text(caffeine.sessionSummary).monospacedDigit()
                        }
                    } else {
                        Text(caffeine.sessionSummary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Régler Caféine")
            Toggle("Caféine", isOn: Binding(
                get: { caffeine.active },
                set: { if $0 { caffeine.startLastSession() } else { caffeine.stop() } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .help(caffeine.active ? "Rétablir la veille automatique" : "Relancer Caféine avec le dernier réglage")
        }
    }
}

private struct Activity: View {
    @ObservedObject var notebook: Notebook
    @ObservedObject var clipboard: ClipboardHistory
    @ObservedObject var pocket: Pocket
    let open: (Tool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            let count = notebook.pages.count(where: { $0.isStored || !$0.text.isEmpty })
            link(.notes, notebook.loadFailed ? "Erreur" : (count > 1 ? "\(count) notes" : "\(count) note"))
            Divider().frame(height: 14)
            let copies = clipboard.recent.count + clipboard.pins.count
            link(.clipboard, clipboard.accessBlocked ? "Accès bloqué" : (copies > 1 ? "\(copies) copies" : "\(copies) copie"))
            Divider().frame(height: 14)
            link(.pocket, "\(pocket.items.count) en poche")
        }
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .font(.callout.monospacedDigit())
        .lineLimit(1)
    }

    private func link(_ tool: Tool, _ detail: String) -> some View {
        Button { open(tool) } label: {
            Label(detail, systemImage: tool.icon)
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ouvrir \(tool.menuTitle)")
        .accessibilityLabel("\(tool.menuTitle), \(detail)")
    }
}
