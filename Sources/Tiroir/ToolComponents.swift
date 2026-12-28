import SwiftUI

enum ToolLayout {
    static let inset: CGFloat = 20
    static let section: CGFloat = 12
    static let gap: CGFloat = 8
    static let rowHeight: CGFloat = 40
}

struct ToolStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: ToolLayout.section, content: content)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ToolBarRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: ToolLayout.gap, content: content)
            .controlSize(.small)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }
}

struct ToolAction: View {
    let title: String
    let icon: String
    var alignment: Alignment = .leading
    var height: CGFloat = 29
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, minHeight: height, alignment: alignment)
        }
        .buttonStyle(.bordered)
    }
}

struct ToolPlaceholder<Actions: View>: View {
    let icon: String
    let title: String
    let detail: String
    @ViewBuilder var actions: () -> Actions

    init(icon: String, title: String, detail: String, @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.actions = actions
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(detail)
        } actions: {
            actions().buttonStyle(.borderedProminent).controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    func toolList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, ToolLayout.rowHeight)
    }

    func toolHint() -> some View {
        font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
