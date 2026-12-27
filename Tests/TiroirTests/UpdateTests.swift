import CryptoKit
import Foundation
import Testing
@testable import Tiroir

struct UpdateTests {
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
