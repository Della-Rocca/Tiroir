import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct PDFPageRef: Hashable, Sendable {
    let url: URL
    let index: Int
}

enum PDFOperation: CaseIterable, Sendable {
    case merge, split, compress, extractImages
}

enum PDFEngine {
    static func pages(in url: URL) throws -> [PDFPageRef] {
        let document = try open(url)
        return (0..<document.pageCount).map { PDFPageRef(url: url, index: $0) }
    }

    static func thumbnail(for page: PDFPageRef, maxPixels: Int = 144) -> CGImage? {
        guard let document = try? open(page.url),
              (0..<document.pageCount).contains(page.index),
              let source = document.page(at: page.index)?.pageRef else { return nil }
        let box = source.getBoxRect(.cropBox)
        let rotated = source.rotationAngle % 180 != 0
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let longestSide = max(size.width, size.height)
        let width = max(1, Int((size.width / longestSide * CGFloat(maxPixels)).rounded()))
        let height = max(1, Int((size.height / longestSide * CGFloat(maxPixels)).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.concatenate(source.getDrawingTransform(.cropBox, rect: frame, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(source)
        return context.makeImage()
    }

    static func export(_ pages: [PDFPageRef], operation: PDFOperation, to directory: URL) throws -> [URL] {
        try exportResult(pages, operation: operation, to: directory).files
    }

    static func exportResult(
        _ pages: [PDFPageRef], operation: PDFOperation, to directory: URL
    ) throws -> (files: [URL], inputBytes: Int64?) {
        guard !pages.isEmpty else { throw Failure.emptySelection }
        var documents: [URL: PDFDocument] = [:]
        // PDFPage only holds a weak reference to its document.
        defer { withExtendedLifetime(documents) {} }
        let sources = try pages.map { reference in
            let key = reference.url.standardizedFileURL
            let document = try documents[key] ?? open(reference.url)
            documents[key] = document
            let permitted = operation == .extractImages ? document.allowsCopying : document.allowsDocumentAssembly
            guard permitted else { throw Failure.restricted(reference.url) }
            guard (0..<document.pageCount).contains(reference.index),
                  let page = document.page(at: reference.index) else { throw Failure.missingPage(reference) }
            return page
        }

        do {
            let output = try ExportDirectory(directory)
            var inputBytes: Int64?
            switch operation {
            case .merge:
                try output.stage(try combined(sources).dataRepresentation(), named: "PDF fusionné", extension: "pdf")
            case .split:
                for (index, page) in sources.enumerated() {
                    try autoreleasepool {
                        try output.stage(try combined([page]).dataRepresentation(), named: "Page \(index + 1)", extension: "pdf")
                    }
                }
            case .compress:
                let url = pages[0].url.standardizedFileURL
                let wholeDocument = documents[url].flatMap { source in
                    pages.count == source.pageCount && pages.enumerated().allSatisfy {
                        $0.offset == $0.element.index && $0.element.url.standardizedFileURL == url
                    } ? source : nil
                }
                let original = wholeDocument.flatMap { source in
                    source.isEncrypted ? nil : try? Data(contentsOf: url, options: .mappedIfSafe)
                }
                if let original { inputBytes = Int64(original.count) }
                let document = try (original == nil ? nil : wholeDocument) ?? combined(sources)
                try output.stage(compressed(document, original: original), named: "PDF compressé", extension: "pdf")
            case .extractImages:
                let scanner = try PDFImageScanner()
                var count = 0
                for (index, page) in sources.enumerated() {
                    try autoreleasepool {
                        guard let pageRef = page.pageRef else { throw Failure.missingPage(pages[index]) }
                        try scanner.scan(pageRef, reference: pages[index]) { image, format in
                            count += 1
                            try output.stage(image, named: "Image \(count)", extension: format)
                        }
                    }
                }
                guard count > 0 else { throw Failure.noImages }
            }
            return (try output.publish(), inputBytes)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.output(directory)
        }
    }

    private static func open(_ url: URL) throws -> PDFDocument {
        guard url.isFileURL, let document = PDFDocument(url: url) else { throw Failure.invalid(url) }
        guard !document.isLocked else { throw Failure.locked(url) }
        guard document.pageCount > 0 else { throw Failure.invalid(url) }
        return document
    }

    private static func combined(_ pages: [PDFPage]) throws -> PDFDocument {
        let document = PDFDocument()
        for (index, page) in pages.enumerated() {
            guard let copy = page.copy() as? PDFPage else { throw Failure.encode }
            document.insert(copy, at: index)
        }
        return document
    }

    private static func compressed(_ document: PDFDocument, original: Data?) -> Data? {
        var smallest = original
        if let rewritten = document.dataRepresentation(),
           smallest.map({ rewritten.count < $0.count }) ?? true {
            smallest = rewritten
        }
        if let optimized = document.dataRepresentation(options: [
            PDFDocumentWriteOption.saveImagesAsJPEGOption: true,
            PDFDocumentWriteOption.optimizeImagesForScreenOption: true
        ]), smallest.map({ optimized.count < $0.count }) ?? true {
            smallest = optimized
        }
        return smallest
    }

    fileprivate enum Failure: LocalizedError {
        case invalid(URL), locked(URL), restricted(URL), emptySelection, missingPage(PDFPageRef)
        case encode, noImages, unreadableImage(PDFPageRef), output(URL)

        var errorDescription: String? {
            switch self {
            case .invalid(let url): return "Impossible de lire le PDF « \(url.lastPathComponent) »."
            case .locked(let url): return "Le PDF « \(url.lastPathComponent) » est verrouillé par un mot de passe."
            case .restricted(let url): return "Les permissions du PDF « \(url.lastPathComponent) » interdisent cette opération."
            case .emptySelection: return "Sélectionnez au moins une page."
            case .missingPage(let ref): return "Une page sélectionnée est introuvable dans « \(ref.url.lastPathComponent) »."
            case .encode: return "Impossible de créer le fichier exporté."
            case .noImages: return "Aucune image intégrée à extraire dans les pages sélectionnées."
            case .unreadableImage(let ref): return "Impossible de lire une image intégrée à la page \(ref.index + 1) de « \(ref.url.lastPathComponent) »."
            case .output(let url): return "Impossible d’écrire dans le dossier « \(url.lastPathComponent) »."
            }
        }
    }
}

private final class ExportDirectory {
    private let destination: URL
    private let temporary: URL
    private var files: [(url: URL, name: String, ext: String)] = []

    init(_ destination: URL) throws {
        guard destination.isFileURL else { throw PDFEngine.Failure.output(destination) }
        self.destination = destination
        temporary = destination.appendingPathComponent(".tiroir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: temporary)
    }

    func stage(_ data: Data?, named name: String, extension ext: String) throws {
        guard let data, !data.isEmpty else { throw PDFEngine.Failure.encode }
        let url = temporary.appendingPathComponent(String(files.count))
        try data.write(to: url, options: .withoutOverwriting)
        files.append((url, name, ext))
    }

    func publish() throws -> [URL] {
        var published: [URL] = []
        do {
            for file in files {
                var suffix = 1
                while true {
                    let name = suffix == 1 ? file.name : "\(file.name) (\(suffix))"
                    let url = destination.appendingPathComponent(name).appendingPathExtension(file.ext)
                    // Reserve the name as part of the move, including under concurrent exports.
                    let code = file.url.withUnsafeFileSystemRepresentation { source in
                        url.withUnsafeFileSystemRepresentation { target in
                            guard let source, let target else { return EINVAL }
                            return renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                        }
                    }
                    if code == 0 {
                        published.append(url)
                        break
                    }
                    guard code == EEXIST else { throw PDFEngine.Failure.output(destination) }
                    suffix += 1
                }
            }
        } catch {
            for url in published { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return published
    }
}

private final class PDFImageScanner {
    private let operators: CGPDFOperatorTableRef
    private var images: [(CGPDFStreamRef, CGPDFContentStreamRef)] = []
    private var seenImages: Set<CGPDFStreamRef> = []
    private var forms: [CGPDFContentStreamRef] = []
    private var activeForms: Set<CGPDFStreamRef> = []
    private var activeResources: CGPDFDictionaryRef?
    private var failed = false

    init() throws {
        guard let operators = CGPDFOperatorTableCreate() else { throw PDFEngine.Failure.encode }
        self.operators = operators
        CGPDFOperatorTableSetCallback(operators, "Do") { scanner, info in
            guard let info else { return }
            Unmanaged<PDFImageScanner>.fromOpaque(info).takeUnretainedValue().readXObject(scanner)
        }
    }

    deinit {
        CGPDFOperatorTableRelease(operators)
    }

    func scan(_ page: CGPDFPage, reference: PDFPageRef, emit: (Data, String) throws -> Void) throws {
        let content = CGPDFContentStreamCreateWithPage(page)
        defer {
            images.removeAll(keepingCapacity: true)
            seenImages.removeAll(keepingCapacity: true)
            forms.reversed().forEach(CGPDFContentStreamRelease)
            forms.removeAll(keepingCapacity: true)
            CGPDFContentStreamRelease(content)
        }
        failed = false
        read(content, resources: Self.pageResources(page))
        guard !failed else { throw PDFEngine.Failure.unreadableImage(reference) }
        for (stream, resources) in images {
            try autoreleasepool {
                guard let image = PDFImage(stream, resources: resources), let (data, format) = image.encoded() else {
                    throw PDFEngine.Failure.unreadableImage(reference)
                }
                try emit(data, format)
            }
        }
    }

    private func read(_ content: CGPDFContentStreamRef, resources: CGPDFDictionaryRef?) {
        let previousResources = activeResources
        activeResources = resources
        let scanner = CGPDFScannerCreate(content, operators, Unmanaged.passUnretained(self).toOpaque())
        defer {
            CGPDFScannerRelease(scanner)
            activeResources = previousResources
        }
        if !CGPDFScannerScan(scanner) { failed = true }
    }

    private func readXObject(_ scanner: CGPDFScannerRef) {
        guard !failed else { return }
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name else { return }
        let content = CGPDFScannerGetContentStream(scanner)
        var stream: CGPDFStreamRef?
        guard let object = CGPDFContentStreamGetResource(content, "XObject", name),
              CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
        switch String(cString: subtype) {
        case "Image":
            if seenImages.insert(stream).inserted { images.append((stream, content)) }
        case "Form":
            guard activeForms.count < 64, activeForms.insert(stream).inserted else {
                failed = true
                return
            }
            defer { activeForms.remove(stream) }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            guard let resources = resources ?? activeResources else {
                failed = true
                return
            }
            let form = CGPDFContentStreamCreateWithStream(stream, resources, content)
            forms.append(form)
            read(form, resources: resources)
        default:
            break
        }
    }

    private static func pageResources(_ page: CGPDFPage) -> CGPDFDictionaryRef? {
        var current = page.dictionary
        var visited: Set<CGPDFDictionaryRef> = []
        while let dictionary = current, visited.insert(dictionary).inserted {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources) { return resources }
            current = nil
            CGPDFDictionaryGetDictionary(dictionary, "Parent", &current)
        }
        return nil
    }
}

private struct PDFImage {
    let dictionary: CGPDFDictionaryRef
    let resources: CGPDFContentStreamRef
    let data: Data
    let format: CGPDFDataFormat
    let width: Int
    let height: Int

    init?(_ stream: CGPDFStreamRef, resources: CGPDFContentStreamRef) {
        guard let dictionary = CGPDFStreamGetDictionary(stream) else { return nil }
        var width = 0
        var height = 0
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), width > 0,
              CGPDFDictionaryGetInteger(dictionary, "Height", &height), height > 0 else { return nil }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format), CFDataGetLength(data) > 0 else { return nil }
        self.dictionary = dictionary
        self.resources = resources
        self.data = data as Data
        self.format = format
        self.width = width
        self.height = height
    }

    func encoded() -> (Data, String)? {
        var mask: CGPDFStreamRef?
        var softMask: CGPDFStreamRef?
        CGPDFDictionaryGetStream(dictionary, "Mask", &mask)
        CGPDFDictionaryGetStream(dictionary, "SMask", &softMask)
        let colorKey = numbers("Mask")
        let decode = numbers("Decode")
        var imageMask: CGPDFBoolean = 0
        CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &imageMask)
        var image: CGImage?

        if imageMask != 0 {
            // Stencils have no stored paint color. Export the silhouette in black.
            guard let alpha = stencil() else { return nil }
            let row = (width - 1) / 8 + 1
            let (length, overflow) = row.multipliedReportingOverflow(by: height)
            guard !overflow, length <= data.count, let provider = CGDataProvider(data: Data(count: length) as CFData),
                  let black = CGImage(
                    width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: row,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
                  ) else { return nil }
            image = black.masking(alpha)
        } else if format == .raw {
            var space: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(dictionary, "ColorSpace", &space), let space,
                  let colors = colorSpace(space) else { return nil }
            image = bitmap(colors, decode: decode)
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  decoded.width == width, decoded.height == height else { return nil }
            if format == .jpegEncoded, mask == nil, softMask == nil, colorKey == nil {
                return (data, "jpg")
            }
            image = decoded
        }

        guard var result = image else { return nil }
        if let softMask {
            guard let alpha = PDFImage(softMask, resources: resources),
                  let grayscale = alpha.bitmap(CGColorSpaceCreateDeviceGray(), decode: alpha.numbers("Decode")),
                  let masked = result.masking(grayscale) else { return nil }
            result = masked
        } else if let mask {
            guard let alpha = PDFImage(mask, resources: resources)?.stencil(),
                  let masked = result.masking(alpha) else { return nil }
            result = masked
        } else if let colorKey {
            guard colorKey.count == 2 * (result.colorSpace?.numberOfComponents ?? 0),
                  let masked = result.copy(maskingColorComponents: colorKey)
            else { return nil }
            result = masked
        }
        let hasMask = imageMask != 0 || mask != nil || softMask != nil || colorKey != nil
        if !hasMask, let png = Self.png(result) { return (png, "png") }
        // Resolve Quartz masks into an alpha channel before passing the bitmap to ImageIO.
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(result, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let converted = context.makeImage(), let png = Self.png(converted) else { return nil }
        return (png, "png")
    }

    private func bitmap(_ space: CGColorSpace, decode: [CGFloat]?) -> CGImage? {
        guard format == .raw, let provider = CGDataProvider(data: data as CFData) else { return nil }
        var bits = 0
        guard CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits), [1, 2, 4, 8, 16].contains(bits),
              decode == nil || decode?.count == 2 * space.numberOfComponents else { return nil }
        let bitsPerPixel = bits * space.numberOfComponents
        guard let stride = stride(bitsPerPixel) else { return nil }
        let decodeSamples = decode ?? []
        return decodeSamples.withUnsafeBufferPointer { samples in
            CGImage(
                width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bitsPerPixel, bytesPerRow: stride,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: samples.isEmpty ? nil : samples.baseAddress,
                shouldInterpolate: false, intent: .defaultIntent
            )
        }
    }

    private func stencil() -> CGImage? {
        guard format == .raw, let bytesPerRow = stride(1), let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        let decode = numbers("Decode") ?? [0, 1]
        guard decode.count == 2 else { return nil }
        return decode.withUnsafeBufferPointer {
            CGImage(maskWidth: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1,
                    bytesPerRow: bytesPerRow, provider: provider, decode: $0.baseAddress, shouldInterpolate: false)
        }
    }

    private func stride(_ bitsPerPixel: Int) -> Int? {
        let (rowBits, overflow) = width.multipliedReportingOverflow(by: bitsPerPixel)
        guard !overflow, rowBits > 0 else { return nil }
        let row = (rowBits - 1) / 8 + 1
        return row <= data.count / height ? row : nil
    }

    private func numbers(_ key: String) -> [CGFloat]? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, key, &array), let array else { return nil }
        let count = CGPDFArrayGetCount(array)
        guard count > 0, count <= 32 else { return [] }
        var numbers: [CGFloat] = []
        for index in 0..<count {
            var number: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &number), number.isFinite else { return [] }
            numbers.append(number)
        }
        return numbers
    }

