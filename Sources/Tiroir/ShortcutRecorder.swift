import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ShortcutRecorder: NSViewRepresentable {
    let displayString: String?
    let onRecordingChange: (Bool) -> Void
    let onRecord: (UInt16, NSEvent.ModifierFlags) -> Void
    let onClear: () -> Void

    init(
        displayString: String?,
        onRecordingChange: @escaping (Bool) -> Void,
        onRecord: @escaping (UInt16, NSEvent.ModifierFlags) -> Void,
        onClear: @escaping () -> Void
    ) {
        self.displayString = displayString
        self.onRecordingChange = onRecordingChange
        self.onRecord = onRecord
        self.onClear = onClear
    }

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton(frame: .zero)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.setButtonType(.momentaryPushIn)
        button.target = button
        button.action = #selector(RecorderButton.toggleRecording)
        button.setAccessibilityLabel("Raccourci clavier")
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.configuration = self
    }

    static func dismantleNSView(_ button: RecorderButton, coordinator: ()) {
        button.cancelRecording()
        button.configuration = nil
    }

    final class RecorderButton: NSButton {
        var configuration: ShortcutRecorder? { didSet { updateTitle() } }
        private var isRecording = false

        override var intrinsicContentSize: NSSize { NSSize(width: 158, height: 26) }
        override var acceptsFirstResponder: Bool { isEnabled }

        private func updateTitle() {
            title = isRecording ? "Saisir le raccourci…" : configuration?.displayString ?? "Ajouter…"
            setAccessibilityValue(title)
            setAccessibilityHelp(isRecording ? "Échap pour annuler. Suppr pour effacer." : nil)
        }

        @objc func toggleRecording() {
            if isRecording {
                cancelRecording()
                return
            }
            guard let configuration, let window, window.makeFirstResponder(self) else { return }
            isRecording = true
            updateTitle()
            configuration.onRecordingChange(true)
        }

        @objc func cancelRecording() {
            guard isRecording else { return }
            isRecording = false
            updateTitle()
            configuration?.onRecordingChange(false)
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            cancelRecording()
            return true
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window !== newWindow {
                NotificationCenter.default.removeObserver(self, name: nil, object: window)
                cancelRecording()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidEndInteraction(_:)),
                name: NSWindow.didResignKeyNotification, object: window
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidEndInteraction(_:)),
                name: NSWindow.willCloseNotification, object: window
            )
        }

        @objc private func windowDidEndInteraction(_ notification: Notification) {
            cancelRecording()
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            handleKey(event) || super.performKeyEquivalent(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if !handleKey(event) { super.keyDown(with: event) }
        }

        private func handleKey(_ event: NSEvent) -> Bool {
            guard event.type == .keyDown, window?.firstResponder === self else { return false }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasShortcutModifier = !modifiers.intersection([.command, .control, .option, .shift]).isEmpty

            if !isRecording {
                guard !hasShortcutModifier,
                      [kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) else { return false }
                if !event.isARepeat { performClick(nil) }
                return true
            }

            guard !event.isARepeat else { return true }
            let configuration = configuration
            cancelRecording()

            if !hasShortcutModifier {
                switch Int(event.keyCode) {
                case kVK_Escape: return true
                case kVK_Delete, kVK_ForwardDelete:
                    configuration?.onClear()
                    return true
                default: break
                }
            }
            configuration?.onRecord(event.keyCode, modifiers)
            return true
        }
    }
}
