import Foundation
import ImageIO
import Vision

enum TextRecognition {
    private static let bandHeight = 3_072
    private static let overlapHeight = 384

    private struct Line {
        let text: String
        let bounds: CGRect
        let edgeDistance: CGFloat

        func overlaps(_ other: Line) -> Bool {
            let shared = bounds.intersection(other.bounds)
            return shared.width > min(bounds.width, other.bounds.width) * 0.5
                && shared.height > min(bounds.height, other.bounds.height) * 0.6
        }
    }

    static func readText(in png: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CocoaError(.fileReadCorruptFile) }

        if image.height <= bandHeight {
            return try recognize(image, startingAt: 0, pageHeight: image.height)
                .map(\.text).joined(separator: "\n")
        }

        var lines: [Line] = []
        var previousBandStart = 0
        var top = 0
        while top < image.height {
            let height = min(bandHeight, image.height - top)
            let bandLines = try autoreleasepool {
                guard let band = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height))
                else { throw CocoaError(.fileReadCorruptFile) }
                return try recognize(band, startingAt: top, pageHeight: image.height)
            }

            let previousIndices = previousBandStart..<lines.count
            previousBandStart = lines.count
            for line in bandLines {
                if let index = previousIndices.first(where: { lines[$0].overlaps(line) }) {
                    if line.edgeDistance > lines[index].edgeDistance {
                        lines[index] = line
                    }
                } else {
                    lines.append(line)
                }
            }

            if top + height == image.height { break }
            top += bandHeight - overlapHeight
        }

        return lines.sorted {
            if $0.bounds.minY == $1.bounds.minY { return $0.bounds.minX < $1.bounds.minX }
            return $0.bounds.minY < $1.bounds.minY
        }.map(\.text).joined(separator: "\n")
    }

    private static func recognize(_ image: CGImage, startingAt top: Int, pageHeight: Int) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["fr-FR", "en-US"]
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])

        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            // Vision gives normalized coordinates measured from the bottom of the band.
            let bounds = CGRect(
                x: box.minX * CGFloat(image.width),
                y: CGFloat(top) + (1 - box.maxY) * CGFloat(image.height),
                width: box.width * CGFloat(image.width),
                height: box.height * CGFloat(image.height)
            )
            let topDistance = top == 0 ? CGFloat.infinity : bounds.minY - CGFloat(top)
            let bottom = top + image.height
            let bottomDistance = bottom == pageHeight ? CGFloat.infinity : CGFloat(bottom) - bounds.maxY
            let edgeDistance = min(topDistance, bottomDistance)
            // A band that cuts through this observation has a neighboring band with more context.
            guard edgeDistance > 2 else { return nil }
            return Line(text: text, bounds: bounds, edgeDistance: edgeDistance)
        }
    }
}
