import AppKit
import EventKit
import SwiftUI

@MainActor
final class AccessWindow {
    static let shared = AccessWindow()
    private var window: NSWindow?

    static func needsIntroduction(_ defaults: UserDefaults) -> Bool {
        !defaults.bool(forKey: "access.introduced")
    }

    func presentIfNeeded() {
        guard Self.needsIntroduction(.standard) else { return }
        present()
        UserDefaults.standard.set(true, forKey: "access.introduced")
    }

    func present() {
        if let window, window.isVisible {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = AccessView { [weak self] in self?.window?.close() }
        let host = NSHostingController(rootView: view)
        let panel = NSWindow(contentViewController: host)
        panel.styleMask = [.titled, .closable]
        panel.setContentSize(host.view.fittingSize)
        panel.title = "Autorisations de Tiroir"
        panel.isReleasedWhenClosed = false
        panel.center()
        window = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
}

struct AccessView: View {
    let close: () -> Void
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var accessibility = AXIsProcessTrusted()
    @State private var reminders = EKEventStore.authorizationStatus(for: .reminder)
    @State private var notes: Bool?
    @State private var requestingNotes = false
    @State private var clipboardBlocked = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Autorisez les outils que vous utilisez. Vous pourrez modifier ces accès dans Réglages › Outils.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GroupBox {
                VStack(spacing: 10) {
                    row("Capture et OCR", "Enregistrement de l’écran", "viewfinder", screen) {
                        if !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() { settings("ScreenCapture") }
                        refresh()
                    }
                    Divider()
                    row("Mode Nettoyage", "Accessibilité pour bloquer les touches", "keyboard", accessibility) {
                        accessibility = AXIsProcessTrusted()
                        guard !accessibility else { return }
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        accessibility = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    }
                    Divider()
                    row("Rappels", "Afficher et modifier vos rappels", "checklist", reminders == .fullAccess) {
                        refresh()
                        guard reminders != .fullAccess else { return }
                        guard reminders == .notDetermined else { settings("Reminders"); return }
                        Task {
                            do {
                                _ = try await EKEventStore().requestFullAccessToReminders()
                                refresh()
                            } catch {
                                refresh()
                                message = "Vérifiez l’accès aux rappels dans Réglages Système."
                            }
                        }
                    }
                    Divider()
                    row("Notes iCloud", "Automatisation de Notes pour la synchronisation", "note.text", notes) {
                        requestNotes()
                    }
                    .disabled(requestingNotes)
                    if clipboardBlocked {
                        Divider()
                        row("Presse-papiers", "Autoriser la lecture pour l’historique", "doc.on.clipboard", false) {
                            refresh()
                            if clipboardBlocked { settings("Pasteboard") }
                        }
                    }
                }
                .padding(8)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Continuer", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 472)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func row(_ title: String, _ detail: String, _ icon: String, _ granted: Bool?,
                     action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if granted == true {
                Label("Autorisé", systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                let label = granted == nil ? "Vérifier" : "Autoriser"
                Button(label, action: action).accessibilityLabel(label + " " + title)
            }
        }
    }

    private func refresh() {
        message = nil
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        reminders = EKEventStore.authorizationStatus(for: .reminder)
        if #available(macOS 15.4, *) {
            let access = NSPasteboard.general.accessBehavior
            clipboardBlocked = access == .ask || access == .alwaysDeny
        }
        if !requestingNotes && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Notes").isEmpty {
            Task {
                let allowed = await Self.notesAllowed(prompt: false)
                if !requestingNotes { notes = allowed }
            }
        } else if !requestingNotes {
            notes = nil
        }
    }

    private func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    private static func notesAllowed(prompt: Bool) async -> Bool {
        await Task.detached {
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Notes")
            return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, prompt) == noErr
        }.value
    }

    private func requestNotes() {
        requestingNotes = true
        Task {
            defer { requestingNotes = false }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") else {
                message = "L’application Notes est introuvable."
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            do {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                let allowed = await Self.notesAllowed(prompt: false)
                if notes == nil || allowed {
                    notes = allowed
                    return
                }
                notes = await Self.notesAllowed(prompt: true)
                if notes == false { settings("Automation") }
            } catch {
                message = "Impossible d’ouvrir Notes."
            }
        }
    }
}
