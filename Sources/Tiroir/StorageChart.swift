import SwiftUI

struct StorageChartLayout {
    struct Part: Identifiable {
        let entry: StorageEntry?
        let start: Double
        let end: Double
        let color: Color
        var id: URL? { entry?.id }
    }

    private static let palette = [NSColor.systemBlue, .systemTeal, .systemPurple,
                                  .systemOrange, .systemPink, .systemIndigo].map { Color(nsColor: $0) }
    private static let neutral = Color(nsColor: .systemGray)
    let parts: [Part]
    let other: ArraySlice<StorageEntry>

    init(entries: ArraySlice<StorageEntry>, bytes: Int64) {
        let largest = entries.prefix(Self.palette.count).prefix { $0.bytes > 0 }
        let groupsRemainder = (entries.dropFirst(Self.palette.count).first?.bytes ?? 0) > 0
        let featured = groupsRemainder ? largest.dropLast() : largest
        other = groupsRemainder ? entries.dropFirst(featured.count) : []

        var measured: Int64 = 0
        var parts: [Part] = []
        for (entry, color) in zip(featured, Self.palette) {
            let start = Double(measured) / Double(bytes)
            measured += entry.bytes
            parts.append(Part(entry: entry, start: start, end: Double(measured) / Double(bytes), color: color))
        }
        if groupsRemainder {
            parts.append(Part(entry: nil, start: Double(measured) / Double(bytes), end: 1, color: Self.neutral))
        }
        self.parts = parts
    }

    func color(for entry: StorageEntry) -> Color {
        parts.first { $0.id == entry.id }?.color ?? Self.neutral
    }

    func part(at point: CGPoint, in size: CGSize) -> Part? {
        let x = point.x - size.width / 2
        let y = point.y - size.height / 2
        let radius = min(size.width, size.height) / 2
        guard hypot(x, y) <= radius else { return nil }
        // The sectors start at the top and increase clockwise in view coordinates.
        let turn = atan2(x, -y) / (2 * .pi)
        let fraction = turn < 0 ? 1 + turn : turn
        return parts.first { fraction >= $0.start && fraction < $0.end }
    }
}

struct StorageChart: View {
    let layout: StorageChartLayout
    let open: (StorageEntry) -> Void
    let showOther: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(layout.parts) { part in
                    let shape = StorageSector(start: part.start, end: part.end)
                    shape.fill(part.color)
                        .overlay { shape.stroke(.background, lineWidth: 1.5) }
                }
            }
            .contentShape(Circle())
            .onTapGesture { location in
                guard let part = layout.part(at: location, in: geometry.size) else { return }
                if let entry = part.entry { open(entry) } else { showOther() }
            }
        }
        .help("Cliquez sur une part pour l’explorer.")
        .accessibilityHidden(true)
    }
}

struct StorageSector: Shape {
    let start: Double
    let end: Double

    func path(in rect: CGRect) -> Path {
        if start == 0 && end == 1 { return Path(ellipseIn: rect) }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        path.move(to: center)
        path.addArc(center: center, radius: radius, startAngle: .degrees(start * 360 - 90),
                    endAngle: .degrees(end * 360 - 90), clockwise: false)
        path.closeSubpath()
        return path
    }
}
