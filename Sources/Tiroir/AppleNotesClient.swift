import AppKit

struct AppleNotesRemoteNote: Sendable {
    let id: String
    let plaintext: String
    let body: String
    let hasAttachments: Bool
}

struct AppleNotesSnapshot: Sendable {
    let folderID: String
    let notes: [AppleNotesRemoteNote]
}

protocol AppleNotesClient: Sendable {
    func open(id: String) async throws
    func openFolder(id: String) async throws
    func snapshot(expectedFolderID: String?, allowLaunch: Bool) async throws -> AppleNotesSnapshot
    func create(body: String, in folderID: String) async throws -> AppleNotesRemoteNote
    func update(body: String, replacing note: AppleNotesRemoteNote, in folderID: String) async throws -> AppleNotesRemoteNote?
}

enum AppleNotesError: LocalizedError {
    case notRunning
    case automationDenied
    case noICloudAccount
    case ambiguousFolder
    case folderChanged
    case invalidReply
    case unavailable
    case localNotesUnavailable

    var errorDescription: String? {
        switch self {
        case .notRunning: "La synchronisation reprendra à l’ouverture de Notes sur le Mac."
        case .automationDenied: "Autorisez Tiroir à contrôler Notes dans Réglages Système › Confidentialité et sécurité › Automatisation."
        case .noICloudAccount: "Activez Notes pour votre compte iCloud dans Réglages Système."
        case .ambiguousFolder: "Le dossier Tiroir dans Notes doit être unique, à la racine d’iCloud et non partagé."
        case .folderChanged: "Le dossier Tiroir a changé dans Notes. Réessayez la synchronisation."
        case .invalidReply, .unavailable: "Notes iCloud est indisponible. Réessayez la synchronisation."
        case .localNotesUnavailable: "Impossible d’enregistrer les notes sur ce Mac."
        }
    }
}

