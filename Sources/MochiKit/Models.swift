import Foundation

/// A project tag (Northwind, Studio, Personal, or any he adds). Calls and tasks store its id.
public struct Project: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// A system colour name from `Project.colors`.
    public var color: String
    /// What the project is about, in a line. Helps Mochi pick the right project for a suggested task.
    public var note: String?
    /// Last edit, for sync between devices (the newer side wins). Nil on projects never edited since.
    public var updatedAt: Date?

    public init(id: String = UUID().uuidString.lowercased(), name: String, color: String, note: String? = nil,
                updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.note = note
        self.updatedAt = updatedAt
    }

    /// The first colour no project uses yet (blue when all are taken).
    public static func freeColor(in projects: [Project]) -> String {
        colors.first { c in !projects.contains { $0.color == c } } ?? "blue"
    }

    /// The projects a fresh Mochi starts with: the owner's on his, Work and Personal on anyone else's.
    public static var defaults: [Project] {
        MochiServer.isLegacyOwner ? [Project(id: "northwind", name: "Northwind", color: "teal"),
                                 Project(id: "studio", name: "Studio", color: "orange"),
                                 Project(id: "personal", name: "Personal", color: "green")]
            : [Project(id: "work", name: "Work", color: "blue"),
               Project(id: "personal", name: "Personal", color: "green")]
    }

    public static let colors = ["red", "orange", "yellow", "green", "mint", "teal", "cyan", "blue", "indigo", "purple", "pink", "brown", "gray"]

    /// The first project whose name appears in a meeting title, nil when none does.
    public static func guess(from title: String, in projects: [Project]) -> Project? {
        let t = title.lowercased().replacingOccurrences(of: " ", with: "")
        return projects.first { t.contains($0.name.lowercased().replacingOccurrences(of: " ", with: "")) }
    }
}

public enum Speaker: String, Codable, Sendable {
    case me
    case them
}

public struct Segment: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var speaker: Speaker
    /// Seconds from the start of the recording.
    public var start: Double
    public var end: Double
    public var text: String
    /// ISO code the engine heard ("en", "nl"), never shown.
    public var language: String?
    /// Which voice on the other side said it ("s1", "s2", in order of first words), when the
    /// after-call pass told the voices apart. Nil on a call's Me lines, live lines and older calls.
    /// In an in-person recording the owner's own voice keeps it after being named "Me".
    public var speakerID: String?
    /// That voice's name ("Lena") once the owner named it or Mochi recognised it. Kept on the line so
    /// the name travels with the transcript to the other devices and to Claude.
    public var name: String?

    public init(id: UUID = UUID(), speaker: Speaker, start: Double, end: Double, text: String, language: String? = nil,
                speakerID: String? = nil, name: String? = nil) {
        self.id = id
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.language = language
        self.speakerID = speakerID
        self.name = name
    }
}

public enum CallStatus: String, Codable, Sendable {
    case recording
    case transcribing
    case ready
    case failed
}

public struct Call: Codable, Hashable, Sendable, Identifiable {
    /// Also the folder name: 2026-11-01_143000.
    public var id: String
    public var title: String
    public var startedAt: Date
    /// Recorded seconds (pauses excluded).
    public var duration: Double
    public var appName: String?
    public var projectID: String?
    public var eventID: String?
    public var status: CallStatus
    /// The other side's name ("Pap"), nil shows "Them".
    public var themName: String?
    /// The call app's audio was never captured.
    public var micOnly: Bool
    public var failure: String?
    /// The Mac that recorded it ("the owner's Mac mini"). The audio lives only there.
    public var device: String?
    /// Last change to anything that syncs (title, project, notes, transcript, summary).
    public var updatedAt: Date?

    public init(id: String, title: String, startedAt: Date, duration: Double = 0, appName: String? = nil,
                projectID: String? = nil, eventID: String? = nil, status: CallStatus = .recording,
                themName: String? = nil, micOnly: Bool = false, failure: String? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.duration = duration
        self.appName = appName
        self.projectID = projectID
        self.eventID = eventID
        self.status = status
        self.themName = themName
        self.micOnly = micOnly
        self.failure = failure
    }

    public static func newID(at date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        return f.string(from: date)
    }

    public var themLabel: String { themName?.isEmpty == false ? themName! : "Them" }

    enum CodingKeys: String, CodingKey {
        case id, title, startedAt, duration, appName, eventID, status, themName, micOnly, failure, device, updatedAt
        case projectID = "project"
    }
}

