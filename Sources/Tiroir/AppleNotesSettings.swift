import SwiftUI

struct AppleNotesSettings: View {
    @ObservedObject private var sync: AppleNotesSync
    private let pageID: String?

    @MainActor
    init(notebook: Notebook, pageID: String? = nil) {
        sync = notebook.appleNotes
        self.pageID = pageID
    }

    var body: some View {
        Section("Notes") {
            Toggle("Synchroniser avec Notes iCloud", isOn: Binding(get: { sync.enabled }, set: sync.setEnabled))
            Text(sync.enabled
                 ? "Sur iPhone, ouvrez Notes › Dossiers › iCloud › Tiroir. La vue Tout iCloud réunit les notes de tous les dossiers."
                 : "Copie les notes de ce Mac dans le dossier Tiroir de Notes iCloud et importe le texte des notes de ce dossier.")
                .toolHint()
            if sync.enabled {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Ouvrir le dossier Tiroir", systemImage: "folder") { sync.openFolder() }
                        .disabled(!sync.hasFolder || sync.status == .running)
                    if let pageID, sync.hasLinkedNote(pageID) {
                        Button("Ouvrir la note dans Notes", systemImage: "note.text") { sync.open(pageID) }
                            .disabled(sync.status == .running)
                    }
                    Button("Synchroniser maintenant", systemImage: "arrow.clockwise") { sync.synchronize(allowLaunch: true) }
                        .disabled(sync.status == .running)
                }
                if let message {
                    Text(message).toolHint()
                }
            }
        }
    }

    private var message: String? {
        switch sync.status {
        case .idle: nil
        case .waitingForNotes: AppleNotesError.notRunning.localizedDescription
        case .running: "Synchronisation en cours…"
        case .completed: "Dossier Tiroir synchronisé."
        case .conflict: "Les deux versions de la note ont été conservées."
        case .linkedNoteMissing: "Une note associée a changé de dossier ou n’est plus accessible. La copie de ce Mac a été conservée."
        case .failed(let reason): reason
        }
    }
}
