import SwiftUI

extension MarkTool {
    var info: (title: String, icon: String, key: String) {
        switch self {
        case .select: ("Sélection", "cursorarrow", "v")
        case .arrow: ("Flèche", "arrow.down.right", "a")
        case .text: ("Texte", "textformat", "t")
        case .measure: ("Mesure", "ruler", "m")
        case .rectangle: ("Rectangle", "rectangle", "r")
        case .blur: ("Flou", "drop.halffull", "b")
        case .pen: ("Crayon", "pencil", "p")
        case .number: ("Numérotation", "1.circle", "n")
        case .ellipse: ("Ellipse", "oval", "o")
        case .line: ("Trait", "line.diagonal", "l")
        case .highlight: ("Surligneur", "highlighter", "h")
        case .pixelate: ("Pixellisation", "square.grid.3x3.fill", "x")
        case .cover: ("Masque opaque", "rectangle.fill", "k")
        case .crop: ("Recadrage", "crop", "c")
        }
    }

    var shortcut: String { info.key }

    var hint: String {
        switch self {
        case .select: "Sélectionnez une annotation. Espace + glisser pour déplacer l’image."
        case .number: "Cliquez pour ajouter un numéro."
        case .text: "Cliquez pour écrire. Entrée pour valider."
        case .measure: "Tracez une mesure en pixels."
        case .crop: "Tracez la zone à conserver. ⌘Z annule le recadrage."
        case .blur, .pixelate: "Pour masquer une donnée sensible, utilisez le masque opaque."
        default: "Faites glisser sur l’image."
        }
    }
}

struct ShotEditorView: View {
    @ObservedObject var editor: ShotEditor

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 920
            VStack(spacing: 0) {
                EditorSurface(editor: editor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                if compact {
                    ShotReadout(editor: editor, compact: true)
                        .padding(.horizontal, 15)
                        .padding(.top, 8)
                }
                ShotInspector(editor: editor)
            }
            .toolbar { ShotToolbar(editor: editor, compact: compact) }
        }
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }
}

private struct ShotToolbar: ToolbarContent {
    @ObservedObject var editor: ShotEditor
    let compact: Bool
    private let mainTools: [MarkTool] = [.select, .arrow, .text, .measure, .rectangle, .blur, .pen, .number]
    private let moreTools: [MarkTool] = [.ellipse, .line, .highlight, .pixelate, .cover, .crop]

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Copier l’image", systemImage: "doc.on.doc", action: editor.copyPNG)
                .help("Copier l’image (⌘C)")
            Button("Enregistrer", systemImage: "square.and.arrow.down", action: editor.save)
                .help("Enregistrer en PNG (⌘S)")
            Button("Épingler", systemImage: "pin", action: editor.pin)
                .help("Épingler au-dessus des fenêtres")
        }
        if !compact {
            ToolbarItem {
                ShotDragHandle(png: editor.output)
                    .fixedSize()
            }
        }
        ToolbarItem {
            Picker("Outil", selection: Binding(get: { editor.tool }, set: editor.choose)) {
                ForEach(mainTools, id: \.self) { tool in
                    Label(tool.info.title, systemImage: tool.info.icon)
                        .help("\(tool.info.title) (\(tool.shortcut.uppercased()))")
                        .tag(tool)
                }
                if moreTools.contains(editor.tool) {
                    Label(editor.tool.info.title, systemImage: editor.tool.info.icon)
                        .tag(editor.tool)
                }
            }
            .labelsHidden()
            .labelStyle(.iconOnly)
            .pickerStyle(.segmented)
            .fixedSize()
        }
        ToolbarItem {
            Menu("Autres outils et actions", systemImage: "ellipsis.circle") {
                ForEach(moreTools, id: \.self) { tool in
                    Button { editor.choose(tool) } label: {
                        Label("\(tool.info.title) (\(tool.shortcut.uppercased()))", systemImage: tool.info.icon)
                    }
                }
                Divider()
                Button("Enregistrer sous…", systemImage: "square.and.arrow.down", action: editor.saveAs)
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Copier le texte (OCR)", systemImage: "text.viewfinder", action: editor.recognize)
                    .disabled(editor.reading)
                Button("Ajouter à Poche", systemImage: "tray.and.arrow.down", action: editor.pocket)
                    .disabled(editor.toPocket == nil)
                Divider()
                Button("Dupliquer l’annotation", systemImage: "plus.square.on.square", action: editor.duplicate)
                    .disabled(editor.selected == nil)
                Button("Revenir à l’original", systemImage: "arrow.counterclockwise", action: editor.reset)
                    .disabled(editor.state.marks.isEmpty && editor.state.crop == editor.renderer.bounds)
            }
            .menuIndicator(.hidden)
            .help("Autres outils et actions")
        }
        if !compact {
            ToolbarItem {
                ShotReadout(editor: editor, compact: false)
                    .fixedSize()
            }
        }
    }
}

private struct ShotReadout: View {
    @ObservedObject var editor: ShotEditor
    let compact: Bool

