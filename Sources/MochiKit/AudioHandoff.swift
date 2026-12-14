import Foundation

/// In-person recordings are made on the iPhone, but the Mac knows more voices. With this hand-off
/// the iPhone sends a recording's audio to the account's private "handoff" storage, the Mac that
/// writes the iPhone's notes downloads it into the call's folder and deletes it there at once.
/// The audio only passes through; anything not picked up is deleted after 7 days.
public enum AudioHandoff {
    public static func upload(_ id: String, file: URL) async throws {
        let reply = try await MochiAPI.call(["action": "audio_upload", "id": id])
        guard let link = reply["url"] as? String, let url = URL(string: link) else { throw problem("No upload link") }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        request.setValue("audio/mp4", forHTTPHeaderField: "content-type")
        request.setValue("true", forHTTPHeaderField: "x-upsert")
        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw problem("Upload failed (HTTP \(status))") }
    }

    /// Recordings whose audio waits for a Mac.
    public static func waiting(legacyToken: String? = nil) async throws -> [String] {
        (try await MochiAPI.call(["action": "audio_waiting"], legacyToken: legacyToken))["ids"] as? [String] ?? []
    }

    /// Downloads one recording's audio to `destination`, then deletes the hand-off copy.
    public static func receive(_ id: String, to destination: URL, legacyToken: String? = nil) async throws {
        let reply = try await MochiAPI.call(["action": "audio_download", "id": id], legacyToken: legacyToken)
        guard let link = reply["url"] as? String, let url = URL(string: link) else { throw problem("No download link") }
        let (temp, response) = try await URLSession.shared.download(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw problem("Download failed (HTTP \(status))") }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
        _ = try? await MochiAPI.call(["action": "audio_done", "id": id], legacyToken: legacyToken)
    }

    private static func problem(_ text: String) -> NSError {
        NSError(domain: "Mochi", code: 2, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
