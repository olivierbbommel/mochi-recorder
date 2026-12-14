import Foundation

/// One speaker's consecutive segments, shown as one block.
public struct Turn: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var speaker: Speaker
    public var start: Double
    public var text: String
    /// The voice on the other side ("s2") and its name, when the call's voices were told apart.
    public var speakerID: String? = nil
    public var name: String? = nil

    public init(id: UUID, speaker: Speaker, start: Double, text: String, speakerID: String? = nil, name: String? = nil) {
        self.id = id; self.speaker = speaker; self.start = start; self.text = text
        self.speakerID = speakerID; self.name = name
    }
}

public enum TranscriptText {
    /// Merges consecutive segments of the same speaker, in time order.
    public static func turns(_ segments: [Segment]) -> [Turn] {
        var out: [Turn] = []
        for s in segments.sorted(by: { $0.start < $1.start }) {
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = out.last, last.speaker == s.speaker, last.speakerID == s.speakerID, last.name == s.name {
                out[out.count - 1].text += " " + text
            } else {
                out.append(Turn(id: s.id, speaker: s.speaker, start: s.start, text: text, speakerID: s.speakerID, name: s.name))
            }
        }
        return out
    }

    /// Whose line it is, as the transcript shows it: "Me", the voice's name, "Speaker 2" when the
    /// call has several unnamed voices, else the call's name for the other side ("Them", "Pap").
    /// `voices` is how many different voices the call's transcript has (`voiceCount`).
    public static func label(speaker: Speaker, speakerID: String?, name: String?, call: Call, voices: Int) -> String {
        if speaker == .me { return "Me" }
        if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        if let speakerID, voices > 1 || isInPerson(call) { return "Speaker \(speakerNumber(speakerID))" }
        return call.themLabel
    }

    public static func label(_ turn: Turn, call: Call, voices: Int) -> String {
        label(speaker: turn.speaker, speakerID: turn.speakerID, name: turn.name, call: call, voices: voices)
    }

    /// How many different voices the other side has in these lines (0 when they were never told apart).
    public static func voiceCount(_ segments: [Segment]) -> Int {
        Set(segments.compactMap { $0.speaker == .them ? $0.speakerID : nil }).count
    }

    /// "s2" is Speaker 2.
    public static func speakerNumber(_ speakerID: String) -> Int {
        Int(speakerID.drop { !$0.isNumber }) ?? 1
    }

    /// A recording made with one microphone (the iPhone in the room): no speaker split.
    public static func isInPerson(_ call: Call) -> Bool { call.appName == "In person" }

    /// An in-person recording read as plain paragraphs: its voices were not told apart (yet).
    /// Once they are, it reads like a call, one labelled turn per speaker.
    public static func readsAsParagraphs(_ call: Call, _ segments: [Segment]) -> Bool {
        isInPerson(call) && !segments.contains { $0.speakerID != nil }
    }

    /// The turns a transcript shows: labelled turns, or paragraphs for an in-person recording
    /// whose voices are not told apart.
    public static func shownTurns(call: Call, segments: [Segment]) -> [Turn] {
        readsAsParagraphs(call, segments) ? paragraphs(segments) : turns(segments)
    }

    /// One voice heard in a recording, for the "Who's speaking?" row: how long it spoke and a
    /// line it said, so it can be recognised even where the audio is not on this device.
    public struct VoiceOverview: Identifiable, Hashable, Sendable {
        public var id: String { speakerID }
        public var speakerID: String
        public var speaker: Speaker
        public var name: String?
        public var seconds: Double
        /// A characteristic thing it said (a long line, cut to about 110 characters).
        public var quote: String
        public var quoteStart: Double
    }

    /// The voices told apart in these lines, in order of their number ("s1" first).
    public static func voiceOverview(_ segments: [Segment]) -> [VoiceOverview] {
        var byID: [String: [Segment]] = [:]
        for s in segments { if let id = s.speakerID { byID[id, default: []].append(s) } }
        return byID.map { id, segs -> VoiceOverview in
            let seconds = segs.reduce(0) { $0 + max(0, $1.end - $1.start) }
            // Prefer a line of 8 to 30 words: long enough to recognise, short enough to read.
            let words = { (s: Segment) in s.text.split(separator: " ").count }
            let pick = segs.filter { (8...30).contains(words($0)) }.max { words($0) < words($1) }
                ?? segs.max { words($0) < words($1) }!
            // A line cut at a voice change can start with the previous sentence's full stop.
            let skip = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
            var quote = String(String.UnicodeScalarView(pick.text.unicodeScalars.drop { skip.contains($0) }))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if quote.count > 110 {
                quote = String(quote.prefix(110))
                if let space = quote.lastIndex(of: " ") { quote = String(quote[..<space]) }
                quote += "…"
            }
            let last = segs.max { $0.start < $1.start }!
            return VoiceOverview(speakerID: id, speaker: last.speaker, name: last.speaker == .me ? nil : last.name,
                                 seconds: seconds, quote: quote, quoteStart: pick.start)
        }
        .sorted { speakerNumber($0.speakerID) < speakerNumber($1.speakerID) }
    }

