import AppKit
import SwiftUI
import IOKit.hidsystem

@MainActor
final class Cleaning {
    private var tap: CFMachPort?
    private var windows: [NSWindow] = []
    private var timeout: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    var active: Bool { tap != nil }

    nonisolated static func shouldExit(_ type: CGEventType, flags: CGEventFlags) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { return true }
        let shifts = UInt64(NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK)
        return type == .flagsChanged && flags.rawValue & shifts == shifts
    }

    enum StartResult { case started, permissionMissing, unavailable }

    func begin() -> StartResult {
        Self.attempt(trusted: AXIsProcessTrusted(), start: start)
    }

    static func attempt(trusted: Bool, start: () -> Bool) -> StartResult {
        guard trusted else { return .permissionMissing }
        return start() ? .started : .unavailable
    }

    private func start() -> Bool {
        guard !active, !NSScreen.screens.isEmpty else { return false }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .leftMouseDragged,
            .rightMouseDragged, .otherMouseDragged, .mouseMoved, .scrollWheel]
        let mask = types.reduce(CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                if let context, Cleaning.shouldExit(type, flags: event.flags) {
                    let session = Unmanaged<Cleaning>.fromOpaque(context).takeUnretainedValue()
                    DispatchQueue.main.async { session.stop() }
                }
                return nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }

        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated],
                                                          reason: "Nettoyage du clavier")
        let end = Date.now.addingTimeInterval(120)
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.stop()
        }
        windows = NSScreen.screens.map { screen in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.backgroundColor = .black
            window.contentView = NSHostingView(rootView: CleaningOverlay(end: end))
            window.orderFrontRegardless()
            return window
        }
        return true
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

struct CleaningOverlay: View {
    let end: Date

    var body: some View {
        VStack(spacing: 30) {
            Text("Mode Nettoyage").font(.system(size: 32, weight: .medium))
            HStack(spacing: 24) {
                key("Maj gauche")
                Text("+").font(.largeTitle).foregroundStyle(.secondary)
                key("Maj droite")
            }
            Text("Appuyez sur les deux touches en même temps pour quitter.")
            HStack(spacing: 4) {
                Text("Déverrouillage automatique dans")
                Text(end, style: .timer).monospacedDigit().fixedSize()
            }
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 20))
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .environment(\.colorScheme, .dark)
    }

    private func key(_ name: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "shift").font(.system(size: 58))
            Text(name)
        }
        .frame(width: 184, height: 142)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.3)))
    }
}
