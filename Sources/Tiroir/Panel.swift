import SwiftUI

enum Tool: String, CaseIterable {
    case notes = "Notes"
    case reminders = "Rappels"
    case capture = "Capture"
    case colors = "Couleurs"
    case dashboard = "Accueil"
    case clipboard = "Copies"
    case pocket = "Poche"
    case caffeine = "Caféine"
    case images = "Images"
    case pdf = "PDF"

    var icon: String {
        switch self {
        case .notes: "note.text"
        case .reminders: "checklist"
        case .capture: "viewfinder"
        case .colors: "eyedropper"
        case .dashboard: "house"
        case .clipboard: "doc.on.clipboard"
        case .pocket: "tray"
        case .caffeine: "cup.and.saucer"
        case .images: "photo.on.rectangle"
        case .pdf: "doc.richtext"
        }
    }

    var isFileWorkspace: Bool { self == .images || self == .pdf }

    var dropPrompt: String {
        switch self {
        case .images: "Ajouter les images"
        case .pdf: "Ajouter les PDF"
        default: "Ajouter à Poche"
        }
    }

    var dropTarget: Tool { self == .dashboard ? .pocket : self }

    var shortcut: String {
        String(((Self.allCases.firstIndex(of: self) ?? 0) + 1) % 10)
    }

    static func shortcut(for event: NSEvent) -> Tool? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command else { return nil }
        // Sur un clavier AZERTY les chiffres partagent les touches des signes de ponctuation.
        let key = event.charactersIgnoringModifiers
        let shifted = event.characters(byApplyingModifiers: .shift)
        return allCases.first { $0.shortcut == key || $0.shortcut == shifted }
    }
}

struct Panel: View {
    @ObservedObject var app: Tiroir
    @State private var noteReminderTitle: String?
    static let size = CGSize(width: 586, height: 492)

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(app: app, preferences: app.preferences)
                .frame(width: 154)
            Divider()
            VStack(alignment: .leading, spacing: ToolLayout.section) {
                HStack {
                    Text(app.tool == .dashboard ? "Tableau de bord" : app.tool.menuTitle)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Toggle(isOn: $app.pinned) {
                        Label("Garder ouvert", systemImage: app.pinned ? "pin.fill" : "pin")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help(app.pinned ? "Fermer le panneau en cliquant ailleurs" : "Garder le panneau ouvert")
                }
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .overlay {
                        if app.dragging {
                            ZStack {
                                Rectangle().fill(.regularMaterial)
                                Label(app.tool.dropPrompt,
                                      systemImage: "tray.and.arrow.down").font(.headline)
                            }
                            .overlay { Rectangle().strokeBorder(.tint, lineWidth: 2) }
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(.horizontal, ToolLayout.inset)
            .padding(.top, 14)
            .padding(.bottom, 8)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    HStack {
                        if app.visible { StatsView() }
                        Spacer()
                        Button("Quitter Tiroir", systemImage: "power") { NSApp.terminate(nil) }
                            .labelStyle(.iconOnly)
                            .help("Quitter Tiroir (⌘Q)")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, ToolLayout.inset)
                    .frame(height: 34)
                }
            }
            .background(.background)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }

    @ViewBuilder private var content: some View {
        // Garder les brouillons, mais suspendre les listes et aperçus hors écran.
        switch app.tool {
        case .images, .pdf, .dashboard, .pocket, .capture, .clipboard:
            if app.visible { toolContent }
        default: toolContent
        }
    }

    @ViewBuilder private var toolContent: some View {
        switch app.tool {
        case .notes: NotesView(notebook: app.notebook, visible: app.visible) { title in
            noteReminderTitle = title
            app.tool = .reminders
        }
        case .reminders: RemindersView(visible: app.visible, noteTitle: $noteReminderTitle)
        case .capture: CaptureView(captures: app.captures, take: app.capture)
        case .colors: ColorsView(sample: app.sample, backgroundSampleRequest: app.backgroundSampleRequest)
        case .clipboard:
            ClipboardView(history: app.clipboard, visible: app.visible, didCopy: app.didCopy)
        case .pocket:
            PocketView(pocket: app.pocket, choose: app.chooseInputs, send: app.send)
        case .caffeine:
            CaffeineView(caffeine: app.caffeine, visible: app.visible)
        case .images:
            ImagesView(app: app, batch: app.images, settings: $app.imageSettings)
        case .pdf:
            PDFToolsView(app: app, batch: app.pdf, operation: $app.pdfOperation)
        case .dashboard:
            Dashboard(app: app)
        }
    }
}

private struct Sidebar: View {
    @ObservedObject var app: Tiroir
    @ObservedObject var preferences: MenuPreferences

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding<Tool?>(get: { app.tool }, set: { if let tool = $0 { app.tool = tool } })) {
                row(.dashboard)
                ForEach(preferences.groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.tools, id: \.self) { row($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .id(preferences.favorites)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 25)
            .accessibilityLabel("Outils")
            HStack {
                Button("Réglages…", systemImage: "gearshape", action: app.showSettings)
                    .help("Réglages de Tiroir (⌘,)")
                Spacer()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private func row(_ item: Tool) -> some View {
        Label(item == .clipboard ? item.menuTitle : item.rawValue, systemImage: item.icon)
            .tag(item)
            .help("\(item.menuTitle) (⌘\(item.shortcut))")
    }
}