public enum TaskStatus: String, Codable, CaseIterable, Sendable, Identifiable {
    case todo
    case inProgress = "in-progress"
    case blocked
    case done

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .todo: "To Do"
        case .inProgress: "In Progress"
        case .blocked: "Blocked"
        case .done: "Done"
        }
    }

    /// The order the board and the list show them in.
    public static let ordered: [TaskStatus] = [.todo, .inProgress, .blocked, .done]
}

public struct TaskItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// The title: short, one line, like a reminder's.
    public var text: String
    /// Optional detail under the title, any length.
    public var notes: String?
    public var status: TaskStatus
    public var callID: String?
    public var projectID: String?
    /// The deadline (a day; the time part is ignored).
    public var due: Date?
    /// Why it is blocked, or what it waits on.
    public var blockedReason: String?
    public var createdAt: Date
    public var doneAt: Date?
    /// Last change, for two-way sync (the newer side wins).
    public var updatedAt: Date
    /// Where it was made: "mochi" or "claude".
    public var source: String?

    public var done: Bool { status == .done }

    public init(id: UUID = UUID(), text: String, status: TaskStatus = .todo, callID: String? = nil,
                projectID: String? = nil, due: Date? = nil, createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.status = status
        self.callID = callID
        self.projectID = projectID
        self.due = due
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    /// Past its deadline and not done.
    public func isOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let due, status != .done else { return false }
        return calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
    }

    enum CodingKeys: String, CodingKey { case id, text, notes, status, done, callID, project, due, blockedReason, createdAt, doneAt, updatedAt, source }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        // Files from before statuses existed only say done or not.
        status = try c.decodeIfPresent(TaskStatus.self, forKey: .status)
            ?? ((try c.decodeIfPresent(Bool.self, forKey: .done)) == true ? .done : .todo)
        callID = try c.decodeIfPresent(String.self, forKey: .callID)
        projectID = try c.decodeIfPresent(String.self, forKey: .project)
        due = try? c.decodeIfPresent(Date.self, forKey: .due)
        blockedReason = try c.decodeIfPresent(String.self, forKey: .blockedReason)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        doneAt = try c.decodeIfPresent(Date.self, forKey: .doneAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        source = try c.decodeIfPresent(String.self, forKey: .source)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(callID, forKey: .callID)
        try c.encodeIfPresent(projectID, forKey: .project)
        try c.encodeIfPresent(due, forKey: .due)
        try c.encodeIfPresent(blockedReason, forKey: .blockedReason)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(doneAt, forKey: .doneAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(source, forKey: .source)
    }
}

/// The written summary of a call, in the shape of Google Meet's Gemini notes: a one-line overview,
/// topics (a title, a one-line lead, bullets), decisions (agreed, or needing more discussion), next
/// steps with an owner each, and details per topic whose sentences point back into the transcript.
/// Summaries written before 2026-11-17 have only the overview, topics and action items.
public struct Summary: Codable, Hashable, Sendable {
    public struct Topic: Codable, Hashable, Sendable {
        public var title: String
        public var lead: String
        public var points: [String]
        public init(title: String, lead: String, points: [String]) {
            self.title = title
            self.lead = lead
            self.points = points
        }
    }

    public struct Owner: Codable, Hashable, Sendable {
        public var name: String
        public var items: [String]
        public init(name: String, items: [String]) {
            self.name = name
            self.items = items
        }
    }

    public struct Decision: Codable, Hashable, Sendable {
        public var title: String
        public var detail: String
        /// False: "Needs further discussion".
        public var agreed: Bool
        public init(title: String, detail: String, agreed: Bool) {
            self.title = title
            self.detail = detail
            self.agreed = agreed
        }
    }

