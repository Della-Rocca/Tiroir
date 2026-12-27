import Testing
@testable import Tiroir

struct ContrastAdjustmentTests {
    @Test func preservesAnAlreadyCompliantColor() throws {
        let color = try #require(HexColor(hex: "#274A78"))
        #expect(color.adjustedForAA(against: .white) == color)
    }

    @Test(arguments: [
        ("#777777", "#FFFFFF", "#767676"),
        ("#707070", "#000000", "#757575"),
        ("#777777", "#777777", "#060606"),
        ("#777777", "#747474", "#FBFBFB"),
    ])
    func findsNearestPassingGray(source: String, reference: String, expected: String) throws {
        let color = try #require(HexColor(hex: source))
        let fixed = try #require(HexColor(hex: reference))
        let corrected = color.adjustedForAA(against: fixed)

        #expect(corrected.hex == expected)
        #expect(ContrastLevel.aa.passes(corrected.contrast(with: fixed), largeText: false))
    }

    @Test func choosesTheSmallerAdjustmentWhenBothDirectionsPass() throws {
        let color = try #require(HexColor(hex: "#202020"))
        let reference = try #require(HexColor(hex: "#757575"))
        let corrected = color.adjustedForAA(against: reference)

        #expect(corrected.hex == "#020202")
        #expect(ContrastLevel.aa.passes(HexColor.white.contrast(with: reference), largeText: false))
    }

    @Test(arguments: [
        ("#BB5577", "#FFFFFF"),
        ("#243047", "#000000"),
        ("#CCA820", "#CCA820"),
    ])
    func savedChromaticColorPassesAA(source: String, reference: String) throws {
        let color = try #require(HexColor(hex: source))
        let fixed = try #require(HexColor(hex: reference))
        let saved = try #require(HexColor(hex: color.adjustedForAA(against: fixed).hex))

        #expect(ContrastLevel.aa.passes(saved.contrast(with: fixed), largeText: false))
        #expect(saved.adjustedForAA(against: fixed) == saved)
    }
}
