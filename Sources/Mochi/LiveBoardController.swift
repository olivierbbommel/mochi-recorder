import Foundation
import MochiKit
import Observation
import os

/// The live board of one recording: asks Claude about once a minute while the call goes on
/// (Settings, "Live board during calls", off unless he turns it on), applies the changes with his
/// edits winning, and keeps it in the call's folder (board.json). Failures never touch recording
/// or captions: the board just says it is paused.
@Observable
@MainActor
final class LiveBoardController {
    /// On only while Claude summaries are on too (turning those off hides the switch).
    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: "liveBoard") && (UserDefaults.standard.string(forKey: "summaries") ?? "claude") == "claude"
    }

    enum Status: Equatable {
        case waiting
        case updating
        case updated(Date)
        case paused(String)
    }

    let callID: String
    private let folder: URL
    private(set) var board: LiveBoard
    private(set) var status: Status = .waiting
    private(set) var stopped = false

    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var sentLines = 0
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var pausedUntil: Date?
    /// Lines of the transcript the board has taken in (the last update that was applied).
    @ObservationIgnored private var appliedLines = 0
    @ObservationIgnored private var contextText: String?
    /// The invite and earlier calls (CallContext.text): set once at the start, the same in every
    /// update after (so the API reads it from the cache).
    @ObservationIgnored private var historyText = ""
    @ObservationIgnored private var historyFrozen = false
    /// Fences the history in the system part on the Claude plan route: one per call, so the
    /// cached system part stays the same all call long.
    @ObservationIgnored private let fence = "=====MOCHI-DATA-\(UUID().uuidString)====="
    @ObservationIgnored private var briefRequest: Task<Void, Never>?
    @ObservationIgnored private var contextGeneration = 0
    /// The context of the brief on the board or being written; the one whose request failed.
    @ObservationIgnored private var briefContext: CallContext?
    @ObservationIgnored private var failedContext: CallContext?
    /// The "Before this call" brief is being written.
    private(set) var briefing = false
    @ObservationIgnored private let log = Logger(subsystem: "com.example.mochi", category: "live-board")

    init(callID: String, folder: URL) {
        self.callID = callID
        self.folder = folder
        board = LiveBoard.load(from: folder) ?? LiveBoard()
    }

    /// From the recording's timer, every few seconds. Sends an update when one is due; a tick
    /// while one is running is skipped, never queued. `paused`: the recording is paused. The
    /// switch or summaries turned off, or a pause, cancel a request still running, and its answer
    /// is never applied.
    func tick(segments: [Segment], title: String, paused: Bool, context: @escaping () -> String) {
        guard !stopped else { return }
        guard Self.enabled, !paused else {
            if request != nil { request?.cancel(); request = nil }
            if !Self.enabled, briefRequest != nil { briefRequest?.cancel(); briefRequest = nil; briefing = false; briefContext = nil }
            status = .paused(paused ? "Paused with the recording" : "The live board is off")
            return
        }
        if status == .paused("Paused with the recording") || status == .paused("The live board is off") { status = .waiting }
        let lines = BoardEngine.transcript(segments)
        guard BoardEngine.due(now: Date(), lines: lines.count, sentLines: sentLines, last: last,
                              busy: request != nil, pausedUntil: pausedUntil) else { return }
        // Only when due: on the key route this reads the Keychain.
        guard Summarizer.canSummarize else {
            status = .paused("Paused: Claude is not set up")
            pausedUntil = Date().addingTimeInterval(300)
            return
        }
        let previous = sentLines
        sentLines = lines.count
        last = Date()
        status = .updating
        let snapshot = board
        // His projects and open tasks: once per call.
        if contextText == nil { contextText = context() }
        let ctx = contextText ?? ""
        historyFrozen = true
        let history = historyText
        // Only what is new since the last applied update, with a little before it.
        let window = BoardEngine.window(lines, applied: appliedLines)
        let sending = lines.count
        request = Task {
            do {
                let (update, usage) = try await BoardClaude.update(title: title, context: ctx, history: history, fence: fence, lines: window.lines, board: snapshot)
                guard !Task.isCancelled, !stopped, Self.enabled else { return }
                request = nil
                // His edits made while Claude was thinking are on `board`, not on the snapshot.
                board.apply(update)
                board.save(to: folder)
                appliedLines = sending
                pausedUntil = nil
                status = .updated(Date())
                log.info("board: \(Int(usage.seconds * 1000)) ms, \(window.lines.count) lines, in \(usage.input) + cache \(usage.cacheRead)/\(usage.cacheWrite), out \(usage.output)")
            } catch let failure as BoardClaude.Failure {
                guard !Task.isCancelled, !stopped else { return }
                request = nil
                switch failure {
                case .notSetUp, .signedOut:
                    status = .paused("Paused: Claude is not set up")
                    pausedUntil = Date().addingTimeInterval(300)
                case .limit(let resets):
                    // Until the reset when the CLI says it (about), else half an hour.
                    status = .paused(resets.map { "Paused: Claude limit reached, resumes about \($0)" } ?? "Paused: Claude limit reached, trying again in 30 minutes")
                    pausedUntil = Date().addingTimeInterval(1800)
                case .noCredit:
                    status = .paused("Paused: the Claude API key has no credit left")
                    pausedUntil = .distantFuture
                case .busy, .failed:
                    status = .paused("Paused: Claude did not answer, trying again in a minute")
                    pausedUntil = Date().addingTimeInterval(60)
                }
                // Those lines were never applied: the next try sends them again.
                sentLines = previous
            } catch {
                guard !Task.isCancelled, !stopped else { return }
                request = nil
                status = .paused("Paused: Claude did not answer, trying again in a minute")
                pausedUntil = Date().addingTimeInterval(60)
                sentLines = previous
            }
        }
    }

    /// Each gathering of the context gets a number; only the newest one is used (an earlier,
    /// poorer one that arrives late is ignored).
    func newContextGeneration() -> Int {
        contextGeneration += 1
        return contextGeneration
    }

    /// At the start of the call (and again if the call matches an event later): what Mochi knows
    /// from the invite and earlier calls with these people. It goes with every board update until
    /// the first one is sent, and makes one request for the "Before this call" brief when there
    /// is something to say (earlier calls or invite notes). A richer context that arrives before
    /// the board took any history replaces the brief; a failed attempt is not repeated unless the
    /// context got richer. A failure leaves the board as it always was.
    func prepare(_ context: CallContext, title: String, generation: Int) {
        guard !stopped, generation == contextGeneration else { return }
        if !historyFrozen { historyText = context.isEmpty ? "" : context.text() }
        guard context.wantsBrief, Self.enabled else { return }
        // A brief from this context or a richer one is there or on its way.
        if let had = briefContext, !context.isRicher(than: had) { return }
        // A brief already on the board stays once the board took history, or when it came from
        // an earlier run of the app (board.json).
        if board.brief != nil, historyFrozen || briefContext == nil { return }
        if let failed = failedContext, !context.isRicher(than: failed) { return }
        guard Summarizer.canSummarize else { return }
        briefRequest?.cancel()
        briefContext = context
        briefing = true
        let history = context.text()
        briefRequest = Task {
            do {
                let (brief, usage) = try await BoardClaude.brief(title: title, history: history)
                guard !Task.isCancelled, !stopped, Self.enabled else { return }
                briefRequest = nil
                briefing = false
                board.setBrief(brief, replacing: !historyFrozen)
                board.save(to: folder)
                log.info("brief: \(Int(usage.seconds * 1000)) ms, \(history.count) chars, in \(usage.input) + cache \(usage.cacheRead)/\(usage.cacheWrite), out \(usage.output)")
            } catch {
                guard !Task.isCancelled else { return }
                briefRequest = nil
                briefing = false
                briefContext = nil
                failedContext = context
                log.info("brief failed: \(String(describing: error))")
            }
        }
    }

    /// The call ended: any request still running is cancelled (the notes come first), the
    /// board stays as it is.
    func stop() {
        stopped = true
        request?.cancel()
        request = nil
        briefRequest?.cancel()
        briefRequest = nil
        briefing = false
        briefContext = nil
        if !board.isEmpty { board.save(to: folder) }
    }

    /// Review captures only (DevHooks).
    func reviewStatus(_ s: Status) { status = s }

    // MARK: His edits

    func toggleDone(_ id: String) {
        let done = board.actions.first { $0.id == id }?.done ?? false
        board.tick(id, done: !done)
        board.save(to: folder)
    }

    func dismiss(_ id: String) {
        board.dismiss(id)
        board.save(to: folder)
    }

    func togglePin(_ id: String) {
        let pinned = board.questions.first { $0.id == id }?.pinned ?? false
        board.pin(id, !pinned)
        board.save(to: folder)
    }

    func toggleBrief() {
        board.setBriefCollapsed(!(board.brief?.collapsed ?? false))
        board.save(to: folder)
    }

    func linkTask(_ id: String, _ task: UUID) {
        board.linkTask(id, task)
        board.save(to: folder)
    }
}
