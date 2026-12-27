import CoreGraphics

final class ScrollStitcher {
    enum Update: Equatable { case added, unchanged, noMatch, limitReached }
    enum ImageError: Error { case noCapture, bitmapUnavailable }

    private static let maximumHeight = 30_000
    private static let maximumPixels = 32_000_000
    private static let rgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private(set) var height = 0
    private var bands: [CGImage] = []
    private var previous: Fingerprint?

    func append(_ image: CGImage) throws -> Update {
        let width = image.width
        guard let first = bands.first, let previous else {
            guard image.height <= Self.maximumHeight, width <= Self.maximumPixels / image.height else {
                return .limitReached
            }
            let fingerprint = try Fingerprint(image)
            let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? Self.rgb
            let first = try Self.copy(image, colorSpace: colorSpace)
            bands.append(first)
            self.previous = fingerprint
            height = first.height
            return .added
        }
        guard width == first.width, image.height == previous.height else { return .noMatch }
        let current = try Fingerprint(image)
        if current.digest == previous.digest { return .unchanged }
        guard let offset = previous.offset(to: current), offset >= 0 else { return .noMatch }
        if offset == 0 { return .unchanged }

        let nextHeight = height + offset
        guard nextHeight <= Self.maximumHeight, width <= Self.maximumPixels / nextHeight else {
            return .limitReached
        }
        let rect = CGRect(x: 0, y: image.height - offset, width: width, height: offset)
        guard let crop = image.cropping(to: rect) else { throw ImageError.bitmapUnavailable }
        // A cropped CGImage may still retain the entire screen capture's buffer.
        bands.append(try Self.copy(crop, colorSpace: first.colorSpace ?? Self.rgb))
        self.previous = current
        height = nextHeight
        return .added
    }

    func result() throws -> CGImage {
        guard let first = bands.first else { throw ImageError.noCapture }
        if bands.count == 1 { return first }
        let context = try Self.bitmap(width: first.width, height: height, colorSpace: first.colorSpace ?? Self.rgb)
        var bottom = height
        for band in bands {
            bottom -= band.height
            context.draw(band, in: CGRect(x: 0, y: bottom, width: band.width, height: band.height))
        }
        guard let result = context.makeImage() else { throw ImageError.bitmapUnavailable }
        return result
    }

