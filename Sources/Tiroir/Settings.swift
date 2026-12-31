import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindow: NSWindowController, NSToolbarDelegate {
    private static let contentSize = NSSize(width: 540, height: 478)
    private static let tools = NSToolbarItem.Identifier("menu")
    private static let keys = NSToolbarItem.Identifier("shortcuts")
    private static let options = NSToolbarItem.Identifier("options")
    private static let updates = NSToolbarItem.Identifier("updates")
    private let preferences: MenuPreferences
    private let shortcuts: GlobalShortcuts
    private let updater: AppUpdater
    private let notebook: Notebook
    private let clipboard: ClipboardHistory

    init(updater: AppUpdater, preferences: MenuPreferences, shortcuts: GlobalShortcuts, notebook: Notebook, clipboard: ClipboardHistory) {
        self.updater = updater
        self.clipboard = clipboard
        self.notebook = notebook
        self.preferences = preferences
        self.shortcuts = shortcuts
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Réglages de Tiroir"
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "Tiroir.Settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        select(Self.tools)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.tools, Self.keys, Self.options, Self.updates] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let label: String
        let symbol: String
        switch id {
        case Self.tools: (label, symbol) = ("Barre des menus", "menubar.rectangle")
        case Self.keys: (label, symbol) = ("Raccourcis", "keyboard")
        case Self.options: (label, symbol) = ("Outils", "slider.horizontal.3")
        case Self.updates: (label, symbol) = ("Mises à jour", "arrow.clockwise")
        default: return nil
        }

        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self
        item.action = #selector(changePage(_:))
        return item
    }

    @objc private func changePage(_ sender: NSToolbarItem) { select(sender.itemIdentifier) }

    private func select(_ id: NSToolbarItem.Identifier) {
        guard let window else { return }
        window.makeFirstResponder(nil)
        window.toolbar?.selectedItemIdentifier = id
        switch id {
        case Self.tools:
            showPage(MenuSettings(preferences: preferences), in: window)
        case Self.keys:
            showPage(ShortcutSettings(shortcuts: shortcuts), in: window)
        case Self.options:
            showPage(ToolSettings(notebook: notebook, clipboard: clipboard), in: window)
        case Self.updates:
            showPage(UpdateSettings(updater: updater), in: window)
        default:
            break
        }
    }

    private func showPage<Page: View>(_ page: Page, in window: NSWindow) {
        let host = NSHostingController(rootView: page.frame(
            width: Self.contentSize.width, height: Self.contentSize.height
        ))
        host.sizingOptions = []
        host.view.frame.size = Self.contentSize
        window.contentViewController = host
        window.setContentSize(Self.contentSize)
    }
}

