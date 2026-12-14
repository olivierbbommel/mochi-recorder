import Foundation

/// Writing notes on a Claude subscription: the pure parts of running the Claude Code CLI headless
/// (`claude -p`). Where to look for it, the flags, and how to read what it prints. The Mac app runs
/// it (Mochi/ClaudeCode.swift).
public enum ClaudeCLI {
    /// Where the installers put `claude`, in the order Mochi looks. A Mac app has no shell PATH;
    /// a login shell (`command -v claude`) is the last resort, done by the app.
    public static func candidates(home: String) -> [String] {
        ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    }

    public static func find(home: String, isExecutable: (String) -> Bool) -> String? {
        candidates(home: home).first(where: isExecutable)
    }

    /// A path that is safe to run: an executable file owned by this user or root that nobody else
    /// can write to. A saved path is checked again before every use.
    public static func trustworthy(_ path: String, uid: uid_t = getuid()) -> Bool {
        var info = stat()
        guard path.hasPrefix("/"), stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              access(path, X_OK) == 0 else { return false }
        guard info.st_uid == uid || info.st_uid == 0, info.st_mode & (S_IWOTH | S_IWGRP) == 0 else { return false }
        // Nor may anyone else be able to swap it: every folder above it, and above the file a
        // symlink points to, closed to writing by others.
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        for start in Set([path, real]) {
            var dir = (start as NSString).deletingLastPathComponent
            while true {
                var d = stat()
                guard stat(dir, &d) == 0, d.st_mode & S_IWOTH == 0 else { return false }
                if dir == "/" { break }
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        return true
    }

    /// One answer and nothing else: no tools, no CLAUDE.md, skills, plugins, hooks or MCP servers
    /// (--safe-mode), no user or project settings, and no session saved under ~/.claude/projects,
    /// so the transcript is not left on disk. The prompt goes on stdin.
    /// The system prompt comes from a file (`systemFile`), not argv, where `ps` would show it.
    public static func arguments(systemFile: String, schema: String?, model: String, effort: String) -> [String] {
        var args = ["-p", "--output-format", "json", "--safe-mode", "--tools", "",
                    "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
                    "--no-session-persistence", "--system-prompt-file", systemFile, "--model", model, "--effort", effort]
        if let schema { args += ["--json-schema", schema] }
        return args
    }

    public enum Outcome: Equatable {
        /// The answer: the structured output as JSON, or the text answer when there was no schema.
        case answer(Data)
        case notSignedIn
        /// The plan's usage limit; `resets` is the CLI's own words ("3pm (Asia/Singapore)") when it says.
        case limit(resets: String?)
        /// Anthropic's side is busy or failing: worth one more try.
        case serverBusy
        /// The installed Claude Code does not know a flag Mochi passes.
        case outdated
        case refused
        /// Anything else. `log` is for the unified log only: error kinds, codes and stderr,
        /// never the answer text (it can quote the transcript).
        case failed(log: String)
    }

    /// Reads `--output-format json`: one result object (the last JSON line, should anything come
    /// before it). `status` is the exit status: an answer from a run that failed is not trusted.
    public static func parse(stdout: String, stderr: String = "", status: Int32 = 0) -> Outcome {
        let lines = [stdout.trimmingCharacters(in: .whitespacesAndNewlines)]
            + stdout.split(separator: "\n").reversed().map(String.init)
        let result = lines.lazy.compactMap { line -> [String: Any]? in
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  obj["type"] as? String == "result" else { return nil }
            return obj
        }.first
        let err = String(stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard let result else {
            return classify(stdout + "\n" + stderr) ?? .failed(log: "exit \(status), no result; stderr: \(err)")
        }
        let text = result["result"] as? String ?? ""
        let subtype = result["subtype"] as? String ?? "?"
        let errors = (result["errors"] as? [String] ?? []).joined(separator: " ")
        if result["is_error"] as? Bool == true || subtype != "success" || status != 0 {
            let apiStatus = result["api_error_status"].map { "\($0)" } ?? "none"
            return classify([text, errors, stderr].joined(separator: "\n"))
                ?? .failed(log: "exit \(status), \(subtype), api status \(apiStatus); errors: \(errors.prefix(300)); stderr: \(err)")
        }
        if result["stop_reason"] as? String == "refusal" { return .refused }
        if let structured = result["structured_output"], JSONSerialization.isValidJSONObject(structured),
           let data = try? JSONSerialization.data(withJSONObject: structured) {
            return .answer(data)
        }
        return .answer(Data(jsonText(text).utf8))
    }

    /// Sign-in, plan-limit, outdated-CLI and server-trouble messages, in any of the CLI's
    /// wordings. Nil for anything else.
    public static func classify(_ text: String) -> Outcome? {
        let lower = text.lowercased()
        if lower.contains("unknown option") || lower.contains("unknown argument") { return .outdated }
        if ["not logged in", "/login", "invalid api key", "oauth token has expired", "authentication_error"]
            .contains(where: lower.contains) { return .notSignedIn }
        if lower.contains("limit"),
           ["hit your", "usage limit", "limit reached", "out of extra usage", "weekly limit", "session limit"]
            .contains(where: lower.contains) {
            let pattern = try! Regex(#"(?i)resets\s+(?:at\s+)?([^·\n|]+)"#)
            let resets = text.firstMatch(of: pattern)?.output[1].substring
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "."))) }
            return .limit(resets: resets.flatMap(resetTime))
        }
        if ["overloaded", "api error: 5", "api error: 429", "internal server error", "rate_limit_error",
            "status 529", "status 500", "status 503", "connection error", "timed out"]
            .contains(where: lower.contains) { return .serverBusy }
        return nil
    }

    /// The CLI's "resets ..." words, only when they look like a time ("3pm (Asia/Singapore)",
    /// "Dec 14 at 9am"): at most 40 characters of letters, digits, spaces and : / ( ) + - . , _.
    /// Anything else is dropped rather than shown.
    static func resetTime(_ text: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: " :/()+-.,_"))
        guard !text.isEmpty, text.count <= 40, text.unicodeScalars.allSatisfy({ allowed.contains($0) && $0.isASCII }) else { return nil }
        return text
    }

    /// The JSON object in a text answer: code fences and any words around it dropped.
    public static func jsonText(_ text: String) -> String {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return text }
        return String(text[start...end])
    }
}
