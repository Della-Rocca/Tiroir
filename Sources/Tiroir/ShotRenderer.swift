import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class ShotRenderer {
    private enum RenderError: Error {
        case invalidPNG, emptyCrop, bitmapCreation, pngEncoding
    }

    private enum Redaction: Hashable {
        case blur, pixelate
    }

    private struct FilterTile: Hashable {
        let redaction: Redaction
        let strength: CGFloat
        let x: Int
        let y: Int
    }

    private enum FilterResult {
        case image(CGImage)
        case unavailable
    }

    private struct ColorTile {
        let rect: CGRect
        let bitmap: CGContext
    }

    private static let filterTileSize = 512
    // RGBA8 tiles are at most 1 MiB each. Failed renders occupy a slot as well.
    private static let filterTileLimit = 64
    private static let colorTileSize = 128
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let rgba = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    let image: CGImage

    var bounds: CGRect {
        CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])
    private var filterTiles: [FilterTile: FilterResult] = [:]
    private var filterRecency: [FilterTile] = []
    private var colorTile: ColorTile?

    init(png: Data) throws {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let original = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw RenderError.invalidPNG
        }
        image = original
    }

    func draw(in context: CGContext, marks: [ShotMark], visible: CGRect) {
        let region = bounds.intersection(visible).intersection(context.boundingBoxOfClipPath)
        guard !region.isEmpty else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: region)
        drawImage(image, in: context, at: bounds)

        // Filters sample the original. Draw them below annotations so they cannot
        // paint source pixels back over an opaque mask, regardless of creation order.
        for mark in marks where mark.tool.isFilter {
            drawRedaction(mark.tool == .blur ? .blur : .pixelate, mark: mark, in: context, visible: region)
        }
        for mark in marks where !mark.tool.isFilter {
            mark.draw(in: context)
        }
    }

    func png(marks: [ShotMark], crop: CGRect) throws -> Data {
        guard !crop.isNull, !crop.isInfinite,
              crop.minX.isFinite, crop.minY.isFinite, crop.maxX.isFinite, crop.maxY.isFinite else {
            throw RenderError.emptyCrop
        }
        let clipped = bounds.intersection(crop.standardized)
        guard !clipped.isEmpty else { throw RenderError.emptyCrop }
        let rect = clipped.integral

        guard let bitmap = Self.bitmap(width: Int(rect.width), height: Int(rect.height)) else {
            throw RenderError.bitmapCreation
        }
        bitmap.translateBy(x: -rect.minX, y: rect.maxY)
        bitmap.scaleBy(x: 1, y: -1)
        draw(in: bitmap, marks: marks, visible: rect)

        let data = NSMutableData()
        guard let flattened = bitmap.makeImage(),
              let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.png.identifier as CFString, 1, nil
              ) else {
            throw RenderError.pngEncoding
        }
        CGImageDestinationAddImage(destination, flattened, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.pngEncoding }
        return data as Data
    }

    func hex(at point: CGPoint) -> String? {
        guard point.x.isFinite, point.y.isFinite, bounds.contains(point) else { return nil }

        if colorTile?.rect.contains(point) != true {
            let size = Self.colorTileSize
            let x = Int(point.x) / size * size
            let y = Int(point.y) / size * size
            let rect = bounds.intersection(CGRect(x: x, y: y, width: size, height: size))
            guard let portion = image.cropping(to: rect),
                  let bitmap = Self.bitmap(width: portion.width, height: portion.height) else { return nil }
            bitmap.draw(portion, in: CGRect(x: 0, y: 0, width: portion.width, height: portion.height))
            colorTile = ColorTile(rect: rect, bitmap: bitmap)
        }

        guard let tile = colorTile, let data = tile.bitmap.data else { return nil }
        let x = Int(point.x - tile.rect.minX)
        let y = Int(point.y - tile.rect.minY)
        let rgba = data.advanced(by: y * tile.bitmap.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        let alpha = Int(rgba[3])
        guard alpha > 0 else { return "#000000" }

        func channel(_ index: Int) -> Int {
            min(255, (Int(rgba[index]) * 255 + alpha / 2) / alpha)
        }
        return String(format: "#%02X%02X%02X", channel(0), channel(1), channel(2))
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: sRGB, bitmapInfo: rgba)
    }

    private func drawImage(_ image: CGImage, in context: CGContext, at rect: CGRect) {
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private func drawRedaction(_ redaction: Redaction, mark: ShotMark, in context: CGContext, visible: CGRect) {
        let mask = bounds.intersection(mark.bounds)
        guard !mask.isEmpty else { return }
        let region = mask.integral.intersection(visible)
        guard !region.isEmpty else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: region)
        // Filtered pixels replace the original even when the PNG contains transparency.
        context.setBlendMode(.copy)
        context.setShouldAntialias(false)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)

        let strength = mark.width.isFinite ? min(64, max(1, mark.width)) : 6
        let size = Self.filterTileSize
        let startX = Int(region.minX) / size * size
        let startY = Int(region.minY) / size * size
        for y in stride(from: startY, to: Int(ceil(region.maxY)), by: size) {
            for x in stride(from: startX, to: Int(ceil(region.maxX)), by: size) {
                let key = FilterTile(redaction: redaction, strength: strength, x: x, y: y)
                let tile = bounds.intersection(CGRect(x: x, y: y, width: size, height: size))
                switch filteredTile(key, rect: tile) {
                case let .image(filtered): drawImage(filtered, in: context, at: tile)
                case .unavailable: context.fill(tile)
                }
            }
        }
    }

    private func filteredTile(_ key: FilterTile, rect: CGRect) -> FilterResult {
        if let result = filterTiles[key] {
            if let index = filterRecency.firstIndex(of: key) {
                filterRecency.remove(at: index)
            }
            filterRecency.append(key)
            return result
        }

        let result = renderTile(key, rect: rect)
        if filterRecency.count == Self.filterTileLimit {
            filterTiles.removeValue(forKey: filterRecency.removeFirst())
        }
        filterTiles[key] = result
        filterRecency.append(key)
        return result
    }

    private func renderTile(_ key: FilterTile, rect: CGRect) -> FilterResult {
        // Keep enough source pixels around each tile for both kernels while bounding
        // the size of the image that Core Image needs to upload.
        let margin = ceil(key.strength * (key.redaction == .blur ? 6 : 2))
        let inputRect = bounds.intersection(rect.insetBy(dx: -margin, dy: -margin))
        guard let input = image.cropping(to: inputRect) else { return .unavailable }

        // Core Image uses bottom-left coordinates. A shared origin keeps the pixel
        // grid and filter coordinates consistent across crops and tile boundaries.
        let source = CIImage(cgImage: input).transformed(by: CGAffineTransform(
            translationX: inputRect.minX, y: bounds.maxY - inputRect.maxY
        )).clampedToExtent()
        let extent = CGRect(x: rect.minX, y: bounds.maxY - rect.maxY, width: rect.width, height: rect.height)
        let filtered: CIImage
        switch key.redaction {
        case .blur:
            filtered = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: key.strength])
        case .pixelate:
            filtered = source.applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: key.strength * 2,
                kCIInputCenterKey: CIVector(x: 0, y: bounds.maxY)
            ])
        }

        guard let output = ciContext.createCGImage(filtered, from: extent, format: .RGBA8, colorSpace: Self.sRGB) else {
            return .unavailable
        }
        return .image(output)
    }
}
