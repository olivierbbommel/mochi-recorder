import AppKit
import CryptoKit
import Foundation
import MochiKit
import Observation

/// Keeps every Mochi up to date, the owner's and everyone he gave it to. `release.sh` publishes a
/// notarized zip and latest.json as a public GitHub release (Self.feed); every Mac reads
/// latest.json at launch and every 6 hours. No account or key is involved.
/// An update is installed only when the person presses Install, never while recording, and only
/// after the download matches its SHA-256 and is signed by the same team as the running app.
@Observable
@MainActor
final class Updater {
    static let shared = Updater()
    static let teamID = "MH28FR6W5Y"
    /// The newest release's latest.json: public, the same for everyone.
    static let feed = URL(string: "https://github.com/olivierbbommel/mochi-recorder/releases/latest/download/latest.json")!

    struct Release: Decodable, Equatable {
        var version: String
        var build: Int
        var url: URL
        var sha256: String
        var notes: String?
    }

    private(set) var available: Release?
    private(set) var installing = false
    private(set) var error: String?
    private var timer: Timer?

    var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0 }
    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    func start() {
        Task { await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check() }
        }
    }

    /// False when the check itself failed (offline, refused, unreadable reply).
    @discardableResult
    func check() async -> Bool {
        struct Reply: Decodable { var release: Release? }
        guard let json = await latest(),
              let data = try? JSONSerialization.data(withJSONObject: json),
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return false }
        available = reply.release.flatMap { $0.build > currentBuild ? $0 : nil }
        return true
    }

    private func latest() async -> [String: Any]? {
        var req = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData)
        req.timeoutInterval = 30
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return ["release": release]
    }

    /// Check for Updates in the menu: always says what happened.
    func checkAndTell() async {
        let alert = NSAlert()
        do {
            if !(await check()) {
                alert.messageText = "Mochi could not check for updates"
                alert.informativeText = "The update server did not answer. Check the connection and try again. You have build \(currentBuild)."
            } else if let release = available {
                alert.messageText = "Mochi build \(release.build) is ready"
                alert.informativeText = "Use Install and Relaunch on Today. You have build \(currentBuild)."
            } else {
                alert.messageText = "Mochi is up to date"
                alert.informativeText = "You have the newest build, \(currentBuild)."
            }
        }
        NSApp.activate()
        alert.runModal()
    }

    func install() {
        guard let release = available, !installing else { return }
        guard !AppModel.shared.isRecording else {
            error = "Stop the recording first; Mochi updates between calls."
            return
        }
        // Opened straight from the download (macOS runs it from a read-only copy), or in a folder
        // this account cannot change: the swap would fail after Mochi quit. Say so instead.
        let bundle = Bundle.main.bundleURL
        if bundle.path.contains("/AppTranslocation/") {
            error = "Move Mochi to the Applications folder and open it from there, then install the update."
            return
        }
        guard FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) else {
            error = "Mochi cannot update itself in \(bundle.deletingLastPathComponent().path). Download the new version and replace this one."
            return
        }
        installing = true
        error = nil
        Task {
            do {
                try await download(release)
            } catch {
                self.error = error.localizedDescription
                installing = false
            }
        }
    }

    private func download(_ release: Release) async throws {
        await check()   // a newer build may have come out since the banner showed
        // The fresh answer may be a newer build than the banner showed: download and check that
        // one together (checking 234's zip against 233's digest said "damaged").
        let release = available ?? release
        let url = release.url
        let (file, _) = try await URLSession.shared.download(from: url)
        let data = try Data(contentsOf: file)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256.lowercased() else { throw Problem("The download was damaged. Try again later.") }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-update-\(release.build)")
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("Mochi.zip")
        try data.write(to: zip)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let newApp = work.appendingPathComponent("Mochi.app")
        // Same signer as the running app, or nothing is installed.
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        let info = try run("/usr/bin/codesign", ["-dv", newApp.path], stderr: true)
        guard info.contains("TeamIdentifier=\(Self.teamID)") else { throw Problem("The update is not signed by Mochi's developer. Not installed.") }

        // Swap the bundle once this process has quit, then open the new one.
        let target = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf '\(target).old'
        if mv '\(target)' '\(target).old'; then
          if mv '\(newApp.path)' '\(target)'; then rm -rf '\(target).old'; else mv '\(target).old' '\(target)'; fi
        fi
        open '\(target)'
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script]
        try task.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String], stderr: Bool = false) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        if stderr { p.standardError = pipe } else { p.standardOutput = pipe }
        try p.run()
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0 else { throw Problem("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(out.prefix(200))") }
        return out
    }

    struct Problem: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
