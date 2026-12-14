import Foundation
import MochiKit
import os

/// Runs the Claude Code CLI headless for notes on the owner's Claude subscription. What it sends is
/// what the API route sends (system prompt, his context, the transcript); the CLI keeps no session
/// on disk (--no-session-persistence) and runs in an empty private folder deleted afterwards.
extension ClaudeCLI {
    static let timeout: TimeInterval = 300
    private static let log = Logger(subsystem: "com.example.mochi", category: "claude-cli")

    /// The usual install places, then the path Settings found once with a login shell. Every
    /// candidate must be trustworthy (owned by him or root, not writable by others). Cheap: views call it.
    static func binary() -> String? {
        let fm = FileManager.default
        if let path = find(home: NSHomeDirectory(), isExecutable: { fm.isExecutableFile(atPath: $0) && trustworthy($0) }) {
            return path
        }
        if let saved = UserDefaults.standard.string(forKey: "claudePath"), trustworthy(saved) { return saved }
        return nil
    }

    /// Settings' Find button only (slow: a login shell). Remembers what it finds.
    static func lookUp() async -> String? {
        if let path = binary() { return path }
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { trustworthy($0) ? $0 : nil } ?? "/bin/zsh"
        guard let run = try? await run(shell, ["-l", "-c", "command -v claude"], input: "", timeout: 10, exclusive: false) else { return nil }
        let path = run.out.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard trustworthy(path) else { return nil }
        if !CloudSync.isDemoRun { UserDefaults.standard.set(path, forKey: "claudePath") }
        return path
    }

    enum Status: Equatable { case missing, signedOut, signedIn, working, limit(String?), outdated, failed }

    /// The last thing a check or a run said, and when, for whoever must decide without running
    /// anything (notes for iPhone calls run only when it says signed in). Written from several
    /// tasks: behind a lock.
    static var lastStatus: Status? {
        get { statusLock.withLock { stored.status } }
        set { statusLock.withLock { stored = (newValue, Date()) } }
    }
    static var lastChecked: Date? { statusLock.withLock { stored.at } }
    private static let statusLock = NSLock()
    nonisolated(unsafe) private static var stored: (status: Status?, at: Date?) = (nil, nil)

    /// Signed in or not, without using the plan (`claude auth status`).
    static func signInStatus() async -> Status {
        guard let path = binary() else { lastStatus = .missing; return .missing }
        let status: Status
        if let run = try? await run(path, ["auth", "status"], input: "", timeout: 15, exclusive: false),
           let json = (try? JSONSerialization.jsonObject(with: Data(run.out.utf8))) as? [String: Any] {
            status = json["loggedIn"] as? Bool == true ? .signedIn : .signedOut
        } else {
            status = .failed
        }
        lastStatus = status
        return status
    }

    /// The Test button: a tiny real prompt through the same route as the notes.
    static func test() async -> Status {
        do {
            // A tiny prompt: it does not wait behind a summary that is running.
            _ = try await ask(system: "Answer in one word.", schema: nil, model: Summarizer.model, effort: "low",
                              prompt: "Say ok.", exclusive: false)
            return .working
        } catch Summarizer.Failure.cliMissing { return .missing
        } catch Summarizer.Failure.cliSignedOut { return .signedOut
        } catch Summarizer.Failure.cliLimit(let resets) { return .limit(resets)
        } catch Summarizer.Failure.cliOutdated { return .outdated
        } catch { return .failed }
    }

    /// One headless answer. Throws Summarizer.Failure, in plain words.
    static func ask(system: String, schema: [String: Any]?, model: String, effort: String, prompt: String,
                    exclusive: Bool = true) async throws -> Data {
        guard let path = binary() else { lastStatus = .missing; throw Summarizer.Failure.cliMissing }
        let schemaText = try schema.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        let run = try await run(path, input: prompt, timeout: timeout, exclusive: exclusive) { dir in
            // The system prompt (his name, what he does) in a file of his own, not in argv.
            let file = dir.appending(path: "system.txt")
            try Data(system.utf8).write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return arguments(systemFile: file.path, schema: schemaText, model: model, effort: effort)
        }
        if run.timedOut { throw Summarizer.Failure.cliTimeout }
        switch parse(stdout: run.out, stderr: run.err, status: run.status) {
        case .answer(let data): lastStatus = .working; return data
        case .notSignedIn: lastStatus = .signedOut; throw Summarizer.Failure.cliSignedOut
        case .limit(let resets): lastStatus = .limit(resets); throw Summarizer.Failure.cliLimit(resets)
        case .outdated: lastStatus = .outdated; throw Summarizer.Failure.cliOutdated
        case .serverBusy: throw Summarizer.Failure.cliServer
        case .refused: throw Summarizer.Failure.refused
        case .failed(let detail):
            // Kinds and codes only in the clear; stderr could quote the prompt, so it stays private.
            log.error("claude -p failed: \(detail, privacy: .private)")
            throw Summarizer.Failure.cliFailed
        }
    }

    /// Runs a program in a new empty private folder (deleted after), prompt on stdin, with an
    /// environment from the allow-list only. `prepare` can put files in the folder and returns
    /// the arguments.
    static func run(_ path: String, input: String, timeout: TimeInterval, exclusive: Bool = true,
                    prepare: (URL) throws -> [String]) async throws -> CLIRunner.Result {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "mochi-claude-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let args = try prepare(dir)
        let searchPath = [(path as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            .joined(separator: ":")
        let env = CLIRunner.environment(path: searchPath, extra: ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"])
        return try await CLIRunner.run(path, args, input: Data(input.utf8), environment: env,
                                       directory: dir.path, timeout: timeout, exclusive: exclusive)
    }

    static func run(_ path: String, _ args: [String], input: String, timeout: TimeInterval,
                    exclusive: Bool = true) async throws -> CLIRunner.Result {
        try await run(path, input: input, timeout: timeout, exclusive: exclusive) { _ in args }
    }
}
