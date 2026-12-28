import SwiftUI

struct MenuSectionView: View {
    @ObservedObject var section: MenuSection

    var body: some View {
        ToolStack {
            HStack {
                Text("Afficher le chevron").font(.headline)
                Spacer()
                Toggle("Afficher le chevron", isOn: Binding(
                    get: { section.state != .disabled },
                    set: section.setEnabled
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            .frame(minHeight: 28)
            Divider()
            switch section.state {
            case .disabled:
                ToolPlaceholder(icon: "menubar.rectangle", title: "Regrouper des icônes",
                                detail: "Activez le chevron pour masquer les icônes de votre choix et les réafficher en un clic.")
            case .collapsed:
                ToolPlaceholder(icon: "chevron.left", title: "Barre repliée",
                                detail: "Dépliez la barre pour choisir les icônes à masquer.") {
                    Button("Déplier", action: section.toggle)
                }
            case .expanded:
                MenuIconGroups(section: section)
            }
        }
    }
}

private struct MenuIconGroups: View {
    @ObservedObject var section: MenuSection
    @State private var refresh = 0
    @State private var allowed = CGPreflightScreenCaptureAccess()
    @State private var canMove = AXIsProcessTrusted()
    @State private var icons: [MenuIcon]?
    @State private var message: String?
    @State private var moving = false
    @State private var localMonitor: Any?
    @State private var globalMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: ToolLayout.section) {
            Text("Dans la barre du Mac, maintenez ⌘ et glissez les icônes à masquer à gauche du trait. Les autres restent à droite.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = section.notice {
                Text(notice).toolHint()
            }
            if !allowed {
                ToolPlaceholder(icon: "eye", title: "Aperçu des icônes",
                                detail: "Autorisez l’enregistrement de l’écran pour voir les deux groupes ici. Le chevron fonctionne sans cet accès.") {
                    Button("Autoriser l’aperçu", action: requestAccess)
                }
            } else if let icons, !icons.isEmpty {
                group("À masquer", icons: icons.filter(\.hiddenWhenCollapsed))
                group("Toujours visibles", icons: icons.filter { !$0.hiddenWhenCollapsed })
                if canMove {
                    Text("Cliquez sur une icône pour la changer de groupe.").toolHint()
                } else {
                    Button("Autoriser le déplacement depuis Tiroir…") {
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        canMove = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help("Ouvrir les réglages d’accessibilité de macOS")
                }
            } else if message == nil {
                ProgressView("Lecture des icônes…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let message { Text(message).toolHint() }
            Spacer(minLength: 0)
            HStack {
                if allowed {
                    Button("Actualiser", systemImage: "arrow.clockwise") { refresh += 1 }
                        .buttonStyle(.borderless)
                }
                Spacer()
                Button("Replier", action: section.toggle)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.bottom, 6)
        .disabled(moving)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            allowed = CGPreflightScreenCaptureAccess()
            canMove = AXIsProcessTrusted()
            if !moving { refresh += 1 }
        }
        .onAppear {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
                refreshAfterDrag()
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                refreshAfterDrag()
                return event
            }
        }
        .onDisappear {
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            localMonitor = nil
            globalMonitor = nil
        }
        .task(id: refresh) { await load() }
    }

    private func refreshAfterDrag() {
        guard allowed, !moving, let layout = section.layout,
              let primary = NSScreen.screens.first else { return }
        let point = NSEvent.mouseLocation
        let bar = CGRect(x: layout.screen.minX, y: primary.frame.maxY - layout.divider.maxY,
                         width: layout.screen.width, height: layout.divider.height)
        if bar.contains(point) { refresh += 1 }
    }

    private func load(after move: MenuIcon? = nil) async {
        guard allowed else { return }
        message = nil
        do {
            try await Task.sleep(for: .milliseconds(500))
            guard let layout = section.layout else {
                icons = nil
                message = "Repérez le trait et le chevron dans la barre du Mac, puis actualisez l’aperçu."
                return
            }
            let results = try await MenuIcon.read(in: layout)
            try Task.checkCancellation()
            icons = results
            if results.isEmpty {
                message = "Aucune icône détectée. Vous pouvez les déplacer dans la barre du Mac."
            } else if let move, !results.contains(where: {
                $0.id == move.id && $0.hiddenWhenCollapsed != move.hiddenWhenCollapsed
            }) {
                message = "L’icône n’a pas changé de groupe. Essayez avec ⌘ dans la barre du Mac."
            }
        } catch {
            if !Task.isCancelled {
                icons = nil
                message = "Aperçu indisponible. Actualisez pour réessayer."
            }
        }
    }

    private func move(_ icon: MenuIcon) {
        guard let layout = section.layout, !moving else { return }
        moving = true
        Task {
            defer { moving = false }
            guard await icon.move(across: layout) else {
                message = "Déplacement indisponible. Actualisez l’aperçu ou utilisez ⌘ dans la barre du Mac."
                return
            }
            await load(after: icon)
        }
    }

    private func group(_ title: String, icons: [MenuIcon]) -> some View {
        VStack(alignment: .leading, spacing: ToolLayout.gap) {
            Text(title).font(.headline)
            if icons.isEmpty {
                Text("Aucune icône")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(icons) { icon in
                            let image = Image(nsImage: icon.image)
                            if icon.movable && canMove {
                                let label = icon.hiddenWhenCollapsed ? "Toujours afficher \(icon.title)" : "Masquer \(icon.title)"
                                Button { move(icon) } label: { image.contentShape(Rectangle()) }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(label)
                                    .help(label)
                            } else {
                                image.accessibilityLabel(icon.title).help(icon.title)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 46)
                }
                .background(Color(white: 0.44), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func requestAccess() {
        allowed = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        refresh += 1
        if !allowed, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