struct ScriptAppleNotesClient: AppleNotesClient {
    static let bundleID = "com.apple.Notes"
    private static var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { !$0.isTerminated }
    }

    func open(id: String) async throws {
        try await call("showNote", allowLaunch: true, arguments: [id]) { _ in () }
    }

    func openFolder(id: String) async throws {
        try await call("showFolder", allowLaunch: true, arguments: [id]) { _ in () }
    }

    private static let queue = DispatchQueue(label: "local.tiroir.apple-notes", qos: .utility)

    func snapshot(expectedFolderID: String?, allowLaunch: Bool) async throws -> AppleNotesSnapshot {
        try await call("fetch", allowLaunch: allowLaunch, arguments: [expectedFolderID ?? ""]) { reply in
            guard let folderID = reply.atIndex(1)?.stringValue, let notes = reply.atIndex(2) else {
                throw AppleNotesError.invalidReply
            }
            let records = try (1..<(notes.numberOfItems + 1)).map {
                guard let record = notes.atIndex($0) else { throw AppleNotesError.invalidReply }
                return try Self.note(from: record)
            }
            return AppleNotesSnapshot(folderID: folderID, notes: records)
        }
    }

    func create(body: String, in folderID: String) async throws -> AppleNotesRemoteNote {
        try await call("insertNote", arguments: [folderID, body]) { try Self.note(from: $0) }
    }

    func update(body: String, replacing note: AppleNotesRemoteNote, in folderID: String) async throws -> AppleNotesRemoteNote? {
        try await call("replaceNote", arguments: [folderID, note.id, note.body, body]) { reply in
            try reply.numberOfItems == 0 ? nil : Self.note(from: reply)
        }
    }

    private static func note(from descriptor: NSAppleEventDescriptor) throws -> AppleNotesRemoteNote {
        guard let id = descriptor.atIndex(1)?.stringValue,
              let plaintext = descriptor.atIndex(2)?.stringValue,
              let body = descriptor.atIndex(3)?.stringValue,
              let attachments = descriptor.atIndex(4) else { throw AppleNotesError.invalidReply }
        return AppleNotesRemoteNote(id: id, plaintext: plaintext, body: body, hasAttachments: attachments.booleanValue)
    }

    private func call<Value: Sendable>(
        _ handler: String, allowLaunch: Bool = false, arguments: [String], decode: @escaping @Sendable (NSAppleEventDescriptor) throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    // Un Apple Event adressé à une app fermée peut la lancer.
                    guard allowLaunch || Self.isRunning else { throw AppleNotesError.notRunning }
                    return try decode(Self.run(handler, arguments: arguments))
                })
            }
        }
    }

    private static func run(_ handler: String, arguments: [String]) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw AppleNotesError.unavailable }
        let event = NSAppleEventDescriptor(
            eventClass: 0x61736372, eventID: 0x70736272, targetDescriptor: nil,
            returnID: -1, transactionID: 0
        )
        event.setParam(NSAppleEventDescriptor(string: handler.lowercased()), forKeyword: 0x736E616D)
        let parameters = NSAppleEventDescriptor.list()
        for (index, value) in arguments.enumerated() {
            parameters.insert(NSAppleEventDescriptor(string: value), at: index + 1)
        }
        event.setParam(parameters, forKeyword: 0x2D2D2D2D)
        var error: NSDictionary?
        let result: NSAppleEventDescriptor? = script.executeAppleEvent(event, error: &error)
        if let result { return result }
        switch (error?["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue {
        case -1743, -1744: throw AppleNotesError.automationDenied
        case -27001: throw AppleNotesError.noICloudAccount
        case -27002: throw AppleNotesError.ambiguousFolder
        case -27003: throw AppleNotesError.folderChanged
        default: throw AppleNotesError.unavailable
        }
    }

    static let source = """
    on targetFolder(allowCreation)
        tell application id "com.apple.Notes"
            set cloudAccounts to every account whose name is "iCloud" and upgraded is true
            if (count cloudAccounts) is not 1 then error number -27001
            set cloudAccount to item 1 of cloudAccounts
            set cloudFolder to missing value
            repeat with candidate in (folders of cloudAccount whose name is "Tiroir")
                if class of (container of candidate) is account then
                    if cloudFolder is not missing value or shared of candidate then error number -27002
                    set cloudFolder to contents of candidate
                end if
            end repeat
            if cloudFolder is missing value then
                if not allowCreation then error number -27003
                set cloudFolder to make new folder at cloudAccount with properties {name:"Tiroir"}
            end if
            return cloudFolder
        end tell
    end targetFolder

    on showNote(noteID)
        set cloudFolder to my targetFolder(false)
        tell application id "com.apple.Notes"
            set targetNote to first note of cloudFolder whose id is noteID
            show targetNote
            activate
            return true
        end tell
    end showNote

    on showFolder(folderID)
        set cloudFolder to my targetFolder(false)
        tell application id "com.apple.Notes"
            if id of cloudFolder is not folderID then error number -27003
            show cloudFolder
            activate
            return true
        end tell
    end showFolder

    on fetch(expectedFolderID)
        with timeout of 15 seconds
            set cloudFolder to my targetFolder(expectedFolderID is "")
            tell application id "com.apple.Notes"
                set folderID to id of cloudFolder
                if expectedFolderID is not "" and folderID is not expectedFolderID then error number -27003
                set matchingNotes to {}
                repeat with itemNote in (notes of cloudFolder)
                    if id of (container of itemNote) is folderID and not (password protected of itemNote or shared of itemNote) then
                        set end of matchingNotes to {id of itemNote, plaintext of itemNote, body of itemNote, (count attachments of itemNote) > 0}
                    end if
                end repeat
                return {folderID, matchingNotes}
            end tell
        end timeout
    end fetch

    on insertNote(folderID, newBody)
        with timeout of 15 seconds
            set cloudFolder to my targetFolder(false)
            tell application id "com.apple.Notes"
                if id of cloudFolder is not folderID then error number -27003
                set newNote to make new note at cloudFolder with properties {body:newBody}
                return {id of newNote, plaintext of newNote, body of newNote, (count attachments of newNote) > 0}
            end tell
        end timeout
    end insertNote

    on replaceNote(folderID, noteID, previousBody, newBody)
        with timeout of 15 seconds
            set cloudFolder to my targetFolder(false)
            tell application id "com.apple.Notes"
                if id of cloudFolder is not folderID then error number -27003
                set matchingNotes to every note of cloudFolder whose id is noteID
                if (count matchingNotes) is not 1 then return {}
                set selectedNote to item 1 of matchingNotes
                if id of (container of selectedNote) is not folderID then return {}
                if password protected of selectedNote or shared of selectedNote or (count attachments of selectedNote) > 0 then return {}
                considering case, diacriticals, hyphens, punctuation and white space
                    if body of selectedNote is not previousBody then return {}
                end considering
                set body of selectedNote to newBody
                return {id of selectedNote, plaintext of selectedNote, body of selectedNote, (count attachments of selectedNote) > 0}
            end tell
        end timeout
    end replaceNote
    """
}
