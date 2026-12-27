import AppKit
import Carbon
import Testing
@testable import Tiroir

@MainActor
struct GlobalShortcutTests {
    private let first = KeyChord(keyCode: UInt16(kVK_F13), modifiers: [.control, .command])
    private let second = KeyChord(keyCode: UInt16(kVK_F14), modifiers: [.control, .command])

    @Test func keyChordNormalizesModifiersAndDisplaysSpecialKeys() throws {
        let chord = KeyChord(keyCode: UInt16(kVK_LeftArrow), modifiers: [
            .command, .option, .shift, .control, .capsLock, .numericPad, .function
        ])
        #expect(chord.modifiers == [.command, .option, .shift, .control])
        #expect(chord.displayString == "⌃⌥⇧⌘←")
        #expect(first.displayString == "⌃⌘F13")
        let encoded = try JSONEncoder().encode(chord)
        #expect(try JSONDecoder().decode(KeyChord.self, from: encoded) == chord)
    }

    @Test func startsEmptyAndRegistersOnlyKnownActions() throws {
        let (defaults, key) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let registrar = TestHotKeyRegistrar()
        let shortcuts = GlobalShortcuts(defaults: defaults, registrar: registrar)

        shortcuts.start(ids: ["panel", "notes"])
        #expect(shortcuts.chord(for: "panel") == nil)
        #expect(shortcuts.problem(for: "panel") == nil)
        #expect(registrar.active.isEmpty)
        #expect(throws: GlobalShortcutError.unknownAction) { try shortcuts.set(first, for: "capture") }

        try shortcuts.set(first, for: "panel")
        try shortcuts.set(second, for: "notes")
        shortcuts.stop()
        #expect(registrar.active.isEmpty)

        let restored = GlobalShortcuts(defaults: defaults, registrar: registrar)
        var triggers: [String] = []
        restored.onTrigger = { triggers.append($0) }
        restored.start(ids: ["panel", "panel"])
        #expect(restored.chord(for: "panel") == first)
        #expect(restored.chord(for: "notes") == nil)
        #expect(Set(registrar.active.keys) == [first])
        registrar.press(first)
        #expect(triggers == ["panel"])

        try restored.set(nil, for: "panel")
        #expect(registrar.active.isEmpty)
        restored.start(ids: ["panel"])
        #expect(restored.chord(for: "panel") == nil)
    }

    @Test func invalidOrOccupiedReplacementPreservesRegistrationAndSavedChord() throws {
        let (defaults, key) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let registrar = TestHotKeyRegistrar()
        let shortcuts = GlobalShortcuts(defaults: defaults, registrar: registrar)
        shortcuts.start(ids: ["panel", "notes"])
        try shortcuts.set(first, for: "panel")
        try shortcuts.set(second, for: "notes")

        let shiftOnly = KeyChord(keyCode: UInt16(kVK_F15), modifiers: [.shift, .capsLock])
        let modifierKey = KeyChord(keyCode: UInt16(kVK_RightCommand), modifiers: [.command, .control])
        let reserved = KeyChord(keyCode: UInt16(kVK_F16), modifiers: .command)
        let occupied = KeyChord(keyCode: UInt16(kVK_F17), modifiers: .command)
        registrar.reserved = [reserved]
        registrar.occupied = [occupied]

        #expect(throws: GlobalShortcutError.missingModifier) { try shortcuts.set(shiftOnly, for: "panel") }
        #expect(throws: GlobalShortcutError.invalidKey) { try shortcuts.set(modifierKey, for: "panel") }
        #expect(throws: GlobalShortcutError.duplicate) { try shortcuts.set(second, for: "panel") }
        #expect(throws: GlobalShortcutError.systemReserved) { try shortcuts.set(reserved, for: "panel") }
        #expect(throws: GlobalShortcutError.alreadyRegistered) { try shortcuts.set(occupied, for: "panel") }

        #expect(shortcuts.chord(for: "panel") == first)
        #expect(shortcuts.problem(for: "panel") == nil)
        #expect(Set(registrar.active.keys) == [first, second])
        shortcuts.start(ids: ["panel", "notes"])
        #expect(shortcuts.chord(for: "panel") == first)
    }

