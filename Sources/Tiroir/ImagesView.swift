import SwiftUI

struct ImagesView: View {
    let app: Tiroir
    @ObservedObject var batch: FileBatch<URL>
    @Binding var settings: ImageSettings
    @State private var webPCheck: (files: [URL], oversized: Int)?

    var body: some View {
        ToolStack {
            if batch.items.isEmpty {
                FilePlaceholder(icon: "photo.on.rectangle", title: "Convertir des images",
                                detail: "Déposez des images pour changer leur format, les redimensionner ou les compresser.",
                                choose: app.chooseInputs)
                if let message = batch.message { FileMessage(message) }
            } else {
                Group {
                    BatchToolbar(label: batch.items.count == 1 ? "1 image" : "\(batch.items.count) images",
                                 choose: app.chooseInputs, clear: batch.clear)
                    List(batch.items, id: \.self) { url in
                        HStack(spacing: 8) {
                            FileThumbnail(source: .image(url))
                            Text(verbatim: url.lastPathComponent)
                                .truncationMode(.middle).lineLimit(1).help(url.path)
                            Spacer(minLength: 0)
                            RemoveButton(label: "Retirer cette image") { batch.remove(url) }
                        }
                        .padding(.vertical, 3)
                    }
                    .toolList()
                    Divider()
                    options
                }
                .disabled(batch.progress != nil)
                BatchFooter(batch: batch, caffeine: app.caffeine, toPocket: app.addToPocket, export: {
                    if let folder = app.destination() { batch.convert(to: folder, settings: settings) }
                }, valid: settings.valid && webPAllowsExport, exportLabel: "Convertir…")
            }
        }
        .onChange(of: settings) { batch.resetResult() }
        .task(id: batch.items) {
            let files = batch.items
            let oversized = await Task.detached {
                files.count { url in
                    autoreleasepool {
                        (ImageEngine.maxDimension(at: url) ?? 0) > ImageEngine.webPMaxDimension
                    }
                }
            }.value
            if !Task.isCancelled { webPCheck = (files, oversized) }
        }
    }

    private var oversizedWebPCount: Int? {
        guard settings.format == .webp, !settings.resize,
              let webPCheck, webPCheck.files == batch.items else { return nil }
        return webPCheck.oversized
    }

    private var webPAllowsExport: Bool {
        guard settings.format == .webp, !settings.resize else { return true }
        guard let oversizedWebPCount else { return false }
        return oversizedWebPCount < batch.items.count
    }

    private var options: some View {
        VStack(spacing: ToolLayout.gap) {
            HStack(spacing: ToolLayout.gap) {
                optionLabel("Format")
                Picker("Format de sortie", selection: $settings.format) {
                    ForEach(ImageFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if settings.format != .png {
                HStack(spacing: ToolLayout.gap) {
                    optionLabel("Qualité")
                    Slider(value: $settings.quality, in: 0.05...1, step: 0.01)
                        .accessibilityLabel("Qualité de compression")
                        .accessibilityValue("\(qualityPercent) %")
                    Text("\(qualityPercent) %").monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
            HStack {
                Toggle("Limiter le grand côté", isOn: $settings.resize)
                Spacer()
                TextField("Pixels", text: $settings.dimension)
                    .frame(width: 70).multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .foregroundStyle(settings.valid ? Color.primary : Color.red)
                    .disabled(!settings.resize).accessibilityLabel("Limite en pixels")
                Text("px")
            }
            if !settings.valid {
                let maximum = settings.maximumDimension.formatted(.number.locale(Locale(identifier: "fr_FR")))
                FileMessage("Saisissez un nombre entier entre 1 et \(maximum) px.")
            }
            if let count = oversizedWebPCount, count > 0 {
                HStack {
                    FileMessage(count == 1
                        ? "1 image dépasse la limite WebP."
                        : "\(count) images dépassent la limite WebP.")
                    Spacer(minLength: 0)
                    Button("Limiter à 16 383 px") {
                        settings.dimension = String(ImageEngine.webPMaxDimension)
                        settings.resize = true
                    }
                }
            }
            Toggle("Supprimer les métadonnées", isOn: $settings.strip)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.regular)
    }

    private var qualityPercent: Int { Int((settings.quality * 100).rounded()) }

    private func optionLabel(_ label: String) -> some View {
        Text(label)
            .fixedSize()
            .frame(width: 53, alignment: .leading)
            .accessibilityHidden(true)
    }
}