    var body: some View {
        HStack(spacing: 12) {
            if compact {
                ShotDragHandle(png: editor.output)
                    .fixedSize()
            }
            Button(action: editor.copyColor) {
                HStack(spacing: 6) {
                    if let hex = editor.sample, let color = HexColor(hex: hex) {
                        Circle().fill(color.swiftUIColor)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.separator))
                    } else {
                        Image(systemName: "eyedropper")
                    }
                    metric(editor.sample ?? "Couleur", "Tab pour copier")
                }
            }
            .disabled(editor.sample == nil)
            .help("Survolez l’image puis appuyez sur Tab pour copier la couleur d’origine")
            .accessibilityLabel("Copier la couleur sous le pointeur")
            if compact { Spacer() }
            let size = editor.state.crop.size
            metric("\(Int(size.width)) × \(Int(size.height)) px", "Dimensions")
                .help("Dimensions du fichier exporté")
            if compact { Spacer() }
            Menu {
                Button("Ajuster à la fenêtre") { editor.canvas?.fit(whole: true) }
                Button("Ajustement automatique") { editor.canvas?.fit() }
                Divider()
                ForEach([25, 50, 75, 100, 150, 200, 400, 800], id: \.self) { value in
                    Button("\(value) %") { editor.canvas?.zoom(by: CGFloat(value) / (100 * editor.zoom)) }
                }
            } label: {
                metric("\(max(1, Int((editor.zoom * 100).rounded()))) %", "Zoom")
            }
            .fixedSize()
            .help("Changer le zoom (⌘+, ⌘−, ⌘0)")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.callout.monospacedDigit())
            if !compact { Text(label).font(.caption).foregroundStyle(.secondary) }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct ShotHint: View {
    @ObservedObject var editor: ShotEditor

    var body: some View {
        let tool = editor.effectiveTool
        let message = editor.notice ?? (editor.reading ? "Lecture du texte…" : tool.hint)
        if editor.reading { ProgressView().controlSize(.small) }
        ViewThatFits(in: .horizontal) {
            Text(message).fixedSize()
            if editor.notice != nil || editor.reading {
                Text(message).lineLimit(2)
            } else {
                Text(tool.info.title)
            }
        }
        .font(.callout).foregroundStyle(.secondary).help(message)
    }
}

private struct ShotInspector: View {
    @ObservedObject var editor: ShotEditor
    private var tool: MarkTool { editor.effectiveTool }
    private let swatches = ["#F53B2E", "#FFB522", "#38CA78", "#2893FC", "#9E75FF", "#FFFFFF", "#000000"]

    var body: some View {
        HStack(spacing: 10) {
            Button(action: editor.undo) {
                Label("Annuler", systemImage: "arrow.uturn.backward")
            }.disabled(!editor.history.canUndo).help("Annuler (⌘Z)")
            Button(action: editor.redo) {
                Label("Rétablir", systemImage: "arrow.uturn.forward")
            }.disabled(!editor.history.canRedo).help("Rétablir (⇧⌘Z)")
            Divider().frame(height: 19)
            if tool != .select && tool != .crop {
                if !tool.isFilter { palette }
                options
            }
            if editor.selected != nil {
                Button(action: editor.deleteSelection) {
                    Label("Supprimer", systemImage: "trash")
                }.help("Supprimer l’annotation")
            }
            Spacer(minLength: 0)
            ShotHint(editor: editor)
            Button("Terminé", action: editor.close).buttonStyle(.borderedProminent)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    private func applyColor(_ value: NSColor) {
        editor.color = value
        editor.setStyle { $0.color = value }
    }

    private var palette: some View {
        HStack(spacing: 6) {
            ForEach(swatches, id: \.self) { hex in
                let color = HexColor(hex: hex)!.swiftUIColor
                Button { applyColor(NSColor(color)) } label: {
                    Circle().fill(color).frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(.separator))
                        .overlay {
                            if HexColor(editor.color)?.hex == hex {
                                Circle().stroke(.primary, lineWidth: 1.5).padding(-2)
                            }
                        }
                }
                .buttonStyle(.plain).help(hex).accessibilityLabel("Couleur \(hex)")
            }
            ColorPicker("Couleur personnalisée", selection: Binding(
                get: { Color(nsColor: editor.color) }, set: { applyColor(NSColor($0)) }
            ), supportsOpacity: false).labelsHidden().fixedSize()
        }.fixedSize()
    }

    @ViewBuilder private var options: some View {
        if tool == .text || tool == .number || tool == .measure {
            Picker("Taille", selection: Binding(
                get: { editor.fontSize }, set: { value in
                    editor.fontSize = value
                    editor.setStyle { $0.fontSize = value }
                }
            )) {
                ForEach([12, 16, 20, 22, 24, 28, 32, 40, 48, 64, 80, 96], id: \.self) {
                    Text("\($0) px").tag(CGFloat($0))
                }
            }.labelsHidden().fixedSize().help("Taille du texte")
        } else if tool != .cover && tool != .highlight {
            let filter = tool.isFilter
            Picker(filter ? "Intensité" : "Épaisseur", selection: Binding(
                get: { filter ? editor.filterStrength : editor.width }, set: { value in
                    if filter { editor.filterStrength = value }
                    else { editor.width = value }
                    editor.setStyle { $0.width = value }
                }
            )) {
                ForEach([1, 2, 3, 5, 8, 12, 16, 24], id: \.self) {
                    Text(filter ? "Intensité \($0)" : "\($0) px").tag(CGFloat($0))
                }
            }.labelsHidden().fixedSize().help(filter ? "Intensité du filtre" : "Épaisseur du trait")
        }
        if tool == .rectangle || tool == .ellipse {
            Toggle("Remplir", isOn: Binding(get: { editor.filled }, set: { value in
                editor.filled = value
                editor.setStyle { $0.filled = value }
            })).toggleStyle(.checkbox).fixedSize()
        }
    }
}
