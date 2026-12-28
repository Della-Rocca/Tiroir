import CryptoKit
import Foundation
import Testing
@testable import Tiroir

struct UpdateTests {
    @Test func freshManifestAndArchiveUseTheSameCommit() async throws {
        let revision = String(repeating: "abc01234", count: 5)
        var paths = [String]()
        let fetch: UpdateStore.Fetch = { request, limit in
            let url = try #require(request.url)
            #expect(url.scheme == "https")
            #expect(!request.httpShouldHandleCookies)
            paths.append(url.path)
            if url.host == "api.github.com" {
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.sha")
                #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
                return Data("\(revision)\n".utf8)
            }
            #expect(url.host == "raw.githubusercontent.com")
            #expect(url.pathComponents.contains(revision))
            return Data(url.lastPathComponent.utf8)
        }
        let result = try await UpdateStore.manifest(fetch: fetch)
        #expect(result.revision == revision)
        #expect(result.data == Data("manifest.json".utf8))
        _ = try await UpdateStore.download("Tiroir.zip", limit: 1024, revision: result.revision, fetch: fetch)
        #expect(paths == ["/repos/Della-Rocca/Tiroir/commits/stable",
                          "/Della-Rocca/Tiroir/\(revision)/Updates/manifest.json",
                          "/Della-Rocca/Tiroir/\(revision)/Updates/Tiroir.zip"])
    }

    @Test(arguments: [nil, "../invalid", String(repeating: "a", count: 40)] as [String?])
    func directManifestIfCommitIsUnavailable(_ response: String?) async throws {
        let result = try await UpdateStore.manifest { request, _ in
            let url = try #require(request.url)
            if url.host == "api.github.com" {
                guard let response else { throw UpdateError.unavailable }
                return Data(response.utf8)
            }
            if url.path.contains(String(repeating: "a", count: 40)) { throw UpdateError.unavailable }
            #expect(url.path == "/Della-Rocca/Tiroir/stable/Updates/manifest.json")
            return Data("stable".utf8)
        }
        #expect(result.revision == nil)
        #expect(result.data == Data("stable".utf8))
    }

    @MainActor @Test func dailyChecksSurviveRelaunch() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let first = AppUpdater(defaults: defaults)
        #expect(first.shouldCheck(at: now))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try Data(contentsOf: root.appending(path: "Updates/manifest.json"))
        defaults.set(manifest, forKey: "updates.manifest")
        defaults.set(now, forKey: "updates.checked")
        let restarted = AppUpdater(defaults: defaults)
        #expect(!restarted.shouldCheck(at: now.addingTimeInterval(86399)))
        #expect(restarted.shouldCheck(at: now.addingTimeInterval(86400)))
        #expect(restarted.shouldCheck(at: now.addingTimeInterval(-3600)))
        restarted.automatic = false
        let disabled = AppUpdater(defaults: defaults)
        #expect(!disabled.shouldCheck(at: now.addingTimeInterval(172800)))
        disabled.automatic = true
        defaults.set(Data([0]), forKey: "updates.manifest")
        let invalid = AppUpdater(defaults: defaults)
        #expect(invalid.availableVersion == nil)
        #expect(invalid.shouldCheck(at: now))
    }

    @Test func signedRelease() throws {
        let key = Curve25519.Signing.PrivateKey()
        let bytes = Data("Tiroir".utf8)
        let payload = try JSONSerialization.data(withJSONObject: [
            "version": "0.16.0", "build": 16,
            "digest": Data(SHA256.hash(data: bytes)).base64EncodedString()
        ])
        let envelope = try JSONSerialization.data(withJSONObject: [
            "payload": payload.base64EncodedString(),
            "signature": try key.signature(for: payload).base64EncodedString()
        ])
        let release = try UpdateRelease.verify(envelope, key: key.publicKey.rawRepresentation.base64EncodedString())
        try release.validate(bytes, installed: 15)
        #expect(throws: UpdateError.self) { try UpdateRelease.verify(envelope) }
        #expect(throws: UpdateError.self) { try release.validate(bytes, installed: 16) }
        #expect(throws: UpdateError.self) { try release.validate(bytes, installed: 17) }
        #expect(throws: UpdateError.self) { try release.validate(bytes + Data([1]), installed: 15) }
    }

    @Test func exchangeAndRollback() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let current = root.appending(path: "Tiroir.app")
        let next = root.appending(path: "Nouvelle version.app")
        for path in [current, next] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
        try Data([16]).write(to: next.appending(path: "version"))
        try UpdateStore.swap(current, next)
        #expect(try Data(contentsOf: current.appending(path: "version")) == Data([16]))
        try UpdateStore.swap(current, next)
        #expect(try Data(contentsOf: next.appending(path: "version")) == Data([16]))
    }
}
