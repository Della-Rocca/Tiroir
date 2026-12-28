import Foundation
import Testing
@testable import Tiroir

@MainActor
struct AccessTests {
    @Test func introductionOnlyOnFirstLaunch() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AccessWindow.needsIntroduction(defaults))
        defaults.set(true, forKey: "access.introduced")
        #expect(!AccessWindow.needsIntroduction(try #require(UserDefaults(suiteName: suite))))
    }

    @Test func cleaningOnlyAsksForMissingAccess() {
        let missing = Cleaning.attempt(trusted: false) {
            Issue.record("Le clavier ne doit pas être bloqué sans autorisation.")
            return true
        }
        #expect(missing == .permissionMissing)
        #expect(Cleaning.attempt(trusted: true, start: { false }) == .unavailable)
        #expect(Cleaning.attempt(trusted: true, start: { true }) == .started)
    }

    @Test func temporaryCupRespectsPinnedIcons() {
        #expect(MenuBar.visibleIcons([], active: true) == [.caffeine])
        #expect(MenuBar.visibleIcons([.notes], active: true) == [.notes, .caffeine])
        #expect(MenuBar.visibleIcons([.notes], active: false) == [.notes])
        #expect(MenuBar.visibleIcons([.caffeine], active: true) == [.caffeine])
        #expect(MenuBar.visibleIcons([.caffeine], active: false) == [.caffeine])
    }
}
