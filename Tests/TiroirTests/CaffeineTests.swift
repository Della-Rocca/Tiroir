import Combine
import Foundation
import IOKit.pwr_mgt
import Testing
@testable import Tiroir

@Suite(.serialized)
@MainActor
final class CaffeineTests {
    private let suite: String
    private let defaults: UserDefaults
    private let system = "PreventUserIdleSystemSleep"
    private let display = "PreventUserIdleDisplaySleep"

    init() throws {
        let suite = "TiroirTests.Caffeine.\(UUID().uuidString)"
        self.suite = suite
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    deinit {
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func startsIdleAndManualStopReleasesBothAssertions() throws {
        let caffeine = Caffeine(defaults: defaults)
        #expect(!caffeine.active)
        #expect(try assertionTypes().isEmpty)

        caffeine.start(.manual, keepDisplayAwake: true)
        defer { caffeine.stop() }
        #expect(caffeine.active)
        #expect(caffeine.keepsDisplayAwake)
        #expect(caffeine.remainingSeconds == nil)
        #expect(try assertionTypes() == [system, display])

        caffeine.stop()
        caffeine.stop()
        #expect(!caffeine.active)
        #expect(!caffeine.keepsDisplayAwake)
        #expect(try assertionTypes().isEmpty)
    }

    @Test func changingDisplayDoesNotEndSession() throws {
        let caffeine = Caffeine(defaults: defaults)
        caffeine.start(.duration(.seconds(300)), keepDisplayAwake: false)
        defer { caffeine.stop() }
        caffeine.setDisplayAwake(true)
        caffeine.setDisplayAwake(true)
        #expect(try assertionTypes() == [system, display])
        caffeine.setDisplayAwake(false)
        #expect(try assertionTypes() == [system])
        #expect(caffeine.active)
        #expect(caffeine.remainingSeconds != nil)
    }

    @Test func shortDurationCountsDownWithoutPublishingAndReleasesSystemAssertion() async throws {
        let caffeine = Caffeine(defaults: defaults)
        caffeine.start(.duration(.milliseconds(1200)), keepDisplayAwake: false)
        defer { caffeine.stop() }
        #expect(caffeine.active)
        #expect(caffeine.remainingSeconds == 2)
        #expect(try assertionTypes() == [system])

        var publishedChanges = 0
        let observation = caffeine.objectWillChange.sink { publishedChanges += 1 }
        defer { observation.cancel() }

        await waitUntil { caffeine.remainingSeconds == 1 }
        #expect(caffeine.remainingSeconds == 1)
        #expect(publishedChanges == 0)
        await waitUntil { !caffeine.active }
        #expect(!caffeine.active)
        #expect(caffeine.remainingSeconds == nil)
        #expect(try assertionTypes().isEmpty)
    }

    @Test func targetApplicationClosingStopsSession() async throws {
        let caffeine = Caffeine(defaults: defaults)
        let target = Caffeine.ApplicationTarget(id: .bundleIdentifier("test.tiroir.calcul"), name: "Calcul de test")
        var isRunning = true
        caffeine.start(.application(target) { isRunning }, keepDisplayAwake: false)
        defer { caffeine.stop() }
        #expect(caffeine.active)
        #expect(caffeine.applicationName == "Calcul de test")
        await Task.yield()
        isRunning = false

        await waitUntil { !caffeine.active }
        #expect(!caffeine.active)
        #expect(caffeine.applicationName == nil)
        #expect(try assertionTypes().isEmpty)
    }

    @Test func exportReleasesAssertionEvenIfNextBatchHasAlreadyStarted() async throws {
        let batch = FileBatch<URL>()
        batch.run("Export") { try await Task.sleep(for: .milliseconds(50)) }
        let current = try #require(batch.jobID)
        let caffeine = Caffeine(defaults: defaults)
        defer { caffeine.stop() }
        caffeine.start(.export { batch.jobID == current }, keepDisplayAwake: false)
        #expect(caffeine.active && caffeine.untilExportEnds)
        #expect(try assertionTypes() == [system])
        await waitUntil { batch.jobID == nil }
        batch.run("Export suivant") { try await Task.sleep(for: .milliseconds(1500)) }
        #expect(batch.jobID != current)
        await waitUntil { !caffeine.active }
        #expect(!caffeine.active)
        #expect(try assertionTypes().isEmpty)
    }

    @Test func closedApplicationAndZeroDurationDoNotAcquireAssertions() throws {
        let caffeine = Caffeine(defaults: defaults)
        let target = Caffeine.ApplicationTarget(id: .bundleIdentifier("test.tiroir.fermee"), name: "Application fermée")
        caffeine.start(.application(target) { false }, keepDisplayAwake: true)
        #expect(!caffeine.active)
        #expect(caffeine.error != nil)

        caffeine.start(.duration(.zero), keepDisplayAwake: true)
        #expect(!caffeine.active)
        #expect(try assertionTypes().isEmpty)
    }

    @Test func cancellingTimerAllowsManualRestart() async throws {
        let caffeine = Caffeine(defaults: defaults)
        caffeine.start(.duration(.milliseconds(80)), keepDisplayAwake: false)
        #expect(caffeine.active)
        await Task.yield()
        caffeine.stop()
        caffeine.start(.manual, keepDisplayAwake: false)
        defer { caffeine.stop() }

        try await Task.sleep(for: .milliseconds(130))
        #expect(caffeine.active)
        #expect(caffeine.remainingSeconds == nil)
        #expect(try assertionTypes() == [system])
    }

    @Test func deinitializationReleasesAssertions() throws {
        var caffeine: Caffeine? = Caffeine(defaults: defaults)
        caffeine?.start(.duration(.seconds(3)), keepDisplayAwake: true)
        #expect(try assertionTypes() == [system, display])

        caffeine = nil
        #expect(try assertionTypes().isEmpty)
    }

    @Test func startsDefaultDurationWithLegacyDisplayPreference() throws {
        defaults.set(false, forKey: "caffeine.keepDisplayAwake")
        let caffeine = Caffeine(defaults: defaults)
        #expect(caffeine.sessionSummary == "30\u{00a0}min")

        caffeine.startLastSession()
        defer { caffeine.stop() }
        #expect(caffeine.active)
        #expect(caffeine.remainingSeconds == 1800)
        #expect(!caffeine.keepsDisplayAwake)
    }

    @Test func relaunchesLastDurationAfterExport() throws {
        let first = Caffeine(defaults: defaults)
        defer { first.stop() }
        first.start(.duration(.seconds(15 * 60)), keepDisplayAwake: false)
        #expect(first.sessionSummary == "0:15:00")
        first.setDisplayAwake(true)
        first.stop()
        first.start(.export { true }, keepDisplayAwake: false)
        #expect(first.sessionSummary == "Jusqu’à la fin de l’export dans Tiroir")
        first.setDisplayAwake(true)
        first.setDisplayAwake(false)
        first.stop()

        let caffeine = Caffeine(defaults: defaults)
        #expect(caffeine.sessionSummary == "15\u{00a0}min")
        caffeine.startLastSession()
        defer { caffeine.stop() }
        #expect(caffeine.remainingSeconds == 900)
        #expect(caffeine.keepsDisplayAwake)
    }

    @Test func failedStartPreservesManualSessionAndItsDisplayOption() throws {
        let first = Caffeine(defaults: defaults)
        defer { first.stop() }
        first.start(.manual, keepDisplayAwake: false)
        first.stop()
        first.start(.duration(.zero), keepDisplayAwake: true)

        let caffeine = Caffeine(defaults: defaults)
        #expect(caffeine.sessionSummary == "Jusqu’à l’arrêt manuel")
        caffeine.startLastSession()
        defer { caffeine.stop() }
        #expect(caffeine.active)
        #expect(caffeine.remainingSeconds == nil)
        #expect(!caffeine.keepsDisplayAwake)
    }

    @Test func unavailableAppRemainsSelectedWithoutStartingAnotherMode() throws {
        let first = Caffeine(defaults: defaults)
        let target = Caffeine.ApplicationTarget(
            id: .bundleIdentifier("test.tiroir.\(UUID().uuidString)"),
            name: "Application de test"
        )
        defer { first.stop() }
        first.start(.application(target) { true }, keepDisplayAwake: true)
        #expect(first.active)
        first.stop()

        let caffeine = Caffeine(defaults: defaults)
        caffeine.startLastSession()
        #expect(!caffeine.active)
        #expect(caffeine.sessionSummary == "Jusqu’à la fermeture de Application de test")
        #expect(caffeine.error == "Ouvrez Application de test pour relancer cette session.")
        #expect(try assertionTypes().isEmpty)

        let reopened = Caffeine(defaults: defaults)
        #expect(reopened.sessionSummary == caffeine.sessionSummary)
    }

    private func assertionTypes() throws -> Set<String> {
        var result: Unmanaged<CFDictionary>?
        let status = IOPMCopyAssertionsByProcess(&result)
        try #require(status == kIOReturnSuccess)
        let assertions = try #require(result).takeRetainedValue()
        let dictionary = assertions as NSDictionary
        let pid = NSNumber(value: ProcessInfo.processInfo.processIdentifier)
        let entries = dictionary[pid] as? [[String: Any]] ?? []
        return Set(entries.compactMap { entry in
            guard entry["AssertName"] as? String == "Tiroir Caféine",
                  entry["AssertLevel"] as? Int == Int(kIOPMAssertionLevelOn) else { return nil }
            return entry["AssertType"] as? String
        })
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !condition() && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
