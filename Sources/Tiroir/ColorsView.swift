import AppKit
import SwiftUI

struct ColorsView: View {
    let sample: (@escaping (NSColor) -> Void) -> Void

    let backgroundSampleRequest: Int

    @AppStorage(Role.text.storageKey, store: .standard) private var textHex = "#000000"
    @AppStorage(Role.background.storageKey, store: .standard) private var backgroundHex = "#FFFFFF"
    @State private var drafts: [Role: String] = [:]
    @State private var adjustments: [Role: ColorAdjustment] = [:]
    @AppStorage("colors.pairs") private var savedPairs = ""
    @State private var copied: Role?
    @State private var editing: Role?
    @State private var showDetails = false
    @FocusState private var focused: Role?

    enum Role: Hashable {
        case text, background

        static func target(for flags: NSEvent.ModifierFlags) -> Self {
            flags.contains(.shift) ? .background : .text
        }

        var title: String { self == .text ? "Texte" : "Fond" }
        var target: String { self == .text ? "du texte" : "du fond" }
        var storageKey: String { self == .text ? "colors.textHex" : "colors.backgroundHex" }
    }

    var body: some View {
        let text = color(for: .text)
        let background = color(for: .background)
        let ratio = text.contrast(with: background)

        ScrollView {
            VStack(alignment: .leading, spacing: ToolLayout.section) {
                preview(text, on: background, ratio: ratio)
                editor(.text, color: text)
                editor(.background, color: background)

                if let editing {
                    adjustments(for: editing, text: text, background: background)
                }

                Divider()
                HStack {
                    Toggle("Détails WCAG", isOn: $showDetails)
                        .toggleStyle(.button)
                    Spacer()
                    Button("Inverser le texte et le fond", systemImage: "arrow.up.arrow.down") {
                        swap(text, background)
                    }
                    .labelStyle(.iconOnly)
                    .help("Inverser le texte et le fond")
                    palette(text, background)
                }

                if showDetails { contrastSummary(ratio) }
            }
        }
        .controlSize(.small)
        .onChange(of: backgroundSampleRequest) { pick(.background) }
        .onChange(of: focused) { previous, _ in
            if let previous { normalize(previous) }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.3))
                copied = nil
            } catch {
                // Une nouvelle copie remplace le retour précédent.
            }
        }
    }

    private func preview(_ text: HexColor, on background: HexColor, ratio: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Exemple de texte")
                .font(.title2.weight(.medium))
                .foregroundStyle(text.swiftUIColor)
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                .background(background.swiftUIColor, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

            HStack(alignment: .firstTextBaseline) {
                Text("\(ratio, format: .number.precision(.fractionLength(2)).rounded(rule: .down)) : 1")
                    .font(.headline.monospacedDigit())
                    .accessibilityLabel("Rapport de contraste")
                    .accessibilityValue(ratio.formatted(.number.precision(.fractionLength(2)).rounded(rule: .down)) + " pour 1")
                Spacer(minLength: 4)
                Text(contrastLabel(ratio))
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
    }

    private func contrastLabel(_ ratio: Double) -> String {
        if ContrastLevel.aaa.passes(ratio, largeText: false) { return "AAA pour le texte courant" }
        if ContrastLevel.aa.passes(ratio, largeText: false) { return "AA pour le texte courant" }
        if ContrastLevel.aa.passes(ratio, largeText: true) { return "AA pour le grand texte" }
        return "Contraste insuffisant"
    }

    private func swap(_ text: HexColor, _ background: HexColor) {
        let textAdjustment = adjustments[.text]
        let backgroundAdjustment = adjustments[.background]
        set(background, for: .text, adjustment: backgroundAdjustment)
        set(text, for: .background, adjustment: textAdjustment)
    }

    private func pick(_ role: Role) {
        sample { sampled in
            if let hex = HexColor(sampled) { set(hex, for: role) }
        }
    }

    private func palette(_ text: HexColor, _ background: HexColor) -> some View {
        let current = text.hex + " " + background.hex
        let pairs = savedPairs.split(separator: "|").map(String.init)
        let saved = pairs.contains(current)
        return Menu("Palette") {
            Button(saved ? "Retirer cette paire" : "Enregistrer cette paire",
                   systemImage: saved ? "bookmark.fill" : "bookmark") {
                savedPairs = (saved ? pairs.filter { $0 != current } : [current] + pairs).joined(separator: "|")
            }
            if !pairs.isEmpty { Divider() }
            ForEach(pairs, id: \.self) { pair in
                let values = pair.split(separator: " ")
                if values.count == 2, let first = HexColor(hex: String(values[0])),
                   let second = HexColor(hex: String(values[1])) {
                    Button("\(first.hex) sur \(second.hex)") {
                        set(first, for: .text)
                        set(second, for: .background)
                    }
                }
            }
        }
        .fixedSize()
    }

    private func contrastSummary(_ ratio: Double) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Texte courant")
                contrastResult(ratio, level: .aa, largeText: false)
                contrastResult(ratio, level: .aaa, largeText: false)
            }
            GridRow {
                Text("Grand texte")
                contrastResult(ratio, level: .aa, largeText: true)
                contrastResult(ratio, level: .aaa, largeText: true)
            }
        }
        .font(.callout)
    }

    private func contrastResult(_ ratio: Double, level: ContrastLevel, largeText: Bool) -> some View {
        let passed = level.passes(ratio, largeText: largeText)
        let size = largeText ? "Grand texte" : "Texte courant"
        let result = passed ? "conforme" : "insuffisant"
        return Label(level.rawValue, systemImage: passed ? "checkmark" : "xmark")
            .foregroundStyle(passed ? .primary : .secondary)
            .accessibilityLabel("\(size), \(level.rawValue) \(result)")
            .help("\(size), \(level.rawValue) \(result)")
    }

    private func editor(_ role: Role, color: HexColor) -> some View {
        let invalid = drafts[role].map { HexColor(hex: $0) == nil } ?? false

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: ToolLayout.gap) {
                Text(role.title)
                    .font(.callout.weight(.semibold))
                    .frame(width: 42, alignment: .leading)

                Button {
                    editing = editing == role ? nil : role
                } label: {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color.swiftUIColor)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary) }
                        .frame(width: 24, height: 18)
                }
                .accessibilityLabel("Ajuster la couleur \(role.target)")
                .accessibilityAddTraits(editing == role ? .isSelected : [])
                .help("Ajuster la couleur \(role.target)")

                TextField(role.title, text: draft(for: role), prompt: Text("#RRGGBB"))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(minWidth: 75)
                    .focused($focused, equals: role)
                    .onSubmit { normalize(role) }
                    .accessibilityLabel("Code HEX \(role.target)")
                    .help("Format #RRGGBB")

                Button("Prélever la couleur \(role.target)", systemImage: "eyedropper") { pick(role) }
                    .labelStyle(.iconOnly)
                    .help(role == .background ? "Prélever la couleur du fond (⌘⇧B)" : "Prélever la couleur du texte")

                Button(
                    copied == role ? "Code HEX \(role.target) copié" : "Copier le code HEX \(role.target)",
                    systemImage: copied == role ? "checkmark" : "doc.on.doc"
                ) {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(color.hex, forType: .string) { copied = role }
                }
                .labelStyle(.iconOnly)
                .disabled(invalid)
                .help("Copier le code HEX \(role.target)")
            }

            if invalid {
                Label("Saisissez un code HEX à six chiffres.", systemImage: "exclamationmark.circle")
                    .toolHint()
            }
        }
    }

    private func adjustments(for role: Role, text: HexColor, background: HexColor) -> some View {
        let color = role == .text ? text : background
        let other = role == .text ? background : text
        let adjustment = currentAdjustment(for: role, color: color)
        return GroupBox {
            VStack(alignment: .leading, spacing: 7) {
                Text("Couleur \(role.target)").font(.headline)
                adjustmentRow("Teinte", role: role, channel: \.hue,
                              colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) })
                adjustmentRow("Saturation", role: role, channel: \.saturation,
                              colors: [Color(white: adjustment.brightness),
                                       Color(hue: adjustment.hue, saturation: 1, brightness: adjustment.brightness)])
                adjustmentRow("Luminosité", role: role, channel: \.brightness,
                              colors: [.black, Color(hue: adjustment.hue, saturation: adjustment.saturation, brightness: 1)])
                if !ContrastLevel.aa.passes(color.contrast(with: other), largeText: false) {
                    Button("Corriger le contraste AA") { set(color.adjustedForAA(against: other), for: role) }
                        .help("Ajuster la couleur \(role.target) pour atteindre 4,5:1")
                }
            }
            .padding(4)
        }
    }

    private func adjustmentRow(
        _ title: String, role: Role, channel: WritableKeyPath<ColorAdjustment, Double>, colors: [Color]
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
                .accessibilityHidden(true)
            ColorTrack(
                title: "\(title), \(role.title.lowercased())",
                value: Binding {
                    currentAdjustment(for: role, color: color(for: role))[keyPath: channel]
                } set: { value in
                    var updated = currentAdjustment(for: role, color: color(for: role))
                    updated[keyPath: channel] = value
                    set(updated.hexColor, for: role, adjustment: updated)
                },
                colors: colors
            )
        }
    }

    private func currentAdjustment(for role: Role, color: HexColor) -> ColorAdjustment {
        if let adjustment = adjustments[role], adjustment.hexColor == color { return adjustment }
        return ColorAdjustment(color)
    }
    private func color(for role: Role) -> HexColor {
        switch role {
        case .text: HexColor(hex: textHex) ?? .black
        case .background: HexColor(hex: backgroundHex) ?? .white
        }
    }

    private func draft(for role: Role) -> Binding<String> {
        Binding {
            drafts[role] ?? color(for: role).hex
        } set: { value in
            if let color = HexColor(hex: value) { set(color, for: role) }
            drafts[role] = value
        }
    }

    private func normalize(_ role: Role) {
        guard let draft = drafts[role], HexColor(hex: draft) != nil else { return }
        drafts[role] = nil
    }

    private func set(_ color: HexColor, for role: Role, adjustment: ColorAdjustment? = nil) {
        // La pipette peut terminer après la fermeture du panneau.
        UserDefaults.standard.set(color.hex, forKey: role.storageKey)
        adjustments[role] = adjustment
        copied = nil
        drafts[role] = nil
    }
}

