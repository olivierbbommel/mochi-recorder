import Foundation
import Testing
@testable import MochiKit

@Test func mergesTurnsAndFormatsCopy() {
    let call = Call(id: "2026-10-31_140200", title: "Northwind creative review",
                    startedAt: ISO8601DateFormatter().date(from: "2026-10-31T06:02:00Z")!,
                    duration: 38 * 60, appName: "Google Meet", themName: "Ilse")
    let segs = [
        Segment(speaker: .me, start: 0, end: 2, text: "Quick one."),
        Segment(speaker: .me, start: 2, end: 4, text: "Before the cut."),
        Segment(speaker: .them, start: 5, end: 7, text: "Agreed."),
    ]
    let text = TranscriptText.copyText(call: call, segments: segs)
    #expect(text.contains("Me: Quick one. Before the cut.\n\nIlse: Agreed."))
    #expect(text.hasPrefix("Northwind creative review\n"))
    #expect(!text.contains("00:"))
}

@Test func collapsesLoops() {
    #expect(TranscriptText.collapseRepeats("you can see you can see you can see you can see you can see the reef")
            == "you can see the reef")
    #expect(TranscriptText.collapseRepeats("yes yes yes") == "yes yes yes")
}

@Test func dropsWordlessLines() {
    let segs = [Segment(speaker: .me, start: 0, end: 1, text: " ."), Segment(speaker: .me, start: 2, end: 3, text: "Okay.")]
    #expect(TranscriptText.clean(segs).map(\.text) == ["Okay."])
}

@Test func durations() {
    #expect(TranscriptText.duration(38 * 60) == "38 min")
    #expect(TranscriptText.duration(124 * 60) == "2 h 04 min")
    #expect(TranscriptText.clock(763) == "12:43")
}

@Test func dropsSpeakerBleed() {
    let segs = [
        Segment(speaker: .them, start: 0, end: 6, text: "Hello everyone, thanks for joining the call today."),
        Segment(speaker: .me, start: 0.3, end: 6.2, text: "Hello everyone. Thanks for joining the call today."),
        Segment(speaker: .me, start: 8, end: 10, text: "Thanks, glad to be here with you all."),
    ]
    let kept = TranscriptText.removeBleed(segs)
    #expect(kept.count == 2)
    #expect(kept.last?.text.hasPrefix("Thanks, glad") == true)
}

@Test func oldTaskFilesStillLoad() throws {
    let json = #"[{"id":"2B1C3E0A-6E52-4A0B-9C59-2A9D8E0F1A11","text":"Old","done":true,"createdAt":"2026-10-31T06:00:00Z"}]"#
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    let tasks = try d.decode([TaskItem].self, from: Data(json.utf8))
    #expect(tasks.first?.status == .done)
}

@Test func taskNotesRoundTrip() throws {
    var task = TaskItem(text: "Send the quote")
    task.notes = "Lena wants the grading line split out.\nBy Friday."
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    let back = try d.decode(TaskItem.self, from: e.encode(task))
    #expect(back.text == "Send the quote" && back.notes == task.notes)
    // Tasks saved before notes existed have none.
    let old = #"{"id":"2B1C3E0A-6E52-4A0B-9C59-2A9D8E0F1A11","text":"Old","status":"todo","createdAt":"2026-10-31T06:00:00Z"}"#
    #expect(try d.decode(TaskItem.self, from: Data(old.utf8)).notes == nil)
}

@Test func overdue() {
    let yesterday = Date().addingTimeInterval(-86_400)
    #expect(TaskItem(text: "a", due: yesterday).isOverdue())
    #expect(!TaskItem(text: "a", status: .done, due: yesterday).isOverdue())
    #expect(!TaskItem(text: "a", due: Date()).isOverdue())
}

@Test func timedTranscriptAndStamps() {
    let call = Call(id: "2026-11-16_170000", title: "Call: Oli / Memo / Katie",
                    startedAt: ISO8601DateFormatter().date(from: "2026-11-16T09:00:00Z")!, duration: 1800, appName: "Google Meet")
    let segs = [
        Segment(speaker: .me, start: 3, end: 5, text: "Hi all."),
        Segment(speaker: .them, start: 143, end: 150, text: "The reef piece is ready.", name: "Dana"),
    ]
    let text = TranscriptText.timedText(call: call, segments: segs)
    #expect(text.contains("[00:00:03] Me: Hi all."))
    #expect(text.contains("[00:02:23] Dana: The reef piece is ready."))
    #expect(TranscriptText.stamp(3725) == "01:02:05")
    #expect(TranscriptText.seconds(fromStamp: "00:02:23") == 143)
    #expect(TranscriptText.seconds(fromStamp: "[2:23]") == 143)
    #expect(TranscriptText.seconds(fromStamp: "") == nil)
    #expect(TranscriptText.seconds(fromStamp: "soon") == nil)
}