@MainActor
private struct UpdateSettings: View {
    @ObservedObject var updater: AppUpdater
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Version installée", value: updater.currentVersion)
                        Toggle("Mises à jour automatiques", isOn: $updater.automatic)
                        Text("Tiroir vérifie les mises à jour sur GitHub chaque jour. Il redémarre pour les installer quand vous ne l’utilisez pas.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let date = updater.lastCheck {
                            LabeledContent("Dernière vérification", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let version = updater.availableVersion {
                            LabeledContent("Version disponible", value: version)
                        }
                        if updater.busy || !updater.message.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                if updater.busy {
                                    ProgressView()
                                        .controlSize(.small)
                                        .accessibilityLabel("Mise à jour en cours de traitement")
                                }
                                if !updater.message.isEmpty {
                                    Text(updater.message)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }

                HStack(spacing: 8) {
                    Button("Rechercher les mises à jour", systemImage: "arrow.clockwise") {
                        updater.check()
                    }
                    if updater.availableVersion != nil {
                        Button("Mettre à jour", systemImage: "arrow.down.circle") {
                            confirming = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .disabled(updater.busy)

                if let repository = URL(string: "https://github.com/Della-Rocca/Tiroir") {
                    Link(destination: repository) {
                        Label("Tiroir sur GitHub", systemImage: "arrow.up.right")
                    }
                    .font(.callout)
                }
            }
            .padding(20)
        }
        .alert("Installer la mise à jour ?", isPresented: $confirming) {
            Button("Annuler", role: .cancel) {}
            Button("Mettre à jour", role: .destructive) {
                guard !updater.busy, updater.availableVersion != nil else { return }
                updater.install()
            }
        } message: {
            Text("Tiroir va redémarrer. Le contenu de Poche et les captures non enregistrées seront perdus.")
        }
    }
}

private struct MenuSettings: View {
    @ObservedObject var preferences: MenuPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                    GridRow {
                        Text("Outil").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Favori").gridColumnAlignment(.center)
                        Text("Icône séparée").gridColumnAlignment(.center)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    Divider()
                    ForEach(Tool.utilities, id: \.self) { tool in
                        GridRow {
                            Label(tool.menuTitle, systemImage: tool.icon)
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(.primary)
                            Toggle("Ajouter \(tool.menuTitle) aux favoris",
                                   isOn: includes(tool, in: $preferences.favorites))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                            MenuIconSwitch(title: "Afficher \(tool.menuTitle) dans la barre des menus",
                                           isOn: includes(tool, in: $preferences.icons))
                        }
                        .frame(minHeight: 22)
                    }
                    GridRow {
                        Label(PocketShelf.title, systemImage: PocketShelf.icon)
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        MenuIconSwitch(title: "Afficher le volet de dépôt dans la barre des menus",
                                       isOn: $preferences.shelfIcon)
                    }
                    .frame(minHeight: 22)
                }
                .padding(10)
            }
            HStack(spacing: 16) {
                Text("Les favoris apparaissent en haut de la barre latérale. Un clic droit sur une icône ouvre l’accueil.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Réinitialiser") {
                    preferences.favorites = []
                    preferences.icons = []
                    preferences.shelfIcon = false
                }
                .help("Retirer les favoris et les icônes séparées")
                .disabled(preferences.favorites.isEmpty && preferences.icons.isEmpty && !preferences.shelfIcon)
            }
        }
        .padding(20)
    }

    private func includes(_ tool: Tool, in selection: Binding<Set<Tool>>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue.contains(tool) }, set: { enabled in
            if enabled { selection.wrappedValue.insert(tool) }
            else { selection.wrappedValue.remove(tool) }
        })
    }
}