    private func colorSpace(_ object: CGPDFObjectRef, depth: Int = 0) -> CGColorSpace? {
        guard depth < 8 else { return nil }
        var name: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &name), let name {
            switch String(cString: name) {
            case "DeviceGray", "G": return CGColorSpaceCreateDeviceGray()
            case "DeviceRGB", "RGB": return CGColorSpaceCreateDeviceRGB()
            case "DeviceCMYK", "CMYK": return CGColorSpaceCreateDeviceCMYK()
            default:
                guard let resource = CGPDFContentStreamGetResource(resources, "ColorSpace", name) else { return nil }
                return colorSpace(resource, depth: depth + 1)
            }
        }

        var array: CGPDFArrayRef?
        guard CGPDFObjectGetValue(object, .array, &array), let array,
              CGPDFArrayGetName(array, 0, &name), let name else { return nil }
        switch String(cString: name) {
        case "CalGray": return CGColorSpaceCreateDeviceGray()
        case "CalRGB": return CGColorSpaceCreateDeviceRGB()
        case "ICCBased":
            var stream: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            guard CGPDFArrayGetStream(array, 1, &stream), let stream,
                  let profile = CGPDFStreamCopyData(stream, &format), format == .raw else { return nil }
            if let space = CGColorSpace(iccData: profile) { return space }
            var alternate: CGPDFObjectRef?
            guard let profileDictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetObject(profileDictionary, "Alternate", &alternate),
                  let alternate else { return nil }
            return colorSpace(alternate, depth: depth + 1)
        case "Indexed", "I":
            var base: CGPDFObjectRef?
            var last = 0
            guard CGPDFArrayGetObject(array, 1, &base), let base,
                  let baseColor = colorSpace(base, depth: depth + 1),
                  CGPDFArrayGetInteger(array, 2, &last), (0...255).contains(last) else { return nil }
            return indexedColorSpace(array, base: baseColor, last: last)
        default:
            return nil
        }
    }

    private func indexedColorSpace(_ array: CGPDFArrayRef, base: CGColorSpace, last: Int) -> CGColorSpace? {
        let required = (last + 1) * base.numberOfComponents
        var string: CGPDFStringRef?
        if CGPDFArrayGetString(array, 3, &string), let string,
           CGPDFStringGetLength(string) >= required, let bytes = CGPDFStringGetBytePtr(string) {
            return CGColorSpace(indexedBaseSpace: base, last: last, colorTable: bytes)
        }
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        guard CGPDFArrayGetStream(array, 3, &stream), let stream,
              let data = CGPDFStreamCopyData(stream, &format), format == .raw, CFDataGetLength(data) >= required,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        return CGColorSpace(indexedBaseSpace: base, last: last, colorTable: bytes)
    }

    private static func png(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
