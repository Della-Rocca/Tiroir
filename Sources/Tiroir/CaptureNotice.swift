import AppKit
import SwiftUI

@MainActor
final class CaptureNotice {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func dismiss() {
        dismissal?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    static func origin(size: CGSize, frame: CGRect, visible: CGRect, safeTop: CGFloat) -> CGPoint {
        CGPoint(x: (frame.midX - size.width / 2).rounded(),
                y: min(visible.maxY, frame.maxY - safeTop) - size.height - 8)
    }

    func show(_ title: String, text: String? = nil) {
        dismiss()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let view = NSHostingView(rootView: CaptureNoticeView(title: title, text: text))
        let size = view.fittingSize
        let origin = Self.origin(size: size, frame: screen.frame, visible: screen.visibleFrame,
                                 safeTop: screen.safeAreaInsets.top)
        let window = NSPanel(contentRect: CGRect(origin: origin, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.canHide = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.contentView = view
        window.orderFrontRegardless()
        panel = window
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(text == nil ? 5 : 3)) } catch { return }
            self?.dismiss()
        }
    }
}

struct CaptureNoticeView: View {
    let title: String
    let text: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: text == nil ? "exclamationmark.circle" : "checkmark.circle")
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if let text {
                    Text(verbatim: String(text.prefix(300)))
                        .lineLimit(3).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 300, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 15).padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
        .accessibilityElement(children: .combine)
    }
}
