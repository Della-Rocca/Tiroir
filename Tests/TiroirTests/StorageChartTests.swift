import SwiftUI
import Testing
@testable import Tiroir

struct StorageChartTests {
    @Test func clicksMatchTheDrawnSectors() throws {
        let entries = [entry("Documents", 50), entry("Photos", 25), entry("Films", 25)]
        let layout = StorageChartLayout(entries: entries[...], bytes: 100)
        let size = CGSize(width: 120, height: 120)
        let rect = CGRect(origin: .zero, size: size)
        let points = [CGPoint(x: 90, y: 58), CGPoint(x: 39, y: 85), CGPoint(x: 39, y: 34)]

        for (index, point) in points.enumerated() {
            let part = try #require(layout.part(at: point, in: size))
            #expect(part.entry?.id == entries[index].id)
            let shape = StorageSector(start: part.start, end: part.end)
            #expect(shape.path(in: rect).contains(point))
        }
        #expect(layout.part(at: .zero, in: size) == nil)
    }

    @Test func theRemainingEntriesHaveOneExplorableSector() throws {
        let entries = [70, 20, 10, 9, 8, 7, 6, 0].enumerated().map { entry("Dossier \($0.offset)", $0.element) }
        let layout = StorageChartLayout(entries: entries[...], bytes: 130)
        #expect(layout.parts.count == 6)
        #expect(layout.other.map(\.id) == entries.suffix(3).map(\.id))
        let other = try #require(layout.part(at: CGPoint(x: 50, y: 18), in: CGSize(width: 120, height: 120)))
        #expect(other.entry == nil)
        #expect(other.start == 0.9)
        #expect(other.end == 1)
    }

    private func entry(_ name: String, _ bytes: Int64) -> StorageEntry {
        StorageEntry(url: URL(fileURLWithPath: "/\(name)"), name: name, bytes: bytes, isDirectory: true)
    }
}
