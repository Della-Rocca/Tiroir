import SwiftUI

struct MenuSectionView: View {
    @ObservedObject var section: MenuSection
    @State private var allowed = CGPreflightScreenCaptureAccess()
    @State private var canMove = AXIsProcessTrusted()
    @State private var globalMonitor: Any?
    @State private var localMonitor: Any?
    @State private var wasCollapsed = false

    var body: some View {
        ToolStack {
            HStack {
                Toggle("Afficher le chevron", isOn: Binding(
                    get: { section.state != .disabled },
                    set: section.setEnabled
                ))
                .toggleStyle(.switch)
                .disabled(section.busy)
                Spacer()
                if section.state == .expanded, allowed {
                    if section.loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Lecture des icônes")
                    }
                    Button("Actualiser", systemImage: "arrow.clockwise", action: section.refresh)
                        .labelStyle(.iconOnly)
                        .disabled(section.busy || section.loading)
                        .help("Actualiser les icônes")
                }
            }
            .frame(minHeight: 28)
            Divider()
            switch section.state {
            case .disabled:
                ToolPlaceholder(icon: "menubar.rectangle", title: "Organiser les icônes du Mac",
                                detail: "Activez le chevron pour choisir les icônes à garder en haut, à placer dans la mini-barre ou à masquer.")
            case .collapsed:
                ToolPlaceholder(icon: "chevron.down", title: "Barre repliée",
                                detail: "Survolez le chevron pour ouvrir la mini-barre. Un clic droit permet de modifier les groupes.") {
                    Button("Modifier les groupes", action: section.edit)
                    if allowed { Button("Afficher la mini-barre", action: section.showStrip) }
                }
            case .expanded:
                if allowed {
                    IconGroups(icons: section.icons, hiddenKeys: section.hiddenKeys, move: section.move)
                        .disabled(section.busy)
                } else {
                    ToolPlaceholder(icon: "eye", title: "Voir les icônes des autres apps",
                                    detail: "Autorisez l’enregistrement de l’écran pour afficher les icônes ici. Les aperçus restent en mémoire.") {
                        Button("Autoriser l’aperçu", action: requestAccess)
                    }
                }
                if let notice = section.notice {
                    Text(notice).font(.callout).foregroundStyle(.secondary)
                } else if !allowed || !canMove {
                    Text("Avec ⌘, faites glisser les icônes à gauche du chevron pour les replier.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    if section.busy {
                        ProgressView("Déplacement…").controlSize(.small)
                    } else if !canMove && allowed {
                        Button("Autoriser le déplacement…") {
                            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                            canMove = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                        }
                        .buttonStyle(.link)
                        .help("Ouvrir les réglages d’accessibilité de macOS")
                    }
                    Spacer()
                    Button("Replier", action: section.toggle)
                        .buttonStyle(.borderedProminent)
                        .disabled(section.busy)
                }
            }
        }
        .onAppear {
            wasCollapsed = section.state == .collapsed
            section.edit()
            refresh()
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
                refreshAfterDrag()
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                refreshAfterDrag()
                return event
            }
        }
        .onChange(of: section.state) { _, state in
            if state == .expanded { refresh() }
            if state == .collapsed { wasCollapsed = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onDisappear {
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            localMonitor = nil
            globalMonitor = nil
            if section.state == .expanded, wasCollapsed || section.busy || section.loading || section.icons.contains(where: \.hiddenWhenCollapsed) {
                section.toggle()
            }
        }
    }

    private func refreshAfterDrag() {
        guard let layout = section.layout, let primary = NSScreen.screens.first else { return }
        let bar = CGRect(x: layout.screen.minX, y: primary.frame.maxY - layout.divider.maxY,
                         width: layout.screen.width, height: layout.divider.height)
        if bar.contains(NSEvent.mouseLocation) { section.refresh() }
    }

    private func refresh() {
        allowed = CGPreflightScreenCaptureAccess()
        canMove = AXIsProcessTrusted()
        section.refresh()
    }

    private func requestAccess() {
        allowed = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        if allowed { section.refresh() }
        else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct IconGroups: View {
    let icons: [MenuIcon]
    let hiddenKeys: Set<String>
    let move: (MenuIcon, MenuIconGroup, Int?) -> Void
    @State private var selectedID: CGWindowID?
    @Namespace private var editor
    @GestureState private var drag: (icon: MenuIcon, point: CGPoint)?
    @State private var rows: [MenuIconGroup: CGRect] = [:]
    @State private var frames: [CGWindowID: CGRect] = [:]

    private var target: MenuIconGroup? {
        guard let drag else { return nil }
        return group(at: drag.point)
    }

    private func group(at point: CGPoint) -> MenuIconGroup? {
        MenuIconGroup.allCases.first { rows[$0]?.insetBy(dx: 0, dy: -4).contains(point) == true }
    }

    private func insertion(for icon: MenuIcon, at point: CGPoint, in group: MenuIconGroup) -> (rank: Int, x: CGFloat) {
        let others = icons.filter { $0.id != icon.id && $0.group(hiddenKeys: hiddenKeys) == group }
        let positions = others.compactMap { frames[$0.id] }
        let end = group == .visible ? (others.lastIndex(where: { $0.movable }).map { $0 + 1 } ?? 0) : others.count
        let rank = min(end, positions.prefix { $0.midX < point.x }.count)
        let bounds = rows[group] ?? .zero
        let x = rank < positions.count ? positions[rank].minX - 1 : (positions.last?.maxX ?? bounds.minX + 4) + 1
        return (rank, max(bounds.minX + 5, min(x, bounds.maxX - 5)))
    }

    private var selected: MenuIcon? { icons.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let selected {
                Text("Déplacer « \(selected.title) »").lineLimit(1)
            } else {
                Text("Glissez une icône pour la déplacer ou cliquez dessus.")
                    .foregroundStyle(.secondary)
            }
            ForEach(MenuIconGroup.allCases, id: \.self) { group in
                row(group, icons: icons.filter { $0.group(hiddenKeys: hiddenKeys) == group })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: editor)
        .overlay(alignment: .topLeading) {
            if let drag {
                if let target, let bounds = rows[target] {
                    let slot = insertion(for: drag.icon, at: drag.point, in: target)
                    Capsule().fill(.tint).frame(width: 3, height: 32)
                        .position(x: slot.x, y: bounds.maxY - 22)
                        .allowsHitTesting(false)
                }
                MenuIconImage(icon: drag.icon)
                    .padding(3)
                    .background(Color(white: 0.32), in: RoundedRectangle(cornerRadius: 8))
                    .shadow(radius: 3, y: 1)
                    .position(drag.point)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func row(_ group: MenuIconGroup, icons: [MenuIcon]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(group.rawValue).font(.headline)
                Spacer()
                if let selected, selected.group(hiddenKeys: hiddenKeys) != group {
                    Button("Placer ici") { assign(selected, to: group, at: nil) }
                        .buttonStyle(.link)
                        .accessibilityLabel("Déplacer \(selected.title) dans le groupe \(group.rawValue)")
                }
            }
            .frame(height: 18)
            ZStack {
                if icons.isEmpty {
                    Text("Déposer ici").font(.callout).foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 2) {
                            ForEach(icons) { icon in
                                tile(icon)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(editor)) } action: {
                                        frames[icon.id] = $0
                                    }
                            }
                        }
                        .padding(.horizontal, 5)
                        .frame(height: 44)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background(icons.isEmpty ? Color.secondary.opacity(0.10) : Color(white: 0.43),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(.tint, lineWidth: target == group ? 2 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(editor)) } action: {
            rows[group] = $0
        }
    }

    @ViewBuilder private func tile(_ icon: MenuIcon) -> some View {
        if icon.movable {
            Button { selectedID = selectedID == icon.id ? nil : icon.id } label: {
                MenuIconImage(icon: icon)
                    .background(selectedID == icon.id ? Color.accentColor : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .opacity(drag?.icon.id == icon.id ? 0.3 : 1)
            .simultaneousGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(editor))
                    .updating($drag) { value, state, _ in state = (icon, value.location) }
                    .onEnded { value in
                        guard let group = group(at: value.location) else { return }
                        let slot = insertion(for: icon, at: value.location, in: group)
                        assign(icon, to: group, at: slot.rank)
                    }
            )
            .help(icon.title)
            .accessibilityLabel(icon.title)
            .accessibilityAddTraits(selectedID == icon.id ? .isSelected : [])
        } else {
            MenuIconImage(icon: icon)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.white)
                }
                .help("\(icon.title) est fixe dans macOS")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(icon.title), icône fixe")
        }
    }

    private func assign(_ icon: MenuIcon, to group: MenuIconGroup, at index: Int?) {
        selectedID = nil
        move(icon, group, index)
    }
}

struct MenuIconImage: View {
    let icon: MenuIcon

    var body: some View {
        Image(nsImage: icon.image)
            .resizable()
            .scaledToFit()
            .frame(width: 36, height: 32)
            .foregroundStyle(.white)
            .contentShape(Rectangle())
    }
}