    /// "[Kay] Send wall dimensions: send the office wall size to Memo."
    public struct NextStep: Codable, Hashable, Sendable {
        public var owner: String
        public var title: String
        public var detail: String
        public var done: Bool
        public init(owner: String, title: String, detail: String, done: Bool = false) {
            self.owner = owner
            self.title = title
            self.detail = detail
            self.done = done
        }
        enum CodingKeys: String, CodingKey { case owner, title, detail, done }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            owner = try c.decodeIfPresent(String.self, forKey: .owner) ?? ""
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
            done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        }
    }

    /// One topic of the Details: its sentences, each with the second in the call it comes from.
    public struct DetailTopic: Codable, Hashable, Sendable {
        public struct Line: Codable, Hashable, Sendable {
            public var text: String
            /// Seconds from the start of the recording; nil when Claude gave no time.
            public var at: Double?
            public init(text: String, at: Double?) {
                self.text = text
                self.at = at
            }
        }
        public var title: String
        public var lines: [Line]
        public init(title: String, lines: [Line]) {
            self.title = title
            self.lines = lines
        }
    }

    /// The one-line overview.
    public var text: String
    public var topics: [Topic]
    public var actionItems: [Owner]
    public var provider: String
    public var writtenAt: Date
    /// Tasks Mochi suggests for the owner, waiting for his review. Nil on summaries written before
    /// suggestions existed (those show the old Action Items with + buttons).
    public var suggestions: [TaskSuggestion]?
    /// Nil on summaries written before the Gemini-style notes.
    public var decisions: [Decision]?
    public var nextSteps: [NextStep]?
    public var details: [DetailTopic]?

    public init(text: String, topics: [Topic], actionItems: [Owner], provider: String, writtenAt: Date = Date(),
                suggestions: [TaskSuggestion]? = nil, decisions: [Decision]? = nil, nextSteps: [NextStep]? = nil,
                details: [DetailTopic]? = nil) {
        self.text = text
        self.topics = topics
        self.actionItems = actionItems
        self.provider = provider
        self.writtenAt = writtenAt
        self.suggestions = suggestions
        self.decisions = decisions
        self.nextSteps = nextSteps
        self.details = details
    }

    enum CodingKeys: String, CodingKey { case text, topics, actionItems, provider, writtenAt, suggestions, decisions, nextSteps, details }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        topics = try c.decodeIfPresent([Topic].self, forKey: .topics) ?? []
        actionItems = try c.decodeIfPresent([Owner].self, forKey: .actionItems) ?? []
        provider = try c.decode(String.self, forKey: .provider)
        writtenAt = try c.decode(Date.self, forKey: .writtenAt)
        // One unreadable suggestion must not cost the whole summary.
        suggestions = try? c.decodeIfPresent([TaskSuggestion].self, forKey: .suggestions)
        decisions = try? c.decodeIfPresent([Decision].self, forKey: .decisions)
        nextSteps = try? c.decodeIfPresent([NextStep].self, forKey: .nextSteps)
        details = try? c.decodeIfPresent([DetailTopic].self, forKey: .details)
        // Older summaries called him "Olli".
        self = withNamesFixed()
    }

    /// The names the owner goes by in owners and action items (MochiServer).
    public static var ownNames: Set<String> { MochiServer.ownerNames }

    /// The owner is "Oli": speech recognition and models like to write "Olli" or "Ollie".
    /// Only on a Mochi whose owner is Oli: someone else's may well know an Olli.
    public static func fixName(_ text: String, owner: String = MochiServer.ownerShortName) -> String {
        guard owner == "Oli", text.contains("Oll") else { return text }
        return text.replacingOccurrences(of: #"\bOll(?:ie|i|y)\b"#, with: "Oli", options: .regularExpression)
    }

    /// Every text with the owner's name spelled right.
    public func withNamesFixed(owner: String = MochiServer.ownerShortName) -> Summary {
        let f = { (t: String) in Summary.fixName(t, owner: owner) }
        var s = self
        s.text = f(text)
        s.topics = topics.map { Topic(title: f($0.title), lead: f($0.lead), points: $0.points.map(f)) }
        s.actionItems = actionItems.map { Owner(name: f($0.name), items: $0.items.map(f)) }
        s.decisions = decisions?.map { Decision(title: f($0.title), detail: f($0.detail), agreed: $0.agreed) }
        s.nextSteps = nextSteps?.map { NextStep(owner: f($0.owner), title: f($0.title), detail: f($0.detail), done: $0.done) }
        s.details = details?.map { DetailTopic(title: f($0.title), lines: $0.lines.map { .init(text: f($0.text), at: $0.at) }) }
        return s
    }

    public var pendingSuggestions: [TaskSuggestion] { (suggestions ?? []).filter(\.isPending) }

    /// Next steps; for older summaries, their action items in the same shape.
    public var steps: [NextStep] {
        if let nextSteps { return nextSteps }
        return actionItems.flatMap { o in o.items.map { NextStep(owner: o.name, title: "", detail: $0) } }
    }

    /// Notes that came back broken and should be written again: no overview, nothing to show, or
    /// the model's own JSON leaking into the text (a 70-minute call on 2026-12-09 came back with an
    /// empty overview and one topic whose lead ended in "','points':[]}").
    public var looksBroken: Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if topics.isEmpty && (details ?? []).isEmpty { return true }
        var texts = [text]
        texts += topics.flatMap { [$0.title, $0.lead] + $0.points }
        texts += (details ?? []).flatMap { [$0.title] + $0.lines.map(\.text) }
        texts += (decisions ?? []).flatMap { [$0.title, $0.detail] }
        texts += (nextSteps ?? []).flatMap { [$0.owner, $0.title, $0.detail] }
        return texts.contains(where: Summary.hasLeakedJSON)
    }

    /// The schema's own syntax in the text: a quoted key like `'points':[` or an empty `[]}`.
    /// Never found in written notes.
    public static func hasLeakedJSON(_ text: String) -> Bool {
        text.range(of: #"['"][a-z_]+['"]\s*:\s*[\[{'"]|\[\]\s*\}"#, options: .regularExpression) != nil
    }

    /// Whether this summary has the Full notes parts (decisions and details).
    public var hasFullNotes: Bool { details != nil || decisions != nil }

    /// Action items grouped by owner, from next steps, for older readers of the summary (the iPhone
    /// app before this change and the Claude connector).
    public static func actionItems(from steps: [NextStep]) -> [Owner] {
        var out: [Owner] = []
        for step in steps {
            let line = NextStep.line(step)
            if let i = out.firstIndex(where: { $0.name == step.owner }) { out[i].items.append(line) }
            else { out.append(Owner(name: step.owner, items: [line])) }
        }
        return out
    }

    // MARK: Markdown, for Copy and Save as Markdown

    /// "Quick notes": the overview, topics with bullets, next steps.
    public func quickMarkdown(call: Call? = nil) -> String {
        var out = header(call)
        out += [text]
        for t in topics {
            out += ["", "**\(t.title)**"]
            out += t.points.map { "- \($0)" }
        }
        out += stepsMarkdown()
        return Summary.finish(out)
    }

    /// "Full notes": summary, decisions, next steps, details with times.
    public func fullMarkdown(call: Call? = nil) -> String {
        var out = header(call)
        out += ["## Summary", "", text]
        for t in topics where !t.lead.isEmpty {
            out += ["", "**\(t.title)**  ", t.lead]
        }
        if let decisions, !decisions.isEmpty {
            out += ["", "## Decisions"]
            for (label, agreed) in [("Agreed", true), ("Needs further discussion", false)] {
                let group = decisions.filter { $0.agreed == agreed }
                guard !group.isEmpty else { continue }
                out += ["", "**\(label)**", ""]
                out += group.map { "- **\($0.title)**: \($0.detail)" }
            }
        }
        out += stepsMarkdown(heading: "## Next steps")
        if let details, !details.isEmpty {
            out += ["", "## Details"]
            for d in details {
                let body = d.lines.map { line in
                    line.at.map { "\(line.text) (\(TranscriptText.stamp($0)))" } ?? line.text
                }.joined(separator: " ")
                out += ["", "**\(d.title)**: \(body)"]
            }
        } else if !topics.isEmpty {
            out += ["", "## Details"]
            for t in topics {
                out += ["", "**\(t.title)**"]
                out += t.points.map { "- \($0)" }
            }
        }
        return Summary.finish(out)
    }

    /// The Quick notes Markdown; kept for older callers.
    public var markdown: String { quickMarkdown() }

    private func header(_ call: Call?) -> [String] {
        guard let call else { return [] }
        return ["# \(call.title)", "", TranscriptText.header(call), ""]
    }

    private func stepsMarkdown(heading: String = "**Next steps**") -> [String] {
        let steps = self.steps
        guard !steps.isEmpty else { return [] }
        return ["", heading, ""] + steps.map { "- [\($0.done ? "x" : " ")] [\($0.owner)] \(NextStep.line($0))" }
    }

    private static func finish(_ lines: [String]) -> String {
        lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }
}

extension Summary.NextStep {
    /// "Send wall dimensions: send the office wall size to Memo." (or just the one that is set).
    public static func line(_ step: Summary.NextStep) -> String {
        let title = step.title.trimmingCharacters(in: .whitespaces)
        let detail = step.detail.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { return detail }
        if detail.isEmpty { return title }
        return "\(title): \(detail)"
    }
}