    private static func bitmap(width: Int, height: Int, colorSpace: CGColorSpace) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo) else {
            throw ImageError.bitmapUnavailable
        }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        return context
    }

    private static func copy(_ image: CGImage, colorSpace: CGColorSpace) throws -> CGImage {
        let context = try bitmap(width: image.width, height: image.height, colorSpace: colorSpace)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let copy = context.makeImage() else { throw ImageError.bitmapUnavailable }
        return copy
    }

    private struct Fingerprint {
        private static let sectionCount = 4
        let width: Int
        let height: Int
        let digest: Int
        let edges: [UInt8]
        let rows: [UInt16]

        init(_ image: CGImage) throws {
            let sampleWidth = min(96, image.width)
            let height = image.height
            let margin = min(max(1, sampleWidth / 24), (sampleWidth - 1) / 2)
            let width = sampleWidth - 2 * margin
            var pixels = [UInt32](repeating: 0, count: sampleWidth * height)
            try pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: sampleWidth, height: height,
                                              bitsPerComponent: 8, bytesPerRow: 4 * sampleWidth,
                                              space: ScrollStitcher.rgb, bitmapInfo: ScrollStitcher.bitmapInfo) else {
                    throw ImageError.bitmapUnavailable
                }
                let rect = CGRect(x: 0, y: 0, width: sampleWidth, height: height)
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fill(rect)
                context.interpolationQuality = .high
                context.draw(image, in: rect)
            }
            var hasher = Hasher()
            pixels.withUnsafeBytes { hasher.combine(bytes: $0) }
            var edges = [UInt8](repeating: 0, count: width * height)
            var rows = [UInt16](repeating: 0, count: Self.sectionCount * height)
            let sectionWidth = (width + Self.sectionCount - 1) / Self.sectionCount
            for y in 0..<height {
                let upper = max(0, y - 2) * sampleWidth
                let lower = min(height - 1, y + 2) * sampleWidth
                let middle = y * sampleWidth
                for x in 0..<width {
                    let column = x + margin
                    let left = middle + max(0, column - 1)
                    let right = middle + min(sampleWidth - 1, column + 1)
                    let horizontal = Self.difference(pixels[left], pixels[right])
                    let vertical = Self.difference(pixels[upper + column], pixels[lower + column])
                    let edge = UInt8(max(0, max(horizontal, vertical) - 8))
                    edges[y * width + x] = edge
                    rows[y * Self.sectionCount + x / sectionWidth] += UInt16(edge)
                }
            }
            self.width = width
            self.height = height
            self.digest = hasher.finalize()
            self.edges = edges
            self.rows = rows
        }

        private static func difference(_ first: UInt32, _ second: UInt32) -> Int {
            let blue = abs(Int(first & 255) - Int(second & 255))
            let green = abs(Int((first >> 8) & 255) - Int((second >> 8) & 255))
            let red = abs(Int((first >> 16) & 255) - Int((second >> 16) & 255))
            return max(blue, green, red)
        }

        func offset(to other: Fingerprint) -> Int? {
            let maxShift = height - max(height / 4, min(height, 32))
            var rough: [(offset: Int, error: Double)] = []
            // Look in both directions so an upward scroll can compete with coincidental forward matches.
            for offset in -maxShift...maxShift {
                if let error = error(at: offset, to: other, fine: false), error <= 0.48 {
                    rough.append((offset, error))
                }
            }
            rough.sort { $0.error < $1.error }
            var peaks: [Int] = []
            var candidates: Set<Int> = [0]
            for match in rough where !peaks.contains(where: { abs($0 - match.offset) <= 3 }) {
                peaks.append(match.offset)
                let lower = max(-maxShift, match.offset - 2)
                let upper = min(maxShift, match.offset + 2)
                candidates.formUnion(lower...upper)
                if peaks.count == 12 { break }
            }
            let fine: [(offset: Int, error: Double)] = candidates.compactMap { offset in
                error(at: offset, to: other, fine: true).map { (offset, $0) }
            }
            guard let best = fine.min(by: { $0.error < $1.error }), best.error <= 0.30 else { return nil }
            let ambiguous = fine.contains { candidate in
                guard candidate.offset != best.offset else { return false }
                let nearby = abs(candidate.offset - best.offset) <= 2
                return candidate.error < best.error + (nearby ? 0.005 : 0.035)
            }
            return ambiguous ? nil : best.offset
        }

        private func error(at offset: Int, to other: Fingerprint, fine: Bool) -> Double? {
            let overlap = height - abs(offset)
            let margin = min(24, max(2, overlap / 30))
            let count = overlap - 2 * margin
            guard count > 0 else { return nil }
            let first = max(0, offset) + margin
            let second = max(0, -offset) + margin
            let sampleLimit = fine ? 240 : 112
            let step = (count + sampleLimit - 1) / sampleLimit
            let columns = fine ? width : Self.sectionCount
            var totalError = 0
            var totalSignal = 0
            var matchingRows = 0
            var sampledRows = 0
            for row in stride(from: 0, to: count, by: step) {
                // Spread samples within each interval so regularly spaced text does not hide between them.
                let sample = min(count - 1, row + (sampledRows * 13) % step)
                let old = (first + sample) * columns
                let new = (second + sample) * columns
                var difference = 0
                var signal = 0
                for column in 0..<columns {
                    let a = fine ? Int(edges[old + column]) : Int(rows[old + column])
                    let b = fine ? Int(other.edges[new + column]) : Int(other.rows[new + column])
                    signal += a + b
                    difference += abs(a - b)
                }
                totalSignal += signal
                totalError += difference
                if signal - difference >= 3 * width, 5 * difference <= 2 * signal { matchingRows += 1 }
                sampledRows += 1
            }
            guard matchingRows >= min(6, max(2, sampledRows / 32)),
                  totalSignal - totalError >= width * sampledRows else { return nil }
            // Flat margins add no confidence. Normalize the error only by visible structure.
            return Double(totalError) / Double(totalSignal)
        }
    }
}