    @Test func unavailableSavedChordStaysVisibleAndCanRecover() throws {
        let (defaults, key) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let registrar = TestHotKeyRegistrar()
        let shortcuts = GlobalShortcuts(defaults: defaults, registrar: registrar)
        shortcuts.start(ids: ["panel", "notes"])
        try shortcuts.set(first, for: "panel")
        try shortcuts.set(second, for: "notes")
        shortcuts.stop()

        registrar.occupied = [first]
        let restored = GlobalShortcuts(defaults: defaults, registrar: registrar)
        restored.start(ids: ["panel", "notes"])
        #expect(restored.chord(for: "panel") == first)
        #expect(restored.problem(for: "panel") == GlobalShortcutError.alreadyRegistered.localizedDescription)
        #expect(Set(registrar.active.keys) == [second])

        registrar.occupied.removeAll()
        try restored.set(first, for: "panel")
        #expect(restored.problem(for: "panel") == nil)
        #expect(Set(registrar.active.keys) == [first, second])
    }

    @Test func recordingSuspendsActionsAndValidatesBeforeSaving() throws {
        let (defaults, key) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let registrar = TestHotKeyRegistrar()
        let shortcuts = GlobalShortcuts(defaults: defaults, registrar: registrar)
        var triggers: [String] = []
        shortcuts.onTrigger = { triggers.append($0) }
        shortcuts.start(ids: ["panel"])
        try shortcuts.set(first, for: "panel")

        shortcuts.beginRecording()
        shortcuts.beginRecording()
        #expect(registrar.active.isEmpty)
        registrar.press(first)
        #expect(triggers.isEmpty)

        registrar.occupied = [second]
        #expect(throws: GlobalShortcutError.alreadyRegistered) { try shortcuts.set(second, for: "panel") }
        #expect(shortcuts.chord(for: "panel") == first)
        registrar.occupied.removeAll()
        try shortcuts.set(second, for: "panel")
        #expect(registrar.active.isEmpty)

        shortcuts.endRecording()
        shortcuts.endRecording()
        #expect(Set(registrar.active.keys) == [second])
        registrar.press(first)
        registrar.press(second)
        #expect(triggers == ["panel"])

        shortcuts.beginRecording()
        shortcuts.stop()
        shortcuts.endRecording()
        #expect(registrar.active.isEmpty)
    }

    @Test func publishesChangesAndReleasesRegistrationOnDeinitialization() throws {
        let (defaults, key) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let registrar = TestHotKeyRegistrar()
        var shortcuts: GlobalShortcuts? = GlobalShortcuts(defaults: defaults, registrar: registrar)
        var notifications = 0
        let observation = shortcuts?.objectWillChange.sink { _ in notifications += 1 }
        defer { observation?.cancel() }

        shortcuts?.start(ids: ["panel"])
        notifications = 0
        try shortcuts?.set(first, for: "panel")
        #expect(notifications > 0)
        #expect(Set(registrar.active.keys) == [first])
        shortcuts = nil
        #expect(registrar.active.isEmpty)
    }

    private func isolatedDefaults() throws -> (UserDefaults, String) {
        let name = "TiroirTests.GlobalShortcuts.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }
}

@MainActor
private final class TestHotKeyRegistrar: GlobalHotKeyRegistrar {
    var reserved: Set<KeyChord> = []
    var occupied: Set<KeyChord> = []
    private(set) var active: [KeyChord: @MainActor () -> Void] = [:]

    func isReserved(_ chord: KeyChord) -> Bool { reserved.contains(chord) }

    func register(_ chord: KeyChord, onPress: @escaping @MainActor () -> Void) throws -> GlobalHotKeyRegistration {
        guard !occupied.contains(chord), active[chord] == nil else { throw GlobalShortcutError.alreadyRegistered }
        active[chord] = onPress
        return GlobalHotKeyRegistration { self.active[chord] = nil }
    }

    func press(_ chord: KeyChord) { active[chord]?() }
}
