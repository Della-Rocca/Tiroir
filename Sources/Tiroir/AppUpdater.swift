import AppKit
import CryptoKit
import SwiftUI

enum UpdateError: LocalizedError {
    case unavailable, invalid, install, busy

    var errorDescription: String? {
        switch self {
        case .unavailable: "Version inaccessible. Vérifiez la connexion à GitHub et réessayez."
        case .invalid: "Mise à jour non vérifiée. L’installation a été annulée."
        case .install: "Installation impossible. Vérifiez que Tiroir est dans un dossier accessible en écriture."
        case .busy: "Terminez l’export ou enregistrez les notes avant de réessayer."
        }
    }
}

struct UpdateRelease: Decodable, Sendable {
    let version: String
    let build: Int
    let digest: Data

    private struct Envelope: Decodable {
        let payload: Data
        let signature: Data
    }

    static func verify(_ data: Data, key: String = updatePublicKey) throws -> Self {
        guard let raw = Data(base64Encoded: key),
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signed = try? JSONDecoder().decode(Envelope.self, from: data),
              verifier.isValidSignature(signed.signature, for: signed.payload),
              let release = try? JSONDecoder().decode(Self.self, from: signed.payload),
              release.build > 0, release.digest.count == 32, !release.version.isEmpty
        else { throw UpdateError.invalid }
        return release
    }

    func validate(_ data: Data, installed: Int) throws {
        guard build > installed, Data(SHA256.hash(data: data)) == digest else { throw UpdateError.invalid }
    }
}

enum UpdateStore {
    private static let base = URL(string: "https://raw.githubusercontent.com/Della-Rocca/Tiroir/stable/Updates/")!

    static func download(_ file: String, limit: Int) async throws -> Data {
        var request = URLRequest(url: base.appending(path: file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        let (temp, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == base.host,
              let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= limit else { throw UpdateError.unavailable }
        return try Data(contentsOf: temp)
    }

    static func run(_ executable: String, _ arguments: [String]) throws {
        let tool = Process()
        tool.executableURL = URL(filePath: executable)
        tool.arguments = arguments
        try tool.run()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else { throw UpdateError.invalid }
    }

    // L’archive est authentifiée avant extraction, puis le paquet macOS est contrôlé.
    static func stage(_ data: Data, release: UpdateRelease, installed: Int, beside app: URL) throws -> URL {
        try release.validate(data, installed: installed)
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let zip = folder.appending(path: "archive.zip")
            try data.write(to: zip, options: .withoutOverwriting)
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
            let next = folder.appending(path: "Tiroir.app", directoryHint: .isDirectory)
            guard let bundle = Bundle(url: next), bundle.bundleIdentifier == "local.tiroir.macos",
                  bundle.infoDictionary?["CFBundleVersion"] as? String == String(release.build),
                  bundle.infoDictionary?["CFBundleShortVersionString"] as? String == release.version,
                  let executable = bundle.executableURL, fm.isExecutableFile(atPath: executable.path)
            else { throw UpdateError.invalid }
            try run("/usr/bin/codesign", ["--verify", "--strict", next.path])
            try fm.removeItem(at: zip)
            return next
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    static func swap(_ app: URL, _ next: URL) throws {
        guard renamex_np(app.path, next.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateError.install }
    }

    static func replaceAndRelaunch(_ current: URL, with next: URL) throws {
        // Échange atomique sur le même volume. En cas d’échec de lancement, restaurer l’ancienne app.
        try swap(current, next)
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        if /usr/bin/open -n "$2"; then
            /usr/bin/trash "$3"
        else
            /bin/mv "$2" "$4/failed.app" && /bin/mv "$3" "$2" && /usr/bin/open -n "$2"
        fi
        """, "Tiroir", String(getpid()), current.path, next.path, next.deletingLastPathComponent().path]
        do { try helper.run() }
        catch {
            try swap(current, next)
            throw UpdateError.install
        }
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Développement"
    private let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private var release: UpdateRelease?
    var availableVersion: String? { release?.version }

    func check() {
        guard !busy else { return }
        busy = true
        release = nil
        message = "Recherche sur GitHub…"
        Task {
            defer { busy = false }
            do {
                let data = try await UpdateStore.download("manifest.json", limit: 16384)
                let latest = try UpdateRelease.verify(data)
                if latest.build > build {
                    release = latest
                    message = "Une nouvelle version est disponible."
                } else {
                    message = "Tiroir est à jour."
                }
            } catch { message = error.localizedDescription }
        }
    }

    func install() {
        guard !busy, let release, release.build > build else { return }
        let current = Bundle.main.bundleURL
        guard build > 0, current.pathExtension == "app", Bundle.main.bundleIdentifier == "local.tiroir.macos"
        else { message = UpdateError.install.localizedDescription; return }
        busy = true
        message = "Téléchargement et vérification…"
        Task {
            defer { busy = false }
            do {
                let data = try await UpdateStore.download("Tiroir.zip", limit: 64 * 1024 * 1024)
                let next = try await Task.detached(priority: .userInitiated) { [build] in
                    try UpdateStore.stage(data, release: release, installed: build, beside: current)
                }.value
                guard let app = NSApp.delegate as? Tiroir, app.readyForUpdate else {
                    try? FileManager.default.removeItem(at: next.deletingLastPathComponent())
                    throw UpdateError.busy
                }
                try UpdateStore.replaceAndRelaunch(current, with: next)
                NSApp.terminate(nil)
            } catch { message = error.localizedDescription }
        }
    }
}
