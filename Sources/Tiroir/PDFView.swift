import SwiftUI

private extension PDFOperation {
    var title: String {
        switch self {
        case .merge: "Fusionner"
        case .split: "Séparer"
        case .compress: "Compresser"
        case .extractImages: "Extraire les images"
        }
    }

    var detail: String {
        switch self {
        case .merge: "Un PDF avec les pages dans l’ordre de la liste."
        case .split: "Un PDF par page."
        case .compress: "Un PDF compressé avec les pages de la liste."
        case .extractImages: "Les images intégrées aux pages de la liste."
        }
    }
}

struct PDFToolsView: View {
    let app: Tiroir
    @ObservedObject var batch: FileBatch<PDFPageRef>
    @Binding var operation: PDFOperation

    var body: some View {
        ToolStack {
            if batch.items.isEmpty {
                FilePlaceholder(icon: "doc.richtext", title: "Organiser des PDF",
                                detail: "Déposez vos PDF pour fusionner, séparer ou compresser leurs pages, ou extraire leurs images.",
                                choose: app.chooseInputs)
                    .disabled(batch.progress != nil)
                if let progress = batch.progress { ProgressView(progress).controlSize(.small) }
                if let message = batch.message { FileMessage(message) }
            } else {
                Group {
                    BatchToolbar(label: batch.items.count == 1 ? "1 page" : "\(batch.items.count) pages",
                                 choose: app.chooseInputs, clear: batch.clear)
                    List {
                        ForEach(Array(batch.items.enumerated()), id: \.element) { index, page in
                            row(page, at: index)
                        }
                        .onMove(perform: reorder)
                    }
                    .toolList()
                    Divider()
                    operations
                }
                .disabled(batch.progress != nil)
                BatchFooter(batch: batch, caffeine: app.caffeine, toPocket: app.addToPocket, export: {
                    if let folder = app.destination() { batch.export(to: folder, operation: operation) }
                }, exportLabel: operation == .extractImages ? "Extraire…" : "\(operation.title)…")
            }
        }
        .onChange(of: operation) { batch.resetResult() }
    }

    private var operations: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Opération PDF", selection: $operation) {
                ForEach(PDFOperation.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.regular)
            Text(operation.detail).toolHint()
        }
    }

    private func row(_ page: PDFPageRef, at index: Int) -> some View {
        HStack(spacing: ToolLayout.gap) {
            Text("\(index + 1)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 17, alignment: .trailing)
                .accessibilityLabel("Position \(index + 1)")
            FileThumbnail(source: .pdf(page))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: page.url.lastPathComponent)
                    .truncationMode(.middle).lineLimit(1).help(page.url.path)
                Text("Page \(page.index + 1)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                moveButton(index, offset: -1)
                moveButton(index, offset: 1)
                RemoveButton(label: "Retirer cette page", width: 28, height: 28) { batch.remove(page) }
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Placer en premier") { batch.move(index, by: -index) }
                .disabled(index == 0)
            Button("Placer en dernier") { batch.move(index, by: batch.items.count - 1 - index) }
                .disabled(index == batch.items.count - 1)
        }
    }

    private func reorder(from offsets: IndexSet, to destination: Int) {
        guard batch.progress == nil, offsets.count == 1, let source = offsets.first else { return }
        let target = destination > source ? destination - 1 : destination
        guard target != source else { return }
        batch.move(source, by: target - source)
    }

    private func moveButton(_ index: Int, offset: Int) -> some View {
        let title = offset < 0 ? "Monter la page" : "Descendre la page"
        return Button { batch.move(index, by: offset) } label: {
            Label(title, systemImage: offset < 0 ? "chevron.up" : "chevron.down")
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!batch.items.indices.contains(index + offset))
        .help(title)
    }
}
