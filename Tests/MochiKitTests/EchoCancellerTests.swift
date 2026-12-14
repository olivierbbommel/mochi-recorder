import XCTest
@testable import MochiKit

/// Speaker echo removal on made-up signals: speech-like noise for each side, a simulated room.
final class EchoCancellerTests: XCTestCase {
    static let rate = 16_000

    /// Speech-like: coloured noise in syllables (about 4 a second) and talk spurts.
    static func voice(seconds: Double, seed: UInt64, level: Float = 0.02, talk: (Double) -> Bool) -> [Float] {
        var state = seed
        func noise() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state >> 11) % 2000) / 1000 - 1
        }
        let n = Int(seconds * Double(rate))
        var out = [Float](repeating: 0, count: n)
        var a: Float = 0, b: Float = 0
        for i in 0..<n {
            let t = Double(i) / Double(rate)
            let v = noise()
            a = 0.9 * a + v
            b = 0.6 * b + a - 0.5 * v
            let syllable = Float(max(0, sin(2 * .pi * 4 * t + Double(seed))))
            out[i] = talk(t) ? level * b * syllable : 0
        }
        return out
    }

    /// The room: `delay` seconds, a short decaying tail, `gain`, and the speaker clock `drift` fast.
    static func room(_ x: [Float], delay: Double, gain: Float, drift: Double = 0) -> [Float] {
        let d = Int(delay * Double(rate))
        let taps: [(Int, Float)] = [(0, 1), (37, -0.5), (90, 0.3), (210, -0.2), (480, 0.1), (900, 0.05)]
        var out = [Float](repeating: 0, count: x.count)
        for i in 0..<x.count {
            var v: Float = 0
            for (lag, w) in taps {
                let pos = Double(i - d - lag) * (1 + drift)
                let j = Int(pos)
                guard j >= 0, j + 1 < x.count else { continue }
                let f = Float(pos - Double(j))
                v += w * (x[j] * (1 - f) + x[j + 1] * f)
            }
            out[i] = gain * v
        }
        return out
    }

    static func energy(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1 * $1) } }
    static func db(_ a: Double, _ b: Double) -> Double { 10 * log10(a / max(b, 1e-15)) }
    static func seconds(_ a: Double, _ b: Double) -> Range<Int> { Int(a * Double(rate))..<Int(b * Double(rate)) }

    /// The canceller block by block, the call track fed as it needs it.
    static func run(mic: [Float], them: [Float], floorGain: Float = 1) -> (out: [Float], canceller: EchoCanceller) {
        let c = EchoCanceller(floorGain: floorGain)
        var out = [Float]()
        for i in stride(from: 0, to: mic.count - 255, by: 256) {
            if c.referenceNeeded > c.referenceEnd {
                c.appendReference((c.referenceEnd..<c.referenceNeeded).map { $0 < them.count ? them[$0] : 0 })
            }
            out += c.process(Array(mic[i..<i + 256]))
        }
        return (out, c)
    }

    func testRemovesEchoWithTheTurnDownOff() {
        let them = Self.voice(seconds: 30, seed: 7) { t in t.truncatingRemainder(dividingBy: 6) < 5 }
        let echo = Self.room(them, delay: 0.08, gain: 0.5)
        let out = Self.run(mic: echo, them: them).out
        let r = Self.seconds(15, 29)
        XCTAssertGreaterThan(Self.db(Self.energy(echo[r]), Self.energy(out[r])), 20, "the filter alone removes 20 dB")
    }

    func testQuietVoiceUnderLoudEchoSurvives() {
        // He answers 10 dB quieter than their voice coming back from the speakers.
        let them = Self.voice(seconds: 60, seed: 7, level: 0.16) { _ in true }
        let me = Self.voice(seconds: 60, seed: 99, level: 0.03) { t in (40..<48).contains(t) }
        let echo = Self.room(them, delay: 0.08, gain: 0.5)
        let gap = Self.db(Self.energy(echo[Self.seconds(40, 48)]), Self.energy(me[Self.seconds(40, 48)]))
        XCTAssertEqual(gap, 10, accuracy: 3, "the echo is about 10 dB louder than him")
        let mic = zip(me, echo).map { $0 + $1 }
        var cleaned = mic
        let report = EchoCanceller.clean(mic: &cleaned, them: them, themStart: 0)
        XCTAssertGreaterThan(report?.windowsCleaned ?? 0, 0)
        let r = Self.seconds(41, 47)
        let wrong = zip(cleaned[r], me[r]).reduce(0.0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
        XCTAssertGreaterThan(Self.db(Self.energy(me[r]), wrong), 6, "his voice clearly above what is left")
        XCTAssertEqual(Self.db(Self.energy(cleaned[r]), Self.energy(me[r])), 0, accuracy: 2, "and not turned down")
    }

    func testFollowsDelayAndDrift() {
        let them = Self.voice(seconds: 40, seed: 3) { _ in true }
        // 150 ms away, and the speaker clock runs 150 ppm fast (6 ms over the 40 s).
        let echo = Self.room(them, delay: 0.15, gain: 0.4, drift: 0.00015)
        let (out, c) = Self.run(mic: echo, them: them)
        XCTAssertNotNil(c.delay)
        XCTAssertEqual(c.skew, -0.00015, accuracy: 0.00002, "the drift is measured")
        let r = Self.seconds(30, 39)
        XCTAssertGreaterThan(Self.db(Self.energy(echo[r]), Self.energy(out[r])), 15)
    }

    func testHeadsetCallIsLeftExactlyAlone() {
        let them = Self.voice(seconds: 70, seed: 11) { t in t.truncatingRemainder(dividingBy: 7) < 4 }
        let me = Self.voice(seconds: 70, seed: 12) { t in t.truncatingRemainder(dividingBy: 7) >= 3 }
        var mic = me
        let report = EchoCanceller.clean(mic: &mic, them: them, themStart: 0)
        XCTAssertEqual(report?.sampled, true, "decided from samples, the call itself not processed")
        XCTAssertEqual(mic, me)
    }

    func testHeadsetSwitchMidCallLeavesTheRestAlone() {
        // Speakers for 40 s, then a headset: the mic hears only him while they keep talking.
        let them = Self.voice(seconds: 90, seed: 21) { _ in true }
        let me = Self.voice(seconds: 90, seed: 22) { t in t.truncatingRemainder(dividingBy: 5) < 2 }
        let echo = Self.room(them, delay: 0.06, gain: 0.5)
        let mic = (0..<me.count).map { me[$0] + ($0 < 40 * Self.rate ? echo[$0] : 0) }
        var cleaned = mic
        let report = EchoCanceller.clean(mic: &cleaned, them: them, themStart: 0)
        XCTAssertGreaterThan(report?.windowsCleaned ?? 0, 0)
        XCTAssertEqual(Array(cleaned[Self.seconds(60, 90)]), Array(mic[Self.seconds(60, 90)]), "no echo there: as recorded")
        // In the window with the switch, nothing of theirs is put into the mic.
        let r = Self.seconds(45, 60)
        let wrong = zip(cleaned[r], me[r]).reduce(0.0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
        XCTAssertGreaterThan(Self.db(Self.energy(me[r]), wrong), 15)
    }

    func testLiveStreamRemovesEchoAndKeepsTime() {
        let them = Self.voice(seconds: 20, seed: 5) { _ in true }
        let mic = Self.room(them, delay: 0.05, gain: 0.5)
        let stream = EchoStream()
        var out: [EchoStream.Chunk] = []
        var i = 0
        while i < mic.count {
            let n = min(333, mic.count - i)
            if i >= 16_000 { stream.reference(Array(them[i..<i + n]), time: Double(i) / 16_000) }
            out += stream.mic(Array(mic[i..<i + n]), time: Double(i) / 16_000)
            i += n
        }
        out += stream.flush()
        let all = out.flatMap(\.samples)
        XCTAssertEqual(all.count, mic.count)
        XCTAssertEqual(out.first?.time, 0)
        for (a, b) in zip(out, out.dropFirst()) {
            XCTAssertEqual(b.time, a.time + Double(a.samples.count) / 16_000, accuracy: 1e-9)
        }
        XCTAssertEqual(out.flatMap(\.original), mic, "the original rides along unchanged")
        let r = Self.seconds(14, 19)
        XCTAssertGreaterThan(Self.db(Self.energy(mic[r]), Self.energy(all[r])), 10, "echo actually removed live")
    }

    func testGapInTheMicRestartsAtTheRealTime() {
        let them = Self.voice(seconds: 40, seed: 8) { _ in true }
        let echo = Self.room(them, delay: 0.07, gain: 0.5)
        let stream = EchoStream()
        var out: [EchoStream.Chunk] = []
        // 10 s, then the mic is gone for 8 s (a Bluetooth reconnect), then back.
        for i in stride(from: 0, to: 40 * 16_000 - 320, by: 320) {
            stream.reference(Array(them[i..<i + 320]), time: Double(i) / 16_000)
            if i < 10 * 16_000 || i >= 18 * 16_000 { out += stream.mic(Array(echo[i..<i + 320]), time: Double(i) / 16_000) }
        }
        out += stream.flush()
        let after = out.first { $0.time >= 10.5 }
        XCTAssertEqual(after?.time ?? 0, 18, accuracy: 1.0 / 16_000, "lines after the gap keep their real time")
        let late = out.filter { $0.time >= 34 && $0.time < 39 }
        let mic = late.flatMap(\.original), cleaned = late.flatMap(\.samples)
        XCTAssertGreaterThan(Self.db(Self.energy(mic[...]), Self.energy(cleaned[...])), 10, "and echo removal works again")
    }

    func testMicStartingLateWithAFarDelay() {
        // The live mic timeline starts at 5 s; the room is 0.4 s away, past where the filter starts.
        let them = Self.voice(seconds: 35, seed: 9) { _ in true }
        let echo = Self.room(them, delay: 0.4, gain: 0.5)
        let stream = EchoStream()
        var out: [EchoStream.Chunk] = []
        for i in stride(from: 5 * 16_000, to: 35 * 16_000 - 320, by: 320) {
            stream.reference(Array(them[i..<i + 320]), time: Double(i) / 16_000)
            out += stream.mic(Array(echo[i..<i + 320]), time: Double(i) / 16_000)
        }
        let late = out.filter { $0.time >= 28 }
        XCTAssertGreaterThan(Self.db(Self.energy(late.flatMap(\.original)[...]), Self.energy(late.flatMap(\.samples)[...])), 10)
    }

    func testBadNumbersDoNotStopIt() {
        let them = Self.voice(seconds: 30, seed: 4) { _ in true }
        var echo = Self.room(them, delay: 0.05, gain: 0.5)
        var reference = them
        echo[10 * 16_000] = .nan
        echo[10 * 16_000 + 5] = .infinity
        reference[12 * 16_000] = .nan
        let (out, _) = Self.run(mic: echo, them: reference)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        let r = Self.seconds(24, 29)
        XCTAssertGreaterThan(Self.db(Self.energy(echo[r]), Self.energy(out[r])), 15)
    }

    func testMusicLikeReferenceNeverMakesItLouder() {
        // A ringtone: the same quarter second over and over, so the delay is ambiguous.
        let loop = Self.voice(seconds: 0.25, seed: 13, level: 0.05) { _ in true }
        let them = (0..<(30 * 16_000)).map { loop[$0 % loop.count] }
        let echo = Self.room(them, delay: 0.08, gain: 0.5)
        let me = Self.voice(seconds: 30, seed: 14) { t in t.truncatingRemainder(dividingBy: 4) < 1 }
        let mic = zip(me, echo).map { $0 + $1 }
        let out = Self.run(mic: mic, them: them, floorGain: 0.5).out
        for s in 0..<29 {
            let r = Self.seconds(Double(s), Double(s + 1))
            XCTAssertLessThanOrEqual(Self.energy(out[r]), Self.energy(mic[r]) * 1.0001 + 1e-9, "second \(s)")
        }
    }

    func testDecimatorKeepsSpeechAndStopsAliasing() {
        func tone(_ hz: Double) -> [Float] { (0..<48_000).map { Float(sin(2 * .pi * hz * Double($0) / 48_000)) } }
        var d = Decimator()
        let low = d.process(tone(1_000), time: 0).samples
        var e = Decimator()
        let high = e.process(tone(12_000), time: 0).samples
        let lowPower = Self.energy(low.dropFirst(100)) / Double(low.count - 100)
        let highPower = Self.energy(high.dropFirst(100)) / Double(high.count - 100)
        XCTAssertEqual(lowPower, 0.5, accuracy: 0.05, "1 kHz passes")
        XCTAssertGreaterThan(Self.db(lowPower, highPower), 30, "12 kHz does not fold down to 4 kHz")
    }

    func testEchoedLinesDropOwnWordsStay() {
        let theirs = "Zorbel kettles ship to Varnholm on Thursday and the plinth crates follow two days later with the brass fittings Quell asked for at the review and the spare lids"
        let them = Segment(speaker: .them, start: 10, end: 24, text: theirs)
        // Their 30 words heard back, four of them misheard.
        var heard = theirs.split(separator: " ").map(String.init)
        for (i, w) in [(1, "kettle"), (5, "un"), (12, "followed"), (20, "Quill")] { heard[i] = w }
        let echo = Segment(speaker: .me, start: 10.3, end: 24.2, text: heard.joined(separator: " "))
        // Talking over them: some of their words, and plenty of his own.
        let over = Segment(speaker: .me, start: 12, end: 16, text: "Thursday crates fine but hold the brass ones please")
        let mine = Segment(speaker: .me, start: 30, end: 32, text: "Sounds good to me.")
        // His words and the echo run into one line: his sentence stays, the echo goes.
        let merged = Segment(speaker: .me, start: 18, end: 25, text: "Oh wow, okay. No worries at all. " + heard.joined(separator: " ") + ".")
        let kept = TranscriptText.removeBleed([them, echo, over, merged, mine], bySentence: true)
        XCTAssertEqual(kept.map(\.text), [them.text, over.text, "Oh wow, okay. No worries at all.", mine.text])
    }

    func testEchoResidueLinesGoHisQuietWordsStay() {
        // 20 ms levels: a line that lost 25 dB to echo removal, and one of his at 10 dB under the echo.
        let before = [Float](repeating: 0.1, count: 500)
        var after = before
        for i in 0..<100 { after[i] = 0.1 * powf(10, -25 / 20) }
        for i in 200..<300 { after[i] = 0.1 * powf(10, -10 / 20) }
        let lines = [Segment(speaker: .me, start: 0, end: 2, text: "garbled residue words here"),
                     Segment(speaker: .me, start: 4, end: 6, text: "Yes, send it Thursday."),
                     Segment(speaker: .me, start: 7, end: 9, text: "Untouched line of mine.")]
        let kept = TranscriptText.dropEchoResidue(lines, before: before, after: after)
        XCTAssertEqual(kept.map(\.text), ["Yes, send it Thursday.", "Untouched line of mine."])
    }

    func testEchoSpansAndResidueInsideThem() {
        let them = [Segment(speaker: .them, start: 10, end: 14, text: "The plinth crates ship to Varnholm on Thursday.")]
        // The raw mic heard their line back (a span); and a line of his own (no span).
        let raw = [Segment(speaker: .me, start: 10.2, end: 14.1, text: "the plinth crates ship to Varnholm Thursday"),
                   Segment(speaker: .me, start: 20, end: 22, text: "Fine, book the van for Friday.")]
        let spans = TranscriptText.echoSpans(raw: raw, them: them)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.start, 10.2)
        // Levels before and after echo removal, and the residue the canceller expects (16 ms blocks).
        let before = [Float](repeating: 0.1, count: 1500)
        var after = before
        for i in 500..<700 { after[i] = 0.1 * powf(10, -8 / 20) }      // 10-14 s: lost only 8 dB...
        let residue = [Float](repeating: 0.1 * 0.1 * 256 * powf(10, -8 / 10), count: 1900)   // ...which is the residue
        let cleaned = [Segment(speaker: .me, start: 10.5, end: 13.5, text: "garbled plank grates"),
                       Segment(speaker: .me, start: 20, end: 22, text: "Fine, book the van for Friday.")]
        let kept = TranscriptText.dropEchoResidue(cleaned, before: before, after: after, echoSpans: spans, residue: residue)
        XCTAssertEqual(kept.map(\.text), ["Fine, book the van for Friday."], "residue in a span goes, his line stays")
        // His voice over them in the span: well above the residue, it stays.
        var louder = after
        for i in 500..<700 { louder[i] = 0.1 }
        XCTAssertEqual(TranscriptText.dropEchoResidue(cleaned, before: before, after: louder, echoSpans: spans, residue: residue).count, 2)
    }

    /// The line-by-line bleed check as it was before echo removal (main), for comparison.
    static func mainBleed(_ segments: [Segment]) -> [Segment] {
        func words(_ t: String) -> Set<String> { Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let them = segments.filter { $0.speaker == .them }.map { ($0, words($0.text)) }
        return segments.filter { seg in
            guard seg.speaker == .me else { return true }
            let mine = words(seg.text)
            guard mine.count >= 3 else { return true }
            return !them.contains { o, t in o.start < seg.end + 2 && seg.start < o.end + 2 && Double(mine.intersection(t).count) / Double(mine.count) >= 0.6 }
        }
    }

    func testHeadsetCallsKeepTheOldBleedCheck() {
        let them = Segment(speaker: .them, start: 10, end: 16, text: "The plinth crates ship Thursday with the brass fittings Quell asked for.")
        let cases = [
            Segment(speaker: .me, start: 16.5, end: 20, text: "Right, I see. So the crates ship Thursday with the brass fittings."),
            Segment(speaker: .me, start: 12, end: 15, text: "Yes. Plinth crates Thursday brass fittings Quell asked."),
            Segment(speaker: .me, start: 30, end: 32, text: "Sounds good to me."),
        ]
        let all = [them] + cases
        XCTAssertEqual(TranscriptText.clean(all).map(\.text), Self.mainBleed(all).map(\.text), "a headset call: as before")
    }

    func testOneFrameOfHisKeepsALongLine() {
        // 4 s line: everything lost 25 dB except half a second of his answer, which lost 3.
        let before = [Float](repeating: 0.1, count: 300)
        var after = before.map { $0 * powf(10, -25 / 20) }
        for i in 100..<125 { after[i] = 0.1 * powf(10, -3 / 20) }
        let line = Segment(speaker: .me, start: 0, end: 4, text: "garble garble yes Thursday works garble")
        XCTAssertEqual(TranscriptText.dropEchoResidue([line], before: before, after: after).count, 1)
        // Inside an echo span too, against the residue the canceller expected there.
        let residue = [Float](repeating: 0.1 * 0.1 * 256 * powf(10, -20 / 10), count: 400)
        XCTAssertEqual(TranscriptText.dropEchoResidue([line], before: before, after: after, echoSpans: [(0, 4)], residue: residue).count, 1)
    }

    func testQuietAnswerInsideAnEchoSpanWithModerateRemoval() {
        // A long echo tail past the filter's reach: only moderate removal, so the turn-down engages.
        let them = Self.voice(seconds: 70, seed: 31, level: 0.16) { _ in true }
        let near = Self.room(them, delay: 0.06, gain: 0.5)
        let far = Self.room(them, delay: 0.42, gain: 0.05)
        let me = Self.voice(seconds: 70, seed: 32, level: 0.03) { t in (50..<53).contains(t) }
        let mic = (0..<me.count).map { me[$0] + near[$0] + far[$0] }
        var cleaned = mic
        guard let report = EchoCanceller.clean(mic: &cleaned, them: them, themStart: 0) else { return XCTFail() }
        XCTAssertGreaterThan(report.windowsCleaned, 0)
        let removed = Self.db(Self.energy((near + [])[Self.seconds(40, 49)]) + Self.energy(far[Self.seconds(40, 49)]),
                              zip(cleaned[Self.seconds(40, 49)], me[Self.seconds(40, 49)]).reduce(0.0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) })
        XCTAssertLessThan(removed, 20, "moderate removal, as in a real room")
        // His answer sits in a long line inside an echo span.
        let line = Segment(speaker: .me, start: 46, end: 56, text: "garble Thursday works for me garble")
        let kept = TranscriptText.dropEchoResidue([line], before: TranscriptText.levels(mic, rate: 16_000),
                                                  after: TranscriptText.levels(cleaned, rate: 16_000),
                                                  echoSpans: [(44, 58)], residue: report.residue)
        XCTAssertEqual(kept.count, 1, "his quiet answer keeps the line")
    }

    func testBackwardJumpInTheMic() {
        let them = Self.voice(seconds: 40, seed: 41) { _ in true }
        let echo = Self.room(them, delay: 0.3, gain: 0.5)
        let stream = EchoStream()
        var out: [EchoStream.Chunk] = []
        var t = 0
        // 12 s, then the recording's timeline steps back a second (both tracks), then 27 s more.
        for i in stride(from: 0, to: 40 * 16_000 - 320, by: 320) {
            let shown = i < 12 * 16_000 ? i : i - 16_000
            stream.reference(Array(them[i..<i + 320]), time: Double(shown) / 16_000)
            out += stream.mic(Array(echo[i..<i + 320]), time: Double(shown) / 16_000)
            t = shown
        }
        _ = t
        let late = out.filter { $0.time >= 31 && $0.time < 37 }
        XCTAssertGreaterThan(Self.db(Self.energy(late.flatMap(\.original)[...]), Self.energy(late.flatMap(\.samples)[...])), 8)
    }

    func testDistortingSpeakerWindowsStayAsRecorded() {
        // A speaker that clips hard and a long room: the filter cannot get 10 dB out.
        let them = Self.voice(seconds: 70, seed: 51, level: 0.2) { _ in true }
        let clipped = them.map { 0.25 * tanh(6 * $0) }
        let echo = zip(Self.room(clipped, delay: 0.08, gain: 0.6), Self.room(clipped, delay: 0.45, gain: 0.3)).map { $0 + $1 }
        let me = Self.voice(seconds: 70, seed: 52) { t in t.truncatingRemainder(dividingBy: 6) < 2 }
        let mic = zip(me, echo).map { $0 + $1 }
        var cleaned = mic
        let report = EchoCanceller.clean(mic: &cleaned, them: them, themStart: 0)
        XCTAssertEqual(report?.windowsCleaned, 0)
        XCTAssertEqual(cleaned, mic, "as recorded")
    }
}
