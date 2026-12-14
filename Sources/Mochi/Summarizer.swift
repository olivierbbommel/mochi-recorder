import Foundation
import MochiKit
import Security

/// Writes a call summary with Claude, shaped like Gemini's meeting notes (quick notes, full notes with
/// decisions, next steps and timed details), plus suggested tasks for review.
/// Raw HTTP (there is no official Swift SDK). What leaves the Mac, and only when summaries are on:
/// the transcript text, the call's title, and for the suggestions his project names and notes and
/// the text of his open and recent tasks.
enum Summarizer {
    static let model = "claude-opus-5-5"

    enum Failure: LocalizedError {
        case noKey, http(Int, String), refused, unreadable, incomplete
        // The subscription route (Claude Code CLI).
        case cliMissing, cliSignedOut, cliLimit(String?), cliTimeout, cliOutdated, cliServer, cliFailed

        /// What went wrong, in words someone who has never seen the API can act on.
        static func plain(_ code: Int, _ body: String) -> String {
            let message = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])
                .flatMap { $0["error"] as? [String: Any] }.flatMap { $0["message"] as? String } ?? String(body.prefix(160))
            switch code {
            case 401: return "Claude did not accept the API key. Check it in Settings, under Summaries."
            case 403: return "This Claude API key may not use the model. Check the key's workspace at console.anthropic.com."
            case 429: return "Claude is busy or the key's limit was reached. Try again in a minute."
            case 500...599: return "Claude is having trouble right now. Try again in a minute."
            case 400 where message.localizedCaseInsensitiveContains("credit"):
                return "The Claude account has no credit left. Add credit at console.anthropic.com, then try again."
            default: return "Claude returned \(code): \(message.prefix(160))"
            }
        }
        var errorDescription: String? {
            switch self {
            case .noKey: "No Claude API key. Add one in Settings."
            case .http(let code, let body): Self.plain(code, body)
            case .refused: "Claude declined to summarise this call."
            case .unreadable: "The summary came back in a form Mochi could not read."
            case .incomplete: "Claude's notes came back incomplete twice. Try again in a minute."
            case .cliMissing: "Claude Code is not installed. Install it and sign in once, or switch to an API key in Settings."
            case .cliSignedOut: "Claude Code is not signed in. Open Terminal, run claude and sign in once, then try again."
            case .cliLimit(let resets):
                "Your Claude plan's usage limit is reached." + (resets.map { " It resets \($0)." } ?? " Try again when it resets.")
            case .cliTimeout: "Claude took more than 5 minutes and was stopped. Try again in a minute."
            case .cliOutdated: "This version of Claude Code is too old for Mochi. Update Claude Code (run claude update in Terminal), then try again."
            case .cliServer: "Claude is busy or having trouble right now. Try again in a minute."
            case .cliFailed: "Claude Code stopped with an error. Try again, or run claude in Terminal to see why."
            }
        }

        /// A bad answer, not a bad key or account: worth one more try.
        var isWorthRetrying: Bool {
            switch self {
            case .unreadable, .incomplete: true
            case .http(let code, _): code == 429 || code >= 500
            case .cliServer: true
            case .noKey, .refused, .cliMissing, .cliSignedOut, .cliLimit, .cliTimeout, .cliOutdated, .cliFailed: false
            }
        }
    }

    /// What writes the notes: the API key, or the Claude subscription through the Claude Code CLI.
    enum Source: String { case key, subscription }

    /// Settings' choice ("claudeSource"), saved only when he picks it (Settings, or the Welcome
    /// switch he turns on). Unset is the key: an update must never start sending calls to Claude
    /// on its own. Demo and test runs (MOCHI_ROOT) never run the CLI unless MOCHI_CLI=1.
    static var source: Source {
        get {
            if CloudSync.isDemoRun, ProcessInfo.processInfo.environment["MOCHI_CLI"] != "1" { return .key }
            return UserDefaults.standard.string(forKey: "claudeSource").flatMap(Source.init) ?? .key
        }
        // Demo and test runs share the real app's settings: they never choose for it.
        set { if !CloudSync.isDemoRun { UserDefaults.standard.set(newValue.rawValue, forKey: "claudeSource") } }
    }

    /// Whether notes can be written at all: a key, or Claude Code to run (signed in or not: that
    /// failure says what to do).
    static var canSummarize: Bool {
        source == .key ? apiKey() != nil : ClaudeCLI.binary() != nil
    }

    /// The key old Mochi stored: Keychain service "mochi", account "ANTHROPIC_API_KEY".
    static func apiKey() -> String? {
        // Demo and test runs never read the Keychain; a review run can pass a key in the environment.
        guard !CloudSync.isDemoRun else {
            return ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
        }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "mochi",
                                    kSecAttrAccount as String: "ANTHROPIC_API_KEY",
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func saveKey(_ key: String) {
        guard !CloudSync.isDemoRun else { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "mochi",
                                   kSecAttrAccount as String: "ANTHROPIC_API_KEY"]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    private static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["overview", "topics", "decisions", "next_steps", "details", "tasks", "task_updates"],
        "properties": [
            "overview": ["type": "string"],
            "topics": ["type": "array", "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["title", "lead", "points"],
                "properties": [
                    "title": ["type": "string"],
                    "lead": ["type": "string"],
                    "points": ["type": "array", "items": ["type": "string"]],
                ],
            ]],
            "decisions": ["type": "array", "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["title", "detail", "agreed"],
                "properties": [
                    "title": ["type": "string"],
                    "detail": ["type": "string"],
                    "agreed": ["type": "boolean"],
                ],
            ]],
            "next_steps": ["type": "array", "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["owner", "title", "detail"],
                "properties": [
                    "owner": ["type": "string"],
                    "title": ["type": "string"],
                    "detail": ["type": "string"],
                ],
            ]],
            "details": ["type": "array", "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["title", "lines"],
                "properties": [
                    "title": ["type": "string"],
                    "lines": ["type": "array", "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["text", "at"],
                        "properties": [
                            "text": ["type": "string"],
                            "at": ["type": "string"],
                        ],
                    ]],
                ],
            ]],
            "tasks": ["type": "array", "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["text", "project", "new_project", "due", "why"],
                "properties": [
                    "text": ["type": "string"],
                    "project": ["type": "string"],
                    "new_project": ["type": "string"],
                    "due": ["type": "string"],
                    "why": ["type": "string"],
                ],
            ]],
            "task_updates": ["type": "array", "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["task_id", "status", "blocked_reason", "due", "why"],
                "properties": [
                    "task_id": ["type": "string"],
                    "status": ["type": "string", "enum": ["", "todo", "in-progress", "blocked", "done"]],
                    "blocked_reason": ["type": "string"],
                    "due": ["type": "string"],
                    "why": ["type": "string"],
                ],
            ]],
        ],
    ]

    /// Written for whoever owns this Mochi (MochiServer).
    private static var system: String {
        // Before setup there is no name: the summaries then call the owner "Me".
        let full = MochiServer.ownerName.isEmpty ? "the person recording" : MochiServer.ownerName
        let me = MochiServer.ownerShortName.isEmpty ? "Me" : MochiServer.ownerShortName
        let about = MochiServer.ownerAbout.isEmpty ? "" : ", who \(MochiServer.ownerAbout)"
        // Speech recognition likes to write "Olli" for Oli; nobody else needs that line.
        let spelling = me == "Oli" ? """
         He goes by Oli: always spell it "Oli", never "Olli", "Ollie" or "Olly", even when the transcript or the \
        meeting title spells it another way.
        """ : (me == full || me == "Me" ? "" : " They go by \(me).")
        return """
    You write meeting notes for \(full)\(about).\(spelling) "Me" in the transcript is \(me). Other labels are the people on the \
    other side: a name when Mochi knows the voice, "Speaker 2" and so on when it does not (use a name for them \
    only when the conversation makes it clear), or "Them" for the whole other side. The transcript comes from \
    speech recognition, so fix obvious recognition mistakes silently. Each turn starts with its time in the \
    recording, [hh:mm:ss].

    Write them the way Google Meet's Gemini notes do: plain, specific, third person ("Kay outlined a possible \
    partnership with the Liberty Science Center"), names, numbers and dates kept.
    overview: one sentence on what the meeting covered and achieved, short enough to read at a glance.
    topics: 2 to 6 topics in the order they came up (fewer for a short call). Each has a short title \
    (3 to 6 words, sentence case), a lead, and 1 to 4 points: complete, short sentences that say who said or \
    did what. The lead is one concrete sentence with the outcome or the key fact of that topic (who, what, \
    numbers, dates), never a vague one like "The group discussed options for X".
    decisions: what the call settled. agreed true for a decision that was made, false for one that \
    "needs further discussion" (raised but left open, or waiting on someone's approval). title: a few words; \
    detail: one or two sentences with who and what next. Empty when nothing was decided.
    next_steps: every commitment anyone made, \(me)'s and other people's. owner: the person's name as the call \
    knows it ("\(me)" for \(full), a full name when it was said, else a first name). title: 2 to 5 words, verb \
    first, Title Case ("Send Wall Dimensions"). detail: one sentence on what exactly and by when. Only real \
    commitments; empty for a call without any.
    details: the call in depth, one entry per topic in order (it may split a topic or add ones too small for \
    topics). title: a few words. lines: 2 to 6 sentences that tell what was said, each with at, the \
    [hh:mm:ss] time of the turn where that specific point is actually said (not the lead-in before it), \
    as "00:02:23", or "" when it sums up several moments.

    Then suggest tasks for \(me) to review. The first message part lists their projects, their open tasks and \
    the call's date.
    tasks: only things \(me) has to do after this call (never tasks for other people). 0 to 6, none is \
    fine. Each text is short: a verb first, at most 8 words ("Send Lena the revised quote"). Skip anything their \
    open tasks already cover.
    project: the exact name of the one project it belongs to, judged from the project notes, their recent tasks, \
    the meeting title and what was said, and from the corrections they made before. "" when none clearly fits.
    new_project: only when no project fits and the call is clearly about a new client or a new piece of ongoing \
    work that will need more tasks: a short name (1 to 3 words). Otherwise "". Never both project and new_project.
    due: "YYYY-MM-DD" when a day was said or clearly implied, counted from the call's date ("by Friday" is the \
    coming Friday). Otherwise "".
    why: a few words from the call on where it came from ("Lena asked for it by Friday"), or "".
    task_updates: changes this call makes clear for their open tasks, by their id: "done" when they say it is done \
    or sent, "in-progress" when they have started, "blocked" with blocked_reason (what or who it waits on) when it \
    is stuck, and due when a new deadline was agreed (status "" when only the deadline changes). Go through \
    every open task against the call: include a change whenever the call says it, even in passing ("I sent that \
    yesterday" is done). Leave out only guesses.

    Write in the language most of the call was in. Never use em dashes; use commas, colons or full stops.
    """
    }

    struct Output: Decodable {
        struct Topic: Decodable { var title: String; var lead: String; var points: [String] }
        struct Decision: Decodable { var title: String; var detail: String; var agreed: Bool }
        struct Step: Decodable { var owner: String; var title: String; var detail: String }
        struct Detail: Decodable {
            struct Line: Decodable { var text: String; var at: String }
            var title: String
            var lines: [Line]
        }
        var overview: String
        var topics: [Topic]
        struct NewTask: Decodable { var text: String; var project: String; var new_project: String; var due: String; var why: String }
        struct Update: Decodable { var task_id: String; var status: String; var blocked_reason: String; var due: String; var why: String }
        var decisions: [Decision]?
        var next_steps: [Step]?
        var details: [Detail]?
        var tasks: [NewTask]?
        var task_updates: [Update]?
    }

    /// `context` is Suggestions.context(...): his projects, open tasks and corrections, sent before
    /// the transcript so the suggested tasks fit what he already has.
    static func summarize(call: Call, segments: [Segment], context: String, projects: [Project],
                          openTasks: [TaskItem]) async throws -> Summary {
        let source = source
        let key = apiKey()
        if source == .key, key == nil { throw Failure.noKey }
        let transcript = TranscriptText.timedText(call: call, segments: segments)
        // Now and then Claude's notes come back broken (empty overview, JSON in the text, cut off),
        // more often on long calls: ask once more, thinking harder, before giving up.
        var lastFailure: Failure = .incomplete
        for effort in ["medium", "high"] {
            do {
                let out = source == .subscription
                    ? try await requestCLI(transcript: transcript, context: context, effort: effort)
                    : try await request(key: key!, transcript: transcript, context: context, effort: effort)
                let summary = build(out, projects: projects, openTasks: openTasks)
                if !summary.looksBroken { return summary }
                lastFailure = .incomplete
            } catch let failure as Failure where failure.isWorthRetrying {
                lastFailure = failure
            }
        }
        if case .unreadable = lastFailure { throw Failure.incomplete }
        throw lastFailure
    }

    private static func request(key: String, transcript: String, context: String, effort: String) async throws -> Output {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 24000,
            "system": system,
            "output_config": ["effort": effort, "format": ["type": "json_schema", "schema": schema]],
            // On a safety decline the API retries on a fallback model inside the same call.
            "fallbacks": "default",
            "messages": [["role": "user", "content": [
                ["type": "text", "text": context],
                ["type": "text", "text": "# The transcript\n\n" + transcript],
            ]]],
        ]
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.http(status, String(decoding: data, as: UTF8.self)) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        switch json["stop_reason"] as? String {
        case "refusal": throw Failure.refused
        case "max_tokens": throw Failure.incomplete
        default: break
        }
        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard let out = try? JSONDecoder().decode(Output.self, from: Data(text.utf8)) else { throw Failure.unreadable }
        return out
    }

    /// The same request through the Claude Code CLI: same system prompt, schema and effort; the
    /// two message parts become one prompt on stdin.
    private static func requestCLI(transcript: String, context: String, effort: String) async throws -> Output {
        let data = try await ClaudeCLI.ask(system: system, schema: schema, model: model, effort: effort,
                                           prompt: context + "\n\n# The transcript\n\n" + transcript)
        guard let out = try? JSONDecoder().decode(Output.self, from: data) else { throw Failure.unreadable }
        return out
    }

    private static func build(_ out: Output, projects: [Project], openTasks: [TaskItem]) -> Summary {
        let suggestions = Suggestions.build(
            tasks: (out.tasks ?? []).map { RawSuggestedTask(text: $0.text, project: $0.project, newProject: $0.new_project,
                                                            due: $0.due, why: $0.why) },
            updates: (out.task_updates ?? []).map { RawTaskUpdate(taskID: $0.task_id, status: $0.status,
                                                                  blockedReason: $0.blocked_reason, due: $0.due, why: $0.why) },
            projects: projects, openTasks: openTasks)
        let steps = (out.next_steps ?? []).map { Summary.NextStep(owner: $0.owner, title: $0.title, detail: $0.detail) }
            .filter { !Summary.NextStep.line($0).isEmpty }
        return Summary(text: out.overview,
                       topics: out.topics.map { Summary.Topic(title: $0.title, lead: $0.lead, points: $0.points) },
                       actionItems: Summary.actionItems(from: steps),
                       provider: "Claude", suggestions: suggestions,
                       decisions: (out.decisions ?? []).map { Summary.Decision(title: $0.title, detail: $0.detail, agreed: $0.agreed) },
                       nextSteps: steps,
                       details: (out.details ?? []).map { d in
                           Summary.DetailTopic(title: d.title, lines: d.lines.map {
                               .init(text: $0.text, at: TranscriptText.seconds(fromStamp: $0.at))
                           })
                       })
            .withNamesFixed()
    }
}
