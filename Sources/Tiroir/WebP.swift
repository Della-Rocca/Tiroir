import Accelerate
import Foundation
import ImageIO
import libwebp

private enum WebPError: LocalizedError {
    case dimensions, encoding
    var errorDescription: String? {
        switch self {
        case .dimensions: "Limitez le grand côté à 16 383 px pour le WebP."
        case .encoding: "Impossible de créer l’image WebP."
        }
    }
}

func encodeWebP(_ image: CGImage, quality: Double, metadata: [CFString: Any]?) throws -> Data {
    let width = image.width, height = image.height
    guard max(width, height) <= WEBP_MAX_DIMENSION else { throw WebPError.dimensions }
    guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: rgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let bytes = context.data else { throw WebPError.encoding }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    // Core Graphics prémultiplie les composantes, libwebp attend un alpha droit.
    var source = vImage_Buffer(data: bytes, height: UInt(height), width: UInt(width), rowBytes: width * 4)
    var destination = source
    guard vImageUnpremultiplyData_RGBA8888(&source, &destination, 0) == kvImageNoError else {
        throw WebPError.encoding
    }
    var result: UnsafeMutablePointer<UInt8>?
    var count = withExtendedLifetime(context) {
        WebPEncodeRGBA(bytes.assumingMemoryBound(to: UInt8.self), Int32(width), Int32(height),
                       Int32(4 * width), Float(quality * 100), &result)
    }
    // Les aplats des captures et des schémas sont souvent plus légers sans perte.
    // Éviter le second encodage sur les photos et les très grandes images.
    if width * height <= 8_000_000, count > 0 {
        withExtendedLifetime(context) {
            let pixels = bytes.assumingMemoryBound(to: UInt8.self)
            let step = max(1, width * height / 512)
            var flat = 0, sampled = 0
            for i in stride(from: 1, to: width * height, by: step) {
                sampled += 1
                if memcmp(pixels + i * 4, pixels + (i - 1) * 4, 4) == 0 { flat += 1 }
            }
            guard sampled > 0, flat * 2 >= sampled else { return }
            var alternative: UnsafeMutablePointer<UInt8>?
            let size = WebPEncodeLosslessRGBA(pixels, Int32(width), Int32(height), Int32(4 * width), &alternative)
            if let alternative, size > 0, size < count {
                WebPFree(result)
                result = alternative
                count = size
            } else {
                WebPFree(alternative)
            }
        }
    }
    guard let result, count > 0 else { throw WebPError.encoding }
    defer { WebPFree(result) }
    guard let metadata, let xmp = webPMetadata(metadata) else { return Data(bytes: result, count: count) }

    var input = WebPData(bytes: result, size: count)
    guard let mux = WebPMuxCreate(&input, 0) else { throw WebPError.encoding }
    defer { WebPMuxDelete(mux) }
    let status = xmp.withUnsafeBytes { bytes in
        var chunk = WebPData(bytes: bytes.bindMemory(to: UInt8.self).baseAddress, size: bytes.count)
        return WebPMuxSetChunk(mux, "XMP ", &chunk, 1)
    }
    var output = WebPData()
    guard status == WEBP_MUX_OK, WebPMuxAssemble(mux, &output) == WEBP_MUX_OK else {
        throw WebPError.encoding
    }
    defer { WebPDataClear(&output) }
    return Data(bytes: output.bytes, count: output.size)
}

private func webPMetadata(_ properties: [CFString: Any]) -> Data? {
    let metadata = CGImageMetadataCreateMutable()
    for group in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary,
                  kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary] {
        guard let fields = properties[group] as? [CFString: Any] else { continue }
        for (key, value) in fields where key != kCGImagePropertyTIFFOrientation {
            CGImageMetadataSetValueMatchingImageProperty(metadata, group, key, value as CFTypeRef)
        }
    }
    return CGImageMetadataCreateXMPData(metadata, nil) as Data?
}