private struct ColorTrack: View {
    let title: String
    @Binding var value: Double
    let colors: [Color]

    var body: some View {
        GeometryReader { geometry in
            let radius = 6.0
            let travel = max(1, geometry.size.width - 2 * radius)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay { Capsule().strokeBorder(.quaternary) }
                    .frame(height: 8)
                Circle()
                    .fill(.white)
                    .overlay { Circle().strokeBorder(.black.opacity(0.55)) }
                    .frame(width: 2 * radius, height: 2 * radius)
                    .offset(x: travel * value)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged {
                value = min(1, max(0, ($0.location.x - radius) / travel))
            })
        }
        .frame(height: 19)
        .focusable()
        .onKeyPress(.leftArrow, phases: [.down, .repeat]) { _ in
            value = max(0, value - 0.01)
            return .handled
        }
        .onKeyPress(.rightArrow, phases: [.down, .repeat]) { _ in
            value = min(1, value + 0.01)
            return .handled
        }
        .accessibilityRepresentation {
            Slider(value: $value, in: 0...1) { Text(title) }
        }
        .help(title)
    }
}

private struct ColorAdjustment {
    var hue: Double
    var saturation: Double
    var brightness: Double

    init(_ color: HexColor) {
        let rgb = color.appKitColor
        hue = Double(rgb.hueComponent)
        saturation = Double(rgb.saturationComponent)
        brightness = Double(rgb.brightnessComponent)
    }

