import SwiftUI

private extension PDFOperation {
    var title: String {
        switch self {
        case .merge: "Assembler en un PDF"
        case .split: "Créer un PDF par page"
        case .compress: "Compresser les pages en un PDF"
        case .extractImages: "Extraire les images intégrées"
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
                                detail: "Déposez vos PDF pour assembler, séparer ou compresser leurs pages, ou extraire leurs images.",
                                choose: app.chooseInputs)
                    .disabled(batch.progress != nil)
                if let progress = batch.progress { ProgressView(progress).controlSize(.small) }
                if let message = batch.message { FileMessage(message) }
            } else {
                Group {
                    BatchToolbar(label: batch.items.count == 1 ? "1 page" : "\(batch.items.count) pages",
                                 choose: app.chooseInputs, clear: batch.clear)
                    List(Array(batch.items.enumerated()), id: \.element) { index, page in
                        row(page, at: index)
                    }
                    .toolList()
                    Divider()
                    Picker("Opération", selection: $operation) {
                        ForEach(PDFOperation.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(batch.progress != nil)
                BatchFooter(batch: batch, caffeine: app.caffeine, toPocket: app.addToPocket, export: {
                    if let folder = app.destination() { batch.export(to: folder, operation: operation) }
                }, exportLabel: operation == .compress ? "Compresser…" : "Exporter…")
            }
        }
        .onChange(of: operation) { batch.resetResult() }
    }

    private func row(_ page: PDFPageRef, at index: Int) -> some View {
        HStack(spacing: 7) {
            FileThumbnail(source: .pdf(page))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: page.url.lastPathComponent)
                    .truncationMode(.middle).lineLimit(1).help(page.url.path)
                Text("Page \(page.index + 1)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            moveButton(index, offset: -1)
            moveButton(index, offset: 1)
            RemoveButton(label: "Retirer cette page") { batch.remove(page) }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Placer en premier") { batch.move(index, by: -index) }
            Button("Placer en dernier") { batch.move(index, by: batch.items.count - 1 - index) }
        }
    }

    private func moveButton(_ index: Int, offset: Int) -> some View {
        let title = offset < 0 ? "Monter la page" : "Descendre la page"
        return Button { batch.move(index, by: offset) } label: {
            Label(title, systemImage: offset < 0 ? "chevron.up" : "chevron.down")
                .labelStyle(.iconOnly).frame(width: 20, height: 24)
        }
        .buttonStyle(.borderless)
        .disabled(!batch.items.indices.contains(index + offset))
        .help(title)
    }
}
