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
    private static let repository = "Della-Rocca/Tiroir"
    typealias Fetch = (URLRequest, Int) async throws -> Data

    // Le cache de la branche peut encore servir la version précédente juste après un envoi.
    // Le manifeste et le ZIP doivent alors provenir du même commit.
    static func manifest(fetch: Fetch = fetchData) async throws -> (data: Data, revision: String?) {
        let url = URL(string: "https://api.github.com/repos/\(repository)/commits/stable")!
        var head = request(url, timeout: 5)
        head.setValue("application/vnd.github.sha", forHTTPHeaderField: "Accept")
        head.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let bytes = try? await fetch(head, 128),
           let sha = String(data: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines),
           validRevision(sha),
           let data = try? await download("manifest.json", limit: 16384, revision: sha, fetch: fetch) {
            return (data, sha)
        }
        // La lecture directe reste disponible si l’API anonyme est limitée.
        try Task.checkCancellation()
        return (try await download("manifest.json", limit: 16384, fetch: fetch), nil)
    }

    private static func validRevision(_ value: String) -> Bool {
        value.utf8.count == 40 && value.allSatisfy(\.isHexDigit)
    }

    static func download(_ file: String, limit: Int, revision: String? = nil, fetch: Fetch = fetchData) async throws -> Data {
        let ref = revision.flatMap { validRevision($0) ? $0 : nil } ?? "stable"
        let base = URL(string: "https://raw.githubusercontent.com/\(repository)/\(ref)/Updates/")!
        return try await fetch(request(base.appending(path: file)), limit)
    }

    private static func request(_ url: URL, timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        return request
    }

    private static func fetchData(_ request: URLRequest, limit: Int) async throws -> Data {
        let (temp, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == request.url?.host,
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

    private let defaults: UserDefaults
    private var timer: Timer?
    private var retryAfter: Date {
        get { defaults.object(forKey: "updates.retryAfter") as? Date ?? .distantPast }
        set { defaults.set(newValue, forKey: "updates.retryAfter") }
    }
    @Published private(set) var lastCheck: Date?
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "updates.automatic")
            if automatic && timer != nil { tick() }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automatic = defaults.object(forKey: "updates.automatic") as? Bool ?? true
        if let data = defaults.data(forKey: "updates.manifest"),
           let latest = try? UpdateRelease.verify(data) {
            lastCheck = defaults.object(forKey: "updates.checked") as? Date
            if latest.build > build { release = latest }
        }
    }

    func start() {
        guard timer == nil, build > 0, Bundle.main.bundleIdentifier == "local.tiroir.macos" else { return }
        // Le minuteur local reprend aussi après une veille du Mac.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func shouldCheck(at now: Date) -> Bool {
        guard automatic, !busy, now >= retryAfter else { return false }
        guard let lastCheck else { return true }
        return now < lastCheck || now.timeIntervalSince(lastCheck) >= 86400
    }

    private func tick() {
        guard automatic, !busy, Date() >= retryAfter else { return }
        if shouldCheck(at: Date()) {
            check(background: true)
        } else if release != nil {
            if (NSApp.delegate as? Tiroir)?.readyForAutomaticUpdate == true {
                install(background: true)
            } else {
                message = "L’installation attend que Tiroir soit libre."
            }
        }
    }

    func check(background: Bool = false) {
        guard !busy else { return }
        busy = true
        message = "Recherche sur GitHub…"
        Task {
            do {
                let (data, revision) = try await UpdateStore.manifest()
                let latest = try UpdateRelease.verify(data)
                defaults.set(data, forKey: "updates.manifest")
                defaults.set(revision, forKey: "updates.revision")
                lastCheck = Date()
                defaults.set(lastCheck, forKey: "updates.checked")
                retryAfter = .distantPast
                release = nil
                if latest.build > build {
                    release = latest
                    message = "Une nouvelle version est disponible."
                } else {
                    message = "Tiroir est à jour."
                }
            } catch {
                busy = false
                retryAfter = Date().addingTimeInterval(3600)
                message = error.localizedDescription
                return
            }
            busy = false
            if background { tick() }
        }
    }

    func install(background: Bool = false) {
        guard !busy, let release, release.build > build else { return }
        let current = Bundle.main.bundleURL
        guard build > 0, current.pathExtension == "app", Bundle.main.bundleIdentifier == "local.tiroir.macos"
        else { message = UpdateError.install.localizedDescription; return }
        busy = true
        message = "Téléchargement et vérification…"
        Task {
            defer { busy = false }
            do {
                let data = try await UpdateStore.download("Tiroir.zip", limit: 64 * 1024 * 1024,
                                                          revision: defaults.string(forKey: "updates.revision"))
                let next = try await Task.detached(priority: .userInitiated) { [build] in
                    try UpdateStore.stage(data, release: release, installed: build, beside: current)
                }.value
                var handedOff = false
                defer {
                    if !handedOff { try? FileManager.default.removeItem(at: next.deletingLastPathComponent()) }
                }
                guard let app = NSApp.delegate as? Tiroir else { throw UpdateError.install }
                if background && (!automatic || !app.readyForAutomaticUpdate) {
                    message = "Une nouvelle version est disponible."
                    return
                }
                guard app.readyForUpdate else {
                    throw UpdateError.busy
                }
                // Après l’échange, le dossier temporaire peut contenir l’ancienne version.
                // Si le lancement échoue et que l’ancienne version revient, éviter une boucle.
                retryAfter = Date().addingTimeInterval(3600)
                handedOff = true
                try UpdateStore.replaceAndRelaunch(current, with: next)
                NSApp.terminate(nil)
            } catch {
                retryAfter = Date().addingTimeInterval(3600)
                message = error.localizedDescription
            }
        }
    }
}