struct MenuIconSwitch: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .overlay {
                // Dessiner la pastille dès le premier rendu et laisser macOS gérer les interactions.
                track.allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    private var track: some View {
        Capsule()
            .fill(isOn ? Color.accentColor : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
            .overlay(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(.white)
                    .aspectRatio(1.6, contentMode: .fit)
                    .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
                    .padding(2)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isOn)
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var shortcuts: GlobalShortcuts
    @State private var failure: String?
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section("Accès rapide") { ForEach(LaunchAction.quick, content: row) }
                Section("Captures d’écran") { ForEach(LaunchAction.captures, content: row) }
                Section("Ouvrir un outil") { ForEach(LaunchAction.tools, content: row) }
            }
            .listStyle(.inset)
            .environment(\.defaultMinListRowHeight, 30)
            Divider()
            HStack(spacing: 16) {
                Text("Ces raccourcis fonctionnent aussi depuis les autres apps. Échap annule la saisie.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Suggestions…") { confirming = true }
                    .disabled(suggestions.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .alert("Ajouter ces raccourcis ?", isPresented: $confirming) {
            Button("Annuler", role: .cancel) {}
            Button("Ajouter") { apply(suggestions) }
        } message: {
            Text(suggestions.map { "\($1.displayString)   \($0.title)" }.joined(separator: "\n"))
        }
        .alert("Raccourci indisponible", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func row(_ action: LaunchAction) -> some View {
        let chord = shortcuts.chord(for: action.id)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Label(action.title, systemImage: action.symbol)
                if let problem = shortcuts.problem(for: action.id) {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            ShortcutRecorder(displayString: chord?.displayString, onRecordingChange: { recording in
                if recording { shortcuts.beginRecording() } else { shortcuts.endRecording() }
            }, onRecord: { code, flags in
                apply([(action, KeyChord(keyCode: code, modifiers: flags))])
            }, onClear: { apply([(action, nil)]) })
            .frame(width: 158, height: 26)
            .accessibilityLabel("Raccourci pour \(action.title)")
            Button("Retirer le raccourci de \(action.title)", systemImage: "xmark.circle.fill") {
                apply([(action, nil)])
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .help("Retirer le raccourci")
            .disabled(chord == nil)
            .opacity(chord == nil ? 0 : 1)
        }
    }

    private var suggestions: [(LaunchAction, KeyChord)] {
        let keys: [(LaunchAction, Int)] = [
            (.open(.dashboard), kVK_ANSI_T), (.open(.notes), kVK_ANSI_N), (.open(.clipboard), kVK_ANSI_V),
            (.capture(.region), kVK_ANSI_S), (.capture(.text), kVK_ANSI_O), (.sample, kVK_ANSI_C)
        ]
        return keys.compactMap { action, code in
            guard shortcuts.chord(for: action.id) == nil else { return nil }
            return (action, KeyChord(keyCode: UInt16(code), modifiers: [.control, .option]))
        }
    }

    private func apply(_ changes: [(LaunchAction, KeyChord?)]) {
        var errors: [String] = []
        for (action, chord) in changes {
            do {
                try shortcuts.set(chord, for: action.id)
            } catch GlobalShortcutError.duplicate {
                if let chord, let other = LaunchAction.all.first(where: { shortcuts.chord(for: $0.id) == chord }) {
                    errors.append("\(chord.displayString) est déjà attribué à « \(other.title) ».")
                } else {
                    errors.append(GlobalShortcutError.duplicate.localizedDescription)
                }
            } catch {
                errors.append("\(action.title)\n\(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { failure = errors.joined(separator: "\n\n") }
    }
}

struct CaptureDestinationSettings: View {
    @AppStorage("capture.destination") private var destination = "downloads"
    @AppStorage(OCRSettings.preciseKey) private var precise = false
    @AppStorage(OCRSettings.lineBreaksKey) private var lineBreaks = true

    var body: some View {
        Section("Capture d’écran") {
            Picker("Enregistrement rapide", selection: $destination) {
                Text("Téléchargements").tag("downloads")
                Text("Bureau").tag("desktop")
                Text("Images").tag("pictures")
            }
            Text("Dans l’éditeur, ⌘S enregistre l’image dans ce dossier.")
                .toolHint()
        }
        Section("Reconnaissance de texte (OCR)") {
            Picker("Lecture", selection: $precise) {
                Text("Rapide").tag(false)
                Text("Précise").tag(true)
            }
            .pickerStyle(.segmented)
            Toggle("Conserver les retours à la ligne", isOn: $lineBreaks)
        }
    }
}

struct ClipboardHistorySettings: View {
    @ObservedObject var clipboard: ClipboardHistory

    var body: some View {
        Section("Presse-papiers") {
            Toggle("Historique des copies", isOn: Binding(get: { clipboard.recording }, set: clipboard.setRecording))
            Picker("Durée de conservation", selection: Binding(get: { clipboard.retention }, set: clipboard.setRetention)) {
                ForEach(CopyRetention.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text("Les copies restent sur ce Mac. Réduire la durée retire aussitôt les copies trop anciennes. Les textes épinglés sont conservés.")
                .toolHint()
        }
    }
}

private struct ToolSettings: View {
    let notebook: Notebook
    let clipboard: ClipboardHistory
    @AppStorage("images.format") private var format = ImageFormat.webp.rawValue
    @AppStorage("images.quality") private var quality = 0.85
    @AppStorage("images.strip") private var strip = true
    @AppStorage("pdf.compress") private var compress = false

    var body: some View {
        Form {
            Section {
                LoginItemSetting()
                Button("Autorisations de Tiroir…", systemImage: "hand.raised") {
                    AccessWindow.shared.present()
                }
            }
            CaptureDestinationSettings()
            ClipboardHistorySettings(clipboard: clipboard)
            AppleNotesSettings(notebook: notebook)
            Section("Images au prochain lancement") {
                Picker("Format", selection: $format) {
                    ForEach(ImageFormat.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                }
                if format != ImageFormat.png.rawValue {
                    Slider(value: $quality, in: 0.05...1, step: 0.01) {
                        Text("Qualité \(Int((quality * 100).rounded())) %")
                    }
                }
                Toggle("Supprimer les métadonnées", isOn: $strip)
            }
            Section("PDF au prochain lancement") {
                Toggle("Sélectionner la compression par défaut", isOn: $compress)
            }
        }
        .formStyle(.grouped)
    }
}

struct LoginItemSetting: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?

    var body: some View {
        Toggle("Lancer Tiroir à l’ouverture de session", isOn: Binding(
            get: { status == .enabled || status == .requiresApproval },
            set: setEnabled
        ))
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        if status == .requiresApproval {
            Button("Autoriser Tiroir dans les réglages d’ouverture…") {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else if let error {
            Text(error).toolHint()
        }
    }

    private func refresh() {
        status = SMAppService.mainApp.status
    }

    private func setEnabled(_ enabled: Bool) {
        error = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "Impossible de modifier l’ouverture automatique. Vérifiez que Tiroir est installé dans Applications."
        }
        refresh()
    }
}
