import AppKit
import Testing
@testable import Tiroir

struct CleaningTests {
    @Test func exitRequiresBothShiftKeys() {
        let left = CGEventFlags(rawValue: 0x02)
        let right = CGEventFlags(rawValue: 0x04)
        let both: CGEventFlags = [left, right, .maskShift]
        #expect(!Cleaning.shouldExit(.flagsChanged, flags: [left, .maskShift]))
        #expect(!Cleaning.shouldExit(.flagsChanged, flags: [right, .maskShift]))
        #expect(!Cleaning.shouldExit(.keyDown, flags: both))
        #expect(Cleaning.shouldExit(.flagsChanged, flags: both))
        #expect(Cleaning.shouldExit(.flagsChanged, flags: [both, .maskCommand]))
    }

    @Test func disabledTapEndsCleaning() {
        #expect(Cleaning.shouldExit(.tapDisabledByTimeout, flags: []))
        #expect(Cleaning.shouldExit(.tapDisabledByUserInput, flags: []))
    }
}