@Test func summarySpellsOliRight() throws {
    #expect(Summary.fixName("Olli will draft the roadmap; Ollie agreed.", owner: "Oli") == "Oli will draft the roadmap; Oli agreed.")
    #expect(Summary.fixName("Oliver and the owner", owner: "Oli") == "Oliver and the owner")
    // Someone else's Mochi may know a real Olli.
    #expect(Summary.fixName("Olli will draft it.", owner: "Lena") == "Olli will draft it.")
    // Old notes on disk said "Olli": they read back as "Oli".
    let old = #"{"text":"Olli met Dana.","topics":[],"actionItems":[{"name":"Olli","items":["Send the deck."]}],"provider":"Claude","writtenAt":"2026-11-01T10:00:00Z"}"#
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    let s = try d.decode(Summary.self, from: Data(old.utf8)).withNamesFixed(owner: "Oli")
    #expect(s.text == "Oli met Dana.")
    #expect(s.actionItems.first?.name == "Oli")
    #expect(s.steps == [Summary.NextStep(owner: "Oli", title: "", detail: "Send the deck.")])
    #expect(!s.hasFullNotes)
    #expect(MochiServer.names(of: MochiServer.legacy).contains("Oli"))
}

@Test func notesMarkdown() throws {
    let call = Call(id: "2026-11-16_170000", title: "Reef review",
                    startedAt: ISO8601DateFormatter().date(from: "2026-11-16T09:00:00Z")!, duration: 1800, appName: "Google Meet")
    let steps = [Summary.NextStep(owner: "Dana", title: "Send Photos", detail: "Share the opening photos."),
                 Summary.NextStep(owner: "Oli", title: "Draft Roadmap", detail: "Draft the roadmap by Friday.", done: true)]
    let s = Summary(text: "Reef piece update.", topics: [.init(title: "Opening", lead: "The opening went well.", points: ["Dana showed photos."])],
                    actionItems: Summary.actionItems(from: steps), provider: "Claude",
                    decisions: [.init(title: "Roadmap review", detail: "Oli drafts it for approval.", agreed: false)],
                    nextSteps: steps,
                    details: [.init(title: "Opening night", lines: [.init(text: "Dana showed the photos.", at: 143),
                                                                    .init(text: "Everyone liked it.", at: nil)])])
    let quick = s.quickMarkdown(call: call)
    #expect(quick.hasPrefix("# Reef review\n"))
    #expect(quick.contains("**Opening**\n- Dana showed photos."))
    #expect(quick.contains("- [ ] [Dana] Send Photos: Share the opening photos."))
    #expect(quick.contains("- [x] [Oli] Draft Roadmap: Draft the roadmap by Friday."))
    #expect(!quick.contains("## Details"))
    let full = s.fullMarkdown(call: call)
    #expect(full.contains("## Decisions"))
    #expect(full.contains("**Needs further discussion**"))
    #expect(full.contains("**Opening night**: Dana showed the photos. (00:02:23) Everyone liked it."))
    #expect(s.actionItems.map(\.name) == ["Dana", "Oli"])
    // Round trip keeps the new parts.
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    var expected = s
    expected.writtenAt = Date(timeIntervalSince1970: s.writtenAt.timeIntervalSince1970.rounded(.down))
    let back = try d.decode(Summary.self, from: e.encode(expected))
    #expect(back == expected)
}

@Test func dropsMeLinesThatAreOnlyRoomNoise() {
    // 16 kHz mic track: 0-1 s room noise at 0.002, 1-2 s speech at 0.2.
    var mic = [Float](repeating: 0, count: 32_000)
    for i in 0..<16_000 { mic[i] = (i % 2 == 0 ? 0.002 : -0.002) }
    for i in 16_000..<32_000 { mic[i] = (i % 2 == 0 ? 0.2 : -0.2) }
    let segs = [
        Segment(speaker: .me, start: 0.1, end: 0.9, text: "You can get it."),
        Segment(speaker: .me, start: 1.1, end: 1.9, text: "Hey guys."),
        Segment(speaker: .them, start: 0.1, end: 0.9, text: "Hi Oli."),
    ]
    let kept = TranscriptText.dropQuietMe(segs, samples: mic, rate: 16_000)
    #expect(kept.map(\.text) == ["Hey guys.", "Hi Oli."])
    #expect(abs(TranscriptText.peakLevel(mic, rate: 16_000, from: 0, to: 2) - 0.2) < 0.001)
    // Times past the end of the track are safe.
    #expect(TranscriptText.peakLevel(mic, rate: 16_000, from: 5, to: 9) == 0)
}
