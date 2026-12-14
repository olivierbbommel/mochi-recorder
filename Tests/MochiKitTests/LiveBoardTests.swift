import XCTest
@testable import MochiKit

/// The live board's rules: his edits always win over Claude's later changes.
final class LiveBoardTests: XCTestCase {
    typealias C = LiveBoard.Change

    func board() -> LiveBoard {
        var b = LiveBoard()
        b.apply(.init(now: "Plinth crate dates", changes: [
            C(op: .add, kind: .topic, id: "t1", title: "Crate shipping", points: ["Ships Thursday"], decision: false),
            C(op: .add, kind: .action, id: "a1", owner: "Lena", text: "Send the revised quote", mine: false),
            C(op: .add, kind: .action, id: "a2", owner: "Oli", text: "Book the van", mine: true),
            C(op: .add, kind: .question, id: "q1", text: "Does Thursday include the brass fittings?"),
            C(op: .add, kind: .question, id: "q2", text: "Who signs off the quote?"),
        ]))
        return b
    }

    func testDismissedNeverComesBack() {
        var b = board()
        b.dismiss("q1")
        b.dismiss("t1")
        b.apply(.init(now: nil, changes: [C(op: .add, kind: .question, id: "q1", text: "Does Thursday include the fittings?"),
                                         C(op: .update, kind: .topic, id: "t1", title: "Crates")]))
        XCTAssertFalse(b.questions.contains { $0.id == "q1" })
        XCTAssertFalse(b.topics.contains { $0.id == "t1" })
    }

    func testPinnedIsNeverRewordedOrRemoved() {
        var b = board()
        b.pin("q2")
        b.apply(.init(now: nil, changes: [C(op: .update, kind: .question, id: "q2", text: "Something else"),
                                         C(op: .remove, kind: .question, id: "q2")]))
        XCTAssertEqual(b.questions.first { $0.id == "q2" }?.text, "Who signs off the quote?")
        // Three new questions: the pinned one stays, the newest two of the rest fill the board.
        b.apply(.init(now: nil, changes: (3...5).map { C(op: .add, kind: .question, id: "q\($0)", text: "Question \($0)?") }))
        XCTAssertEqual(b.questions.map(\.id), ["q2", "q4", "q5"])
    }

    func testTickedStaysTickedAndUntouched() {
        var b = board()
        b.tick("a2")
        b.apply(.init(now: nil, changes: [C(op: .update, kind: .action, id: "a2", owner: "Lena", text: "Book a bigger van"),
                                         C(op: .remove, kind: .action, id: "a2")]))
        let a = b.actions.first { $0.id == "a2" }
        XCTAssertEqual(a?.done, true)
        XCTAssertEqual(a?.text, "Book the van")
        // A task made from an action: Claude no longer changes it either.
        b.linkTask("a1", UUID())
        b.apply(.init(now: nil, changes: [C(op: .remove, kind: .action, id: "a1")]))
        XCTAssertNotNil(b.actions.first { $0.id == "a1" })
    }

    func testIDsAreStableAndUpdatesKeepWhatIsNotSaid() {
        var b = board()
        b.apply(.init(now: "Fittings", changes: [C(op: .update, kind: .topic, id: "t1", title: "", points: [], decision: true)]))
        XCTAssertEqual(b.topics.map(\.id), ["t1"])
        XCTAssertEqual(b.topics[0].title, "Crate shipping", "an empty title changes nothing")
        XCTAssertEqual(b.topics[0].points, ["Ships Thursday"], "empty points change nothing")
        XCTAssertTrue(b.topics[0].decision)
        XCTAssertEqual(b.now, "Fittings")
        // Updates name a card by its id; an add is always a new card with Mochi's next id.
        b.apply(.init(now: nil, changes: [C(op: .update, kind: .action, id: "a1", owner: "Lena", text: "Send the quote by Friday"),
                                         C(op: .add, kind: .action, id: "a1", owner: "Marco", text: "Check the dock height")]))
        XCTAssertEqual(b.actions.first { $0.id == "a1" }?.text, "Send the quote by Friday")
        XCTAssertEqual(b.actions.last?.id, "a3", "a model id that collides becomes a new card")
    }

    func testMalformedAnswersAreIgnored() {
        XCTAssertNil(LiveBoard.Update.parse(Data("not json".utf8)))
        XCTAssertNil(LiveBoard.Update.parse(Data("[1,2]".utf8)))
        let messy = #"{"now": 5, "changes": [{"op":"explode","kind":"topic","id":"t9"}, {"op":"add","kind":"action","id":"a b/../x","text":"x"}, "nope", {"op":"add","kind":"question","id":"q7","text":"Real one?"}]}"#
        let update = LiveBoard.Update.parse(Data(messy.utf8))
        XCTAssertNil(update?.now)
        XCTAssertEqual(update?.changes.map(\.id), ["q7"])
        var b = board()
        b.apply(update!)
        XCTAssertTrue(b.questions.contains { $0.text == "Real one?" })
    }

