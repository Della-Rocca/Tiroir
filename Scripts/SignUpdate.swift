import Foundation
import CryptoKit

// La clé privée ne fait partie ni du dépôt ni de l’application.
let directory = URL.applicationSupportDirectory.appending(path: "Tiroir/Publication")
let secret = directory.appending(path: "signature.key")
let anchor = URL(filePath: "Sources/Tiroir/UpdateKey.swift")
let manager = FileManager.default
if CommandLine.arguments.last == "--init" {
    guard !manager.fileExists(atPath: anchor.path), !manager.fileExists(atPath: secret.path) else {
        fatalError("Une clé existe déjà.")
    }
    try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to: secret, options: .withoutOverwriting)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secret.path)
    let value = key.publicKey.rawRepresentation.base64EncodedString()
    try "let updatePublicKey = \"\(value)\"\n".write(to: anchor, atomically: true, encoding: .utf8)
    exit(0)
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: secret))
let expected = key.publicKey.rawRepresentation.base64EncodedString()
guard try String(contentsOf: anchor, encoding: .utf8).contains(expected) else {
    fatalError("La clé de publication ne correspond pas à cette application.")
}
struct Manifest: Decodable { let payload: Data; let signature: Data }
struct Release: Decodable {
    let build: Int
    let version: String
}
let previous = URL(filePath: "Updates/manifest.json")
var lastBuild = 0
if manager.fileExists(atPath: previous.path) {
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: previous))
    guard key.publicKey.isValidSignature(manifest.signature, for: manifest.payload) else {
        FileHandle.standardError.write(Data("Signature du manifeste précédent invalide. Publication annulée.\n".utf8))
        exit(1)
    }
    let release = try JSONDecoder().decode(Release.self, from: manifest.payload)
    if CommandLine.arguments.last == "--previous" {
        print("\(release.version) \(release.build)")
        exit(0)
    }
    lastBuild = release.build
}
if CommandLine.arguments.last == "--previous" { exit(0) }
let checking = CommandLine.arguments.dropFirst().first == "--check"
let plist = checking ? (CommandLine.arguments.dropFirst(2).first ?? "Resources/Info.plist") : "Tiroir.app/Contents/Info.plist"
let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(filePath: plist)), format: nil) as? [String: Any]
guard let version = info?["CFBundleShortVersionString"] as? String, !version.isEmpty,
      let raw = info?["CFBundleVersion"] as? String,
      let build = Int(raw), String(build) == raw, build > lastBuild else {
    print("Publication annulée. Dans Resources/Info.plist, indiquez une version et un CFBundleVersion entier supérieur à \(lastBuild), par exemple \(lastBuild + 1).")
    exit(1)
}
if checking { exit(0) }
let output = URL(filePath: CommandLine.arguments.dropFirst().first ?? "Updates")
let bytes = try Data(contentsOf: output.appending(path: "Tiroir.zip"))
let payload = try JSONSerialization.data(withJSONObject: [
    "version": version, "build": build, "digest": Data(SHA256.hash(data: bytes)).base64EncodedString()
], options: .sortedKeys)
let envelope = ["payload": payload.base64EncodedString(), "signature": try key.signature(for: payload).base64EncodedString()]
try JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appending(path: "manifest.json"), options: .atomic)
print("Manifeste signé pour la version \(version) (build \(build)).")
