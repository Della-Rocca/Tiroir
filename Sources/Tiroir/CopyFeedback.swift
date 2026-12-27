import SwiftUI

struct CopyFeedback<ID: Equatable>: Equatable {
    let item: ID
    let token = UUID()
}

struct CopySymbol: View {
    let copied: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: "doc.on.doc")
                .foregroundStyle(.secondary)
                .opacity(copied ? 0 : 1)
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.tint)
                .scaleEffect(copied || reduceMotion ? 1 : 0.78)
                .opacity(copied ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: copied)
        .frame(width: 20, height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copied ? "Copié" : "Copier")
    }
}

extension View {
    func copyHighlight(_ token: UUID?, reduceMotion: Bool) -> some View {
        background {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.accentColor.opacity(token == nil ? 0 : 0.11))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: token)
                .allowsHitTesting(false)
        }
    }
}