    func testTextIsTidied() {
        var b = LiveBoard()
        b.apply(.init(now: "Crates \u{2014} dates", changes: [C(op: .add, kind: .question, id: "q1", text: "Line one\nline two " + String(repeating: "x", count: 400))]))
        XCTAssertEqual(b.now, "Crates, dates")
        b.apply(.init(now: "Units 10\u{2013}15", changes: []))
        XCTAssertEqual(b.now, "Units 10-15", "a range keeps its meaning")
        XCTAssertFalse(b.questions[0].text.contains("\n"))
        XCTAssertLessThanOrEqual(b.questions[0].text.count, 160)
    }

    func testWhenToAsk() {
        let t0 = Date()
        XCTAssertTrue(BoardEngine.due(now: t0, lines: 6, sentLines: 0, last: nil, busy: false))
        XCTAssertFalse(BoardEngine.due(now: t0, lines: 6, sentLines: 0, last: nil, busy: true), "one at a time: skip the tick")
        XCTAssertFalse(BoardEngine.due(now: t0, lines: 3, sentLines: 0, last: nil, busy: false), "not enough said")
        XCTAssertFalse(BoardEngine.due(now: t0.addingTimeInterval(30), lines: 20, sentLines: 6, last: t0, busy: false), "a minute apart")
        XCTAssertTrue(BoardEngine.due(now: t0.addingTimeInterval(61), lines: 20, sentLines: 6, last: t0, busy: false))
        XCTAssertFalse(BoardEngine.due(now: t0.addingTimeInterval(61), lines: 20, sentLines: 6, last: t0, busy: false,
                                       pausedUntil: t0.addingTimeInterval(600)), "paused after a plan limit")
    }

    func testRoundTripOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mochi-board-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var b = board()
        b.dismiss("q1")
        b.updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        b.save(to: dir)
        XCTAssertEqual(LiveBoard.load(from: dir), b)
    }

    func testPromptTextShowsHisEdits() {
        var b = board()
        b.pin("q2"); b.tick("a2"); b.dismiss("q1")
        let text = BoardEngine.boardText(b)
        XCTAssertTrue(text.contains("q2: Who signs off the quote? [pinned by him"))
        XCTAssertTrue(text.contains("a2: Oli: Book the van [ticked by him"))
        XCTAssertTrue(text.contains("never suggest them again"))
        XCTAssertTrue(text.contains("- Does Thursday include the brass fittings?"))
        let lines = BoardEngine.transcript([Segment(speaker: .them, start: 63, end: 65, text: "Thursday works.", speakerID: "s2"),
                                            Segment(speaker: .me, start: 66, end: 67, text: "Great.")])
        XCTAssertEqual(lines, ["[1:03] Speaker 2: Thursday works.", "[1:06] Me: Great."])
    }

    func testDismissedTextDoesNotComeBackUnderANewID() {
        var b = board()
        b.dismiss("q2")
        b.apply(.init(now: nil, changes: [C(op: .add, kind: .question, id: "q9", text: "Who will sign off the quote?"),
                                         C(op: .add, kind: .question, id: "q10", text: "Is the venue ready for Thursday?")]))
        XCTAssertFalse(b.questions.contains { $0.text.contains("sign off") })
        XCTAssertTrue(b.questions.contains { $0.text.contains("venue") })
    }

    func testAnIDOfAnotherKindTouchesNothing() {
        var b = board()
        b.tick("a2")
        // Claude points a question change at an action's id: no action changes, it is a new question.
        b.apply(.init(now: nil, changes: [C(op: .remove, kind: .question, id: "a2"),
                                         C(op: .update, kind: .question, id: "a2", text: "Should we book two vans?")]))
        XCTAssertEqual(b.actions.first { $0.id == "a2" }?.done, true)
        XCTAssertTrue(b.questions.contains { $0.text == "Should we book two vans?" && $0.id.hasPrefix("q") })
        // Dismissing a question never removes an action.
        b.dismiss("q1")
        XCTAssertEqual(b.actions.count, 2)
    }

    func testOnlyNewLinesAreSentWithOverlap() {
        let lines = (0..<130).map { "line \($0)" }
        let w = BoardEngine.window(lines, applied: 100)
        XCTAssertEqual(w.from, 40, "40 lines before the new ones, on a 40-line boundary")
        XCTAssertEqual(w.lines.first, "line 40")
        XCTAssertEqual(BoardEngine.window(lines, applied: 0).from, 0)
    }

    func testContextHasNoTaskIDs() {
        let task = TaskItem(text: "Send Lena the drawings", callID: nil, projectID: nil)
        let text = BoardEngine.context(projects: [], tasks: [task], callDate: Date())
        XCTAssertTrue(text.contains("Send Lena the drawings"))
        XCTAssertFalse(text.contains(task.id.uuidString))
        XCTAssertFalse(text.contains("suggested tasks"))
    }
}