    var hexColor: HexColor {
        func channel(_ offset: Double) -> Double {
            let position = (offset + hue * 6).truncatingRemainder(dividingBy: 6)
            let component = max(0, min(position, 4 - position, 1))
            return brightness * (1 - saturation * component)
        }
        return HexColor(red: channel(5), green: channel(3), blue: channel(1))
    }
}

enum ContrastLevel: String {
    case aa = "AA"
    case aaa = "AAA"

    func passes(_ ratio: Double, largeText: Bool) -> Bool {
        switch self {
        case .aa: ratio >= (largeText ? 3 : 4.5)
        case .aaa: ratio >= (largeText ? 4.5 : 7)
        }
    }
}

struct HexColor: Equatable {
    private let rgb: UInt32

    static let black = Self(rgb: 0x000000)
    static let white = Self(rgb: 0xFFFFFF)

    private init(rgb: UInt32) {
        self.rgb = rgb
    }

    init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? trimmed.dropFirst() : trimmed[...]
        guard digits.utf8.count == 6, digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let rgb = UInt32(digits, radix: 16) else { return nil }
        self.init(rgb: rgb)
    }

    init?(_ color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let components = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent]
        guard components.allSatisfy(\.isFinite) else { return nil }
        let channels = components.map { UInt32((min(1, max(0, $0)) * 255).rounded()) }
        self.init(rgb: (channels[0] << 16) | (channels[1] << 8) | channels[2])
    }

    var hex: String { String(format: "#%06X", rgb) }

    private var red: Double { Double((rgb >> 16) & 0xFF) / 255 }
    private var green: Double { Double((rgb >> 8) & 0xFF) / 255 }
    private var blue: Double { Double(rgb & 0xFF) / 255 }

    var swiftUIColor: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    private var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(with other: HexColor) -> Double {
        let first = luminance
        let second = other.luminance
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    fileprivate init(red: Double, green: Double, blue: Double) {
        let channels = [red, green, blue].map { UInt32(($0 * 255).rounded()) }
        self.init(rgb: (channels[0] << 16) | (channels[1] << 8) | channels[2])
    }

    fileprivate var appKitColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    func adjustedForAA(against other: HexColor) -> HexColor {
        func passes(_ color: HexColor) -> Bool {
            ContrastLevel.aa.passes(color.contrast(with: other), largeText: false)
        }

        guard !passes(self) else { return self }

        let candidates = [Self.black, .white].compactMap { endpoint -> (step: Int, color: HexColor)? in
            guard passes(endpoint) else { return nil }

            func mixed(at step: Int) -> HexColor {
                let fraction = Double(step) / 255
                return HexColor(
                    red: red + (endpoint.red - red) * fraction,
                    green: green + (endpoint.green - green) * fraction,
                    blue: blue + (endpoint.blue - blue) * fraction
                )
            }

            // Test the rounded HEX values so the saved color also passes AA.
            var lower = 1
            var upper = 255
            while lower < upper {
                let middle = (lower + upper) / 2
                if passes(mixed(at: middle)) {
                    upper = middle
                } else {
                    lower = middle + 1
                }
            }
            return (lower, mixed(at: lower))
        }
        return candidates.min(by: { $0.step < $1.step })?.color ?? self
    }
}
