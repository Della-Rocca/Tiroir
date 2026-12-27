import SwiftUI

struct AppleNotesSettings: View {
    @ObservedObject private var sync: AppleNotesSync

    @MainActor
    init(notebook: Notebook) {
        sync = notebook.appleNotes
    }

    var body: some View {
        Section("Notes") {
            Toggle("Synchroniser avec Notes iCloud", isOn: Binding(get: { sync.enabled }, set: sync.setEnabled))
            Text("Les notes de Tiroir sur ce Mac seront copiées dans le dossier Tiroir du compte iCloud. Les notes de ce dossier seront aussi copiées sur ce Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if sync.enabled {
                Button("Synchroniser maintenant") { sync.synchronize() }
                    .disabled(sync.status == .running)
                if let message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var message: String? {
        switch sync.status {
        case .idle: nil
        case .running: "Synchronisation en cours…"
        case .completed: "Dossier Tiroir synchronisé."
        case .conflict: "Les deux versions de la note ont été conservées."
        case .linkedNoteMissing: "Une note associée a changé de dossier ou n’est plus accessible. La copie de ce Mac a été conservée."
        case .failed(let reason): reason
        }
    }
}
