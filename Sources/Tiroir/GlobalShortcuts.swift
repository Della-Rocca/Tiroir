import AppKit
import Carbon
import Combine

struct KeyChord: Hashable, Codable {
    let keyCode: UInt16
    private let modifierFlags: UInt

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifierFlags) }

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        modifierFlags = modifiers.intersection([.control, .option, .shift, .command]).rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode, modifierFlags
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(keyCode: try values.decode(UInt16.self, forKey: .keyCode),
                  modifiers: NSEvent.ModifierFlags(rawValue: try values.decode(UInt.self, forKey: .modifierFlags)))
    }

    var displayString: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let prefix = symbols.map { modifiers.contains($0.0) ? $0.1 : "" }.joined()
        return prefix + (Self.specialKeys[Int(keyCode)] ?? layoutKeyName ?? "Touche \(keyCode)")
    }

    var menuKeyEquivalent: String? {
        if Int(keyCode) == kVK_Space { return " " }
        guard Self.specialKeys[Int(keyCode)] == nil, let key = layoutKeyName?.lowercased(),
              key.count == 1, key.first?.isWhitespace == false else { return nil }
        return key
    }

    var conflictsWithAppCommands: Bool {
        guard modifiers == .command else { return false }
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0]
        if digits.contains(Int(keyCode)) { return true }
        guard let key = menuKeyEquivalent else { return false }
        return ["a", "c", "q", "s", "v", "w", "x", "z", ","].contains(key)
    }

    fileprivate var carbonModifiers: UInt32 {
        var flags: Int = 0
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }

    private var layoutKeyName: String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return withExtendedLifetime(source) {
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            guard let bytes = CFDataGetBytePtr(data) else { return nil }
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            var characters = [UniChar](repeating: 0, count: 8)
            var length = 0
            var deadKeyState: UInt32 = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                        &deadKeyState, characters.count, &length, &characters)
            guard status == noErr, length > 0 else { return nil }
            return String(decoding: characters.prefix(length), as: UTF16.self).uppercased()
        }
    }

    private static let specialKeys: [Int: String] = {
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        var names = Dictionary(uniqueKeysWithValues: functionKeys.enumerated().map { ($0.element, "F\($0.offset + 1)") })
        names.merge([
            kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "Espace",
            kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_Help: "Aide",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"
        ], uniquingKeysWith: { first, _ in first })
        return names
    }()
}

enum GlobalShortcutError: LocalizedError, Equatable {
    case unknownAction
    case missingModifier
    case invalidKey
    case duplicate
    case appCommand
    case systemReserved
    case alreadyRegistered
    case registrationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unknownAction: return "Cette action ne peut pas recevoir de raccourci global."
        case .missingModifier: return "Ajoutez Commande, Option ou Contrôle au raccourci."
        case .invalidKey: return "Associez les modificateurs à une autre touche."
        case .duplicate: return "Ce raccourci est déjà attribué à une autre action de Tiroir."
        case .appCommand: return "Tiroir utilise déjà cette commande. Ajoutez Option ou Contrôle."
        case .systemReserved: return "Ce raccourci est réservé par macOS."
        case .alreadyRegistered: return "Ce raccourci est déjà utilisé par une autre application ou un service macOS."
        case .registrationFailed(let status): return "Impossible d’activer ce raccourci global (code macOS \(status))."
        }
    }
}

@MainActor
protocol GlobalHotKeyRegistrar {
    func isReserved(_ chord: KeyChord) -> Bool
    func register(_ chord: KeyChord, onPress: @escaping @MainActor () -> Void) throws -> GlobalHotKeyRegistration
}

final class GlobalHotKeyRegistration {
    private let release: @MainActor @Sendable () -> Void

    init(release: @escaping @MainActor @Sendable () -> Void) {
        self.release = release
    }

    deinit {
        // Carbon exige une libération sur le thread principal, même si le dernier propriétaire a été libéré ailleurs.
        if Thread.isMainThread {
            MainActor.assumeIsolated(release)
        } else {
            DispatchQueue.main.async(execute: release)
        }
    }
}

@MainActor
final class GlobalShortcuts: ObservableObject {
    private static let storageKey = "globalShortcuts"

    private let defaults: UserDefaults
    private let registrar: any GlobalHotKeyRegistrar
    private var ids: [String] = []
    private var registrations: [String: GlobalHotKeyRegistration] = [:]
    private var layoutChanges: AnyCancellable?
    private var isRecording = false
    @Published private var chords: [String: KeyChord] = [:]
    @Published private var problems: [String: String] = [:]

    var onTrigger: ((String) -> Void)?

    convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, registrar: CarbonHotKeyRegistrar.shared)
    }

    init(defaults: UserDefaults, registrar: any GlobalHotKeyRegistrar) {
        self.defaults = defaults
        self.registrar = registrar
    }

    func start(ids: [String]) {
        stop()
        var known = Set<String>()
        self.ids = ids.filter { known.insert($0).inserted }
        let saved = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([String: KeyChord].self, from: $0) } ?? [:]
        chords = saved.filter { known.contains($0.key) }
        restoreRegistrations()
        let notification = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        layoutChanges = DistributedNotificationCenter.default().publisher(for: notification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func stop() {
        registrations.removeAll()
        layoutChanges = nil
        ids.removeAll()
        isRecording = false
    }

    func chord(for id: String) -> KeyChord? { chords[id] }

    func problem(for id: String) -> String? { problems[id] }

    func set(_ chord: KeyChord?, for id: String) throws {
        guard ids.contains(id) else { throw GlobalShortcutError.unknownAction }
        if chord == chords[id], registrations[id] != nil { return }

        var updatedChords = chords
        updatedChords[id] = chord
        let saved = try JSONEncoder().encode(updatedChords)

        if let chord {
            guard !chords.contains(where: { $0.key != id && $0.value == chord }) else {
                throw GlobalShortcutError.duplicate
            }
            try validate(chord)
            if isRecording {
                // Vérifie la disponibilité puis relâche la combinaison jusqu’à la fin de la saisie.
                _ = try registrar.register(chord, onPress: {})
            } else {
                registrations[id] = try register(chord, for: id)
            }
        } else {
            registrations[id] = nil
        }

        defaults.set(saved, forKey: Self.storageKey)
        chords = updatedChords
        problems[id] = nil
    }

    func beginRecording() {
        guard !isRecording, !ids.isEmpty else { return }
        isRecording = true
        registrations.removeAll()
    }

    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        restoreRegistrations()
    }

    private func restoreRegistrations() {
        var seen = Set<KeyChord>()
        var failures: [String: String] = [:]
        for id in ids {
            guard let chord = chords[id] else { continue }
            do {
                guard seen.insert(chord).inserted else { throw GlobalShortcutError.duplicate }
                try validate(chord)
                registrations[id] = try register(chord, for: id)
            } catch {
                failures[id] = error.localizedDescription
            }
        }
        problems = failures
    }

    private func validate(_ chord: KeyChord) throws {
        guard !chord.modifiers.intersection([.command, .option, .control]).isEmpty else {
            throw GlobalShortcutError.missingModifier
        }
        guard chord.keyCode < 128, !(kVK_RightCommand...kVK_Function).contains(Int(chord.keyCode)) else {
            throw GlobalShortcutError.invalidKey
        }
        guard !chord.conflictsWithAppCommands else { throw GlobalShortcutError.appCommand }
        guard !registrar.isReserved(chord) else { throw GlobalShortcutError.systemReserved }
    }

    private func register(_ chord: KeyChord, for id: String) throws -> GlobalHotKeyRegistration {
        try registrar.register(chord) { [weak self] in
            self?.onTrigger?(id)
        }
    }
}

@MainActor
private final class CarbonHotKeyRegistrar: GlobalHotKeyRegistrar {
    static let shared = CarbonHotKeyRegistrar()
    private static let signature: OSType = 0x54697272 // Tirr

    private struct Registration {
        let ref: EventHotKeyRef
        let onPress: @MainActor () -> Void
    }

    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 0
    private var registrations: [UInt32: Registration] = [:]

    func isReserved(_ chord: KeyChord) -> Bool {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr,
              let entries = result?.takeRetainedValue() as? [[String: NSNumber]] else { return false }
        return entries.contains {
            $0["kHISymbolicHotKeyEnabled"]?.boolValue == true
                && $0["kHISymbolicHotKeyCode"]?.intValue == Int(chord.keyCode)
                && $0["kHISymbolicHotKeyModifiers"]?.uint32Value == chord.carbonModifiers
        }
    }

    func register(_ chord: KeyChord, onPress: @escaping @MainActor () -> Void) throws -> GlobalHotKeyRegistration {
        let target = GetApplicationEventTarget()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(target, { _, event, _ in
                var hotKey = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                guard status == noErr, Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
                let signature = hotKey.signature
                let id = hotKey.id
                return MainActor.assumeIsolated {
                    let registrar = CarbonHotKeyRegistrar.shared
                    guard signature == CarbonHotKeyRegistrar.signature, registrar.registrations[id] != nil else {
                        return OSStatus(eventNotHandledErr)
                    }
                    DispatchQueue.main.async {
                        registrar.registrations[id]?.onPress()
                    }
                    return noErr
                }
            }, 1, &type, nil, &handler)
            guard status == noErr else { throw GlobalShortcutError.registrationFailed(status) }
        }

        nextID &+= 1
        let id = nextID
        let hotKey = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(chord.keyCode), chord.carbonModifiers, hotKey, target,
                                         OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            removeHandlerIfIdle()
            if status == eventHotKeyExistsErr { throw GlobalShortcutError.alreadyRegistered }
            throw GlobalShortcutError.registrationFailed(status)
        }
        registrations[id] = Registration(ref: ref, onPress: onPress)
        return GlobalHotKeyRegistration { self.unregister(id) }
    }

    private func unregister(_ id: UInt32) {
        guard let registration = registrations.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(registration.ref)
        removeHandlerIfIdle()
    }

    private func removeHandlerIfIdle() {
        guard registrations.isEmpty, let handler else { return }
        RemoveEventHandler(handler)
        self.handler = nil
    }
}