    /// One-microphone recordings read as paragraphs: a new one after a pause over 1.5 s, or at a
    /// sentence end after 40 s of continuous speech.
    public static func paragraphs(_ segments: [Segment]) -> [Turn] {
        var out: [Turn] = []
        var lastEnd = -10.0
        for s in segments.sorted(by: { $0.start < $1.start }) {
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let pause = s.start - lastEnd
            if let last = out.last, pause <= 1.5,
               !(s.start - last.start > 40 && (last.text.hasSuffix(".") || last.text.hasSuffix("?") || last.text.hasSuffix("!"))) {
                out[out.count - 1].text += " " + text
            } else {
                out.append(Turn(id: s.id, speaker: s.speaker, start: s.start, text: text))
            }
            lastEnd = s.end
        }
        return out
    }

    /// The Copy Transcript format: a header, then "Me: ..." and "Them: ..." (or "Lena: ...", "Speaker 2: ...") turns, a blank line
    /// between turns, no timestamps. This is what the owner pastes into Claude.
    public static func copyText(call: Call, segments: [Segment]) -> String {
        if readsAsParagraphs(call, segments) {
            var lines = [call.title, header(call), "In person, recorded on iPhone", ""]
            for p in paragraphs(segments) { lines.append(p.text); lines.append("") }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        }
        var lines = [call.title, header(call), ""]
        if isInPerson(call) { lines[2] = "In person, recorded on iPhone"; lines.append("") }
        let voices = voiceCount(segments)
        for turn in turns(segments) {
            lines.append("\(label(turn, call: call, voices: voices)): \(turn.text)")
            lines.append("")
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// The transcript Claude summarises: like Copy Transcript, but each turn starts with its time
    /// ("[00:02:23] Lena: ..."), so the Details can point back to the moment it was said.
    public static func timedText(call: Call, segments: [Segment]) -> String {
        var lines = [call.title, header(call), ""]
        if isInPerson(call) { lines[2] = "In person, recorded on iPhone"; lines.append("") }
        if readsAsParagraphs(call, segments) {
            for p in paragraphs(segments) { lines.append("[\(stamp(p.start))] \(p.text)"); lines.append("") }
        } else {
            let voices = voiceCount(segments)
            for turn in turns(segments) {
                lines.append("[\(stamp(turn.start))] \(label(turn, call: call, voices: voices)): \(turn.text)")
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// "00:02:23", always hours, minutes and seconds, like Gemini's notes.
    public static func stamp(_ seconds: Double) -> String {
        let s = seconds.isFinite ? Int(max(0, min(seconds, 1e9))) : 0
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// "00:02:23", "2:23" or "143" as seconds; nil when it is not a time.
    public static func seconds(fromStamp stamp: String) -> Double? {
        let parts = stamp.trimmingCharacters(in: CharacterSet(charactersIn: " []()")).split(separator: ":")
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for p in parts {
            guard let n = Double(p), n >= 0 else { return nil }
            total = total * 60 + n
        }
        return total
    }

    /// "Friday 31 October 2026, 14:02 · 38 min · Google Meet"
    public static func header(_ call: Call) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        var parts = [f.string(from: call.startedAt), duration(call.duration)]
        if let app = call.appName { parts.append(app) }
        return parts.joined(separator: " · ")
    }

    /// "38 min", "2 h 04 min", "under 1 min".
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds < 1e9 else { return "?" }
        let minutes = Int((seconds / 60).rounded())
        if seconds < 30 { return "under 1 min" }
        if minutes < 60 { return "\(max(1, minutes)) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }

    /// "12:43" or "1:02:05".
    public static func clock(_ seconds: Double) -> String {
        let s = seconds.isFinite ? Int(max(0, min(seconds, 1e9))) : 0
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Drops "Me" lines that are the call's own audio picked up by the mic (speakers instead of a
    /// headset): a Them line overlapping in time with mostly the same words.
    /// Bleed removed, and lines with no words at all (a lone "." the engine emits on a breath) or
    /// only a filler ("Uh.", "Mm-hmm") dropped.
    /// `echoRemoved`: speaker echo was found and taken out of this call's mic, so the bleed check
    /// works sentence by sentence; otherwise (a headset call, live) it is the line-by-line check
    /// it always was.
    public static func clean(_ segments: [Segment], echoRemoved: Bool = false) -> [Segment] {
        clean(segments, echoRemovedIn: echoRemoved ? [-Double.infinity...Double.infinity] : [])
    }

    /// `echoRemovedIn`: the stretches of the call (seconds) where echo was taken out of the mic.
    /// Lines there get the sentence-by-sentence bleed check; every other line the ordinary one.
    public static func clean(_ segments: [Segment], echoRemovedIn: [ClosedRange<Double>]) -> [Segment] {
        removeBleed(segments.filter { $0.text.contains { $0.isLetter || $0.isNumber } && !isFiller($0.text) },
                    bySentenceIn: echoRemovedIn)
    }

    static let fillers: Set<String> = ["uh", "uhm", "um", "umm", "hmm", "hm", "mm", "mmm", "mhm", "ah", "eh", "er", "erm", "uhh", "ehm", "euh"]

    /// "Uh.", "Um, uh", "Mm-hmm": nothing but filler sounds.
    public static func isFiller(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty, words.count <= 3 else { return false }
        return words.allSatisfy { fillers.contains($0) }
    }

    /// The loudest 20 ms a "Me" line needs (RMS, full scale 1), about -42 dBFS. Below it the mic is
    /// hearing the room (breath, rustle, a voice across the room), not the owner: AirPods put real
    /// speech at 0.08 to 0.4 and that noise at 0.001 to 0.005 (call 2026-12-09_155920).
    public static let quietMic: Float = 0.008

    /// RMS of the loudest 20 ms frame of `samples` between `from` and `to` seconds (`rate` Hz).
    public static func peakLevel(_ samples: [Float], rate: Double, from: Double, to: Double) -> Float {
        let frame = max(1, Int(rate * 0.02))
        let lo = max(0, min(samples.count, Int(from * rate)))
        let hi = max(lo, min(samples.count, Int(to * rate)))
        var peak: Float = 0
        var i = lo
        while i < hi {
            let end = min(hi, i + frame)
            var sum: Float = 0
            for j in i..<end { sum += samples[j] * samples[j] }
            peak = max(peak, (sum / Float(end - i)).squareRoot())
            i = end
        }
        return peak
    }

    /// RMS of every 20 ms of `samples`, for `dropQuietMe(_:levels:)`: small enough to keep while the
    /// samples themselves are changed (echo removal).
    public static func levels(_ samples: [Float], rate: Double) -> [Float] {
        let frame = max(1, Int(rate * 0.02))
        return stride(from: 0, to: samples.count, by: frame).map { i in
            let end = min(samples.count, i + frame)
            var sum: Float = 0
            for j in i..<end { sum += samples[j] * samples[j] }
            return (sum / Float(end - i)).squareRoot()
        }
    }

    /// `dropQuietMe` from 20 ms levels (`levels(_:rate:)`) of the mic as recorded.
    /// A line it cannot measure (outside the levels, odd times) is kept: never lose his words.
    public static func dropQuietMe(_ segments: [Segment], levels: [Float]) -> [Segment] {
        segments.filter { s in
            guard s.speaker == .me, s.start.isFinite, s.end.isFinite else { return true }
            let lo = max(0, min(levels.count, Int(max(0, s.start) / 0.02)))
            let hi = max(lo, min(levels.count, Int((max(0, s.end) / 0.02).rounded(.up))))
            guard hi > lo else { return true }
            return (levels[lo..<hi].max() ?? 0) >= quietMic
        }
    }

    /// Drops "Me" lines that are the echo canceller's residue of their voice, which the speech
    /// engine turns into garbled words. `before` and `after`: 20 ms levels of the mic as recorded
    /// and as transcribed. A line goes when it lost `belowDB` or more to echo removal; inside
    /// `echoSpans` (where the raw mic's own transcript plainly heard their words back, see
    /// `echoSpans(raw:them:)`) also when it is no louder than twice the residue the canceller
    /// expects there (`residue`, energy per 16 ms block, from `EchoCanceller.Report`). His own
    /// voice sits above that residue even 10 dB under loud speakers.
    public static func dropEchoResidue(_ segments: [Segment], before: [Float], after: [Float], belowDB: Float = 20,
                                       echoSpans: [(start: Double, end: Double)] = [], residue: [Float] = []) -> [Segment] {
        let ratio = powf(10, -belowDB / 20)
        return segments.filter { s in
            guard s.speaker == .me, s.start.isFinite, s.end.isFinite else { return true }
            let lo = max(0, min(before.count, after.count, Int(max(0, s.start) / 0.02)))
            let hi = max(lo, min(before.count, after.count, Int((max(0, s.end) / 0.02).rounded(.up))))
            guard hi > lo else { return true }
            let frames = lo..<hi
            // Nothing of it is left above the room: residue.
            if (after[frames].max() ?? 0) < quietMic { return false }
            // 160 ms in a row that kept their sound (lost under 20 dB) is a word of his: the line
            // stays. A residue line loses 20 dB nearly everywhere, with only stray frames above.
            let sounding = frames.filter { before[$0] >= quietMic }
            if !sounding.isEmpty, !Self.run(of: wordFrames, in: frames, where: { before[$0] >= quietMic && after[$0] > before[$0] * ratio }) {
                return false
            }
            let overlap = echoSpans.reduce(0.0) { $0 + max(0, min($1.end, s.end) - max($1.start, s.start)) }
            guard overlap >= 0.5 * max(s.end - s.start, 0.01), !residue.isEmpty else { return true }
            // Inside an echo span: kept when any 20 ms of it stands clearly above the residue the
            // canceller expects there (energy per 16 ms block, after its own turn-down).
            return Self.run(of: wordFrames, in: frames) { f in
                let b0 = max(0, min(residue.count, f * 20 / 16)), b1 = max(b0, min(residue.count, ((f + 1) * 20 + 15) / 16))
                let expected = b0 < b1 ? residue[b0..<b1].reduce(0, +) / Float(b1 - b0) * 320 / 256 : 0
                return after[f] >= quietMic && after[f] * after[f] * 320 > 4 * expected
            }
        }
    }

    /// 20 ms frames in a row that make a short word ("yes" is about 250 ms).
    static let wordFrames = 8

    /// Whether `count` frames in a row of `frames` pass `test`.
    static func run(of count: Int, in frames: Range<Int>, where test: (Int) -> Bool) -> Bool {
        var streak = 0
        for f in frames {
            streak = test(f) ? streak + 1 : 0
            if streak >= min(count, frames.count) { return true }
        }
        return false
    }

    /// Where the mic, before echo removal, plainly heard their words back: its "Me" lines that the
    /// bleed check takes out whole. `raw`: the raw mic's lines, `them`: the other side's lines.
    public static func echoSpans(raw: [Segment], them: [Segment]) -> [(start: Double, end: Double)] {
        // Each line on its own with the Them lines near it: two lines starting together stay apart.
        raw.filter { line in
            guard line.speaker == .me else { return false }
            let near = them.filter { $0.start < line.end + 2 && line.start < $0.end + 2 }
            return !near.isEmpty && removeBleed([line] + near, bySentence: true).allSatisfy { $0.speaker == .them }
        }.map { ($0.start, $0.end) }
    }

    /// Drops "Me" lines whose audio on the mic track never gets louder than `quietMic`: the speech
    /// engine turned room noise into words. `samples` is the mic track, 0 s at its first sample.
    public static func dropQuietMe(_ segments: [Segment], samples: [Float], rate: Double) -> [Segment] {
        segments.filter { s in
            s.speaker != .me || peakLevel(samples, rate: rate, from: s.start, to: s.end) >= quietMic
        }
    }

    /// Drops "Me" lines that are the other side heard again through the speakers: they overlap a
    /// "Them" line in time (2 s either way) and say mostly the same words.
    ///
    /// Judged a sentence at a time, so his own words in the same line stay: the speech engine often
    /// runs his "Oh wow, okay." and the echo after it into one line.
    public static func removeBleed(_ segments: [Segment], bySentence: Bool = false) -> [Segment] {
        removeBleed(segments, bySentenceIn: bySentence ? [-Double.infinity...Double.infinity] : [])
    }

    static func removeBleed(_ segments: [Segment], bySentenceIn ranges: [ClosedRange<Double>]) -> [Segment] {
        func words(_ t: String) -> Set<String> {
            Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        let them = segments.filter { $0.speaker == .them }.map { ($0, words($0.text)) }
        func cleaned(_ seg: Segment) -> Bool { ranges.contains { $0.contains((seg.start + seg.end) / 2) } }
        guard !ranges.isEmpty else { return lineByLine(segments, them: them, words: words) }
        return segments.compactMap { seg -> Segment? in
            if seg.speaker == .them { return seg }
            if !cleaned(seg) { return lineByLine([seg], them: them, words: words).first }
            return bySentenceLine(seg, them: them, words: words)
        }
    }

    /// Line by line, as on every call without echo removal.
    private static func lineByLine(_ segments: [Segment], them: [(Segment, Set<String>)],
                                   words: (String) -> Set<String>) -> [Segment] {
        segments.filter { seg in
            guard seg.speaker == .me else { return true }
            let mine = words(seg.text)
            guard mine.count >= 3 else { return true }
            return !them.contains { other, theirs in
                other.start < seg.end + 2 && seg.start < other.end + 2 &&
                    Double(mine.intersection(theirs).count) / Double(mine.count) >= 0.6
            }
        }
    }

    /// Sentence by sentence, where echo was removed: an echo sentence goes, his own stays.
    private static func bySentenceLine(_ seg: Segment, them: [(Segment, Set<String>)],
                                       words: (String) -> Set<String>) -> Segment? {
        guard words(seg.text).count >= 3 else { return seg }
        let near = them.filter { other, _ in other.start < seg.end + 2 && seg.start < other.end + 2 }
        guard !near.isEmpty else { return seg }
        // An echo repeats their words, with a few misheard. A sentence stays when enough of it
        // is his own (at least 3 words and 40 percent): he talked over them.
        let all = words(seg.text)
        let echoLine = near.contains { _, theirs in Double(all.intersection(theirs).count) / Double(all.count) >= 0.6 }
        let kept = sentences(seg.text).filter { sentence in
            let mine = words(sentence)
            // A short one ("Hello everyone.") goes only inside a line that is mostly their
            // words, and only when every word of it is theirs too.
            guard mine.count >= 3 else { return !(echoLine && near.contains { mine.isSubset(of: $0.1) }) }
            return !near.contains { _, theirs in
                Double(mine.intersection(theirs).count) / Double(mine.count) >= 0.6 &&
                    Double(mine.subtracting(theirs).count) < max(3, 0.4 * Double(mine.count))
            }
        }
        guard kept.contains(where: { !words($0).isEmpty }) else { return nil }
        var out = seg
        out.text = kept.joined(separator: " ")
        return out
    }

    /// "Oh wow, okay. No worries. Yes we did." into its sentences, punctuation kept.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = [], current = ""
        for ch in text {
            current.append(ch)
            if ".?!".contains(ch) {
                let s = current.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { out.append(s) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    // MARK: Cleanup, ported from old Mochi (transcribe.collapse_repeats)

    static let maxRepeats = 3
    static let maxLoopWords = 8
    static let maxWordsPerSecond = 8.0

    /// Keeps one copy of a 1 to 8 word phrase repeated more than 3 times in a row, the loop
    /// speech engines fall into on silence or garbled audio ("you can see you can see ...").
    public static func collapseRepeats(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        guard words.count > maxRepeats else { return text }
        func norm(_ w: String) -> String { w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        var i = 0
        while i < words.count {
            var collapsed = false
            for n in 1...maxLoopWords where i + n * (maxRepeats + 1) <= words.count {
                let phrase = words[i..<i + n].map(norm)
                var reps = 1
                while i + (reps + 1) * n <= words.count,
                      words[(i + reps * n)..<(i + (reps + 1) * n)].map(norm) == phrase {
                    reps += 1
                }
                if reps > maxRepeats {
                    words.removeSubrange((i + n)..<(i + reps * n))
                    collapsed = true
                    break
                }
            }
            if !collapsed { i += 1 }
        }
        return words.joined(separator: " ")
    }

    /// Drops text that claims more words than anyone can say in its time span.
    public static func plausible(_ segment: Segment) -> Bool {
        let words = segment.text.split(separator: " ").count
        let span = max(segment.end - segment.start, 0.5)
        return Double(words) / span <= maxWordsPerSecond || words <= 4
    }
}
