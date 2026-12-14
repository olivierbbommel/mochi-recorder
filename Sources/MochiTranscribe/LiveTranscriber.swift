import Foundation
import MochiKit


/// Live captions: cuts per-speaker audio (48 kHz in, 16 kHz inside) into utterances on silence and
/// transcribes them serially. With `removeEcho`, the other side's voice coming back from the
/// speakers is taken out of the mic first (EchoStream), once the call track has started. All of it
/// runs on its own serial queue: `append`, called on the audio IO queues, only hands samples over.
public final class LiveTranscriber: @unchecked Sendable {
    private struct Job { let samples: [Float]; let speaker: Speaker; let start: Double }

    private final class Track {
        var decimator = Decimator()      // 48 kHz in, 16 kHz out
        var frames: [Float] = []         // 16 kHz samples not yet forming a full frame
        var originals: [Float] = []      // the same samples as recorded (before echo removal)
        var framesTime = 0.0             // time of frames[0]
        var utterance: [Float] = []      // 16 kHz
        var utteranceStart = 0.0
        var inUtterance = false
        var voiced = 0.0                 // voiced seconds in the current utterance
        var peak = 0.0                   // loudest 20 ms frame (RMS) of the mic as recorded
        var silentRun = 0.0
        var floor = 0.002
        var preroll: [[Float]] = []      // recent silent frames (16 kHz)
    }

    private static let frame = 320                 // 20 ms at 16 kHz
    private static let frameSeconds = 0.02
    private static let silenceCut = 0.6
    private static let maxUtterance = 12.0
    private static let minVoiced = 0.3
    private static let prerollFrames = 8

    private let queue = DispatchQueue(label: "mochi.live-captions", qos: .userInitiated)
    private var tracks: [Speaker: Track] = [:]
    private let continuation: AsyncStream<Job>.Continuation
    private let worker: Task<Void, Never>
    private let removeEcho: Bool
    /// Made when the call track's first samples arrive: a mic-only or in-person recording never
    /// waits for it or pays for it.
    private var echo: EchoStream?

    /// `knownVoices`: when given, the other side's captions are told apart by voice (`LiveVoices`)
    /// and carry a speaker ID, and a name once a voice is surely someone Mochi knows. `onNames`
    /// gets every voice's name whenever one changes, so earlier lines can be relabelled.
    public init(knownVoices: [Voice]? = nil, removeEcho: Bool = false,
                onNames: (@Sendable ([String: String]) -> Void)? = nil,
                onSegment: @escaping @Sendable (Segment) -> Void) {
        // Live lines are a preview (the after-call pass is the record): when the speech engine
        // falls far behind, the oldest waiting utterances give way.
        let (stream, cont) = AsyncStream<Job>.makeStream(bufferingPolicy: .bufferingNewest(40))
        continuation = cont
        self.removeEcho = removeEcho
        let tagger = knownVoices == nil ? nil : LiveVoiceTagger()
        worker = Task.detached(priority: .utility) {
            var voices = LiveVoices(known: knownVoices ?? [])
            var names: [String: String] = [:]
            if let tagger { await tagger.prepare() }
            for await job in stream {
                do {
                    var segs = try await Transcriber.shared.transcribe(samples: job.samples, speaker: job.speaker, offset: job.start)
                    if job.speaker == .them, !segs.isEmpty, let tagger,
                       let print = try? await tagger.print(of: job.samples),
                       let id = voices.assign(print, seconds: Double(job.samples.count) / 16_000) {
                        let now = voices.names()
                        if now != names { names = now; onNames?(now) }
                        segs = segs.map { var s = $0; s.speakerID = id; s.name = now[id]; return s }
                    }
                    for s in segs { onSegment(s) }
                } catch {
                    // A failed utterance is skipped; the final pass over the files is the source of truth.
                }
            }
        }
    }

    /// `time`: seconds since recording start of the first sample in `samples`. Never blocks.
    public func append(_ samples: [Float], speaker: MochiKit.Speaker, time: Double) {
        backlogLock.withLock { backlog += samples.count }
        queue.async {
            self.backlogLock.withLock { self.backlog -= samples.count }
            self.take(samples, speaker: speaker, time: time)
        }
    }

    /// 48 kHz samples handed over and not yet taken. Past 3 s behind, the mic skips echo
    /// removal (it goes through as recorded) until the queue has caught up.
    private let backlogLock = NSLock()
    private var backlog = 0
    private var behind: Bool { backlogLock.withLock { backlog > 3 * 48_000 } }

    /// On `queue`.
    private func take(_ samples: [Float], speaker: Speaker, time: Double) {
        let t = tracks[speaker] ?? { let n = Track(); tracks[speaker] = n; return n }()
        let (down, downTime) = t.decimator.process(samples, time: time)
        guard !down.isEmpty else { return }
        if speaker == .them, removeEcho, echo == nil { echo = EchoStream() }
        if let echo {
            if speaker == .them { echo.reference(down, time: downTime) } else if behind {
                feed(down, original: down, track: t, speaker: speaker, time: downTime)
                return
            } else {
                for chunk in echo.mic(down, time: downTime) {
                    feed(chunk.samples, original: chunk.original, track: t, speaker: speaker, time: chunk.time)
                }
                return
            }
        }
        feed(down, original: down, track: t, speaker: speaker, time: downTime)
    }

    /// 16 kHz audio into 20 ms frames for the voice detector. `original`: the same samples as
    /// recorded, for the loudness check (echo removal must never make his words "too quiet").
    private func feed(_ samples: [Float], original: [Float], track t: Track, speaker: Speaker, time: Double) {
        if t.frames.isEmpty || abs(time - (t.framesTime + Double(t.frames.count) / 16_000)) > 0.05 {
            t.frames = []
            t.originals = []
            t.framesTime = time
        }
        t.frames.append(contentsOf: samples)
        t.originals.append(contentsOf: original)
        var offset = 0
        while t.frames.count - offset >= Self.frame {
            process(Array(t.frames[offset..<offset + Self.frame]), original: Array(t.originals[offset..<offset + Self.frame]),
                    track: t, speaker: speaker, time: t.framesTime + Double(offset) / 16_000)
            offset += Self.frame
        }
        if offset > 0 {
            t.frames.removeFirst(offset)
            t.originals.removeFirst(offset)
            t.framesTime += Double(offset) / 16_000
        }
    }

    /// Flushes pending audio and waits until every queued utterance is transcribed.
    public func finish() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.flushAll()
                done.resume()
            }
        }
        continuation.finish()
        await worker.value
    }

    /// On `queue`.
    private func flushAll() {
        if let echo, let t = tracks[.me] {
            for chunk in echo.flush() { feed(chunk.samples, original: chunk.original, track: t, speaker: .me, time: chunk.time) }
        }
        for (speaker, t) in tracks { cut(t, speaker: speaker, trimSilence: true) }
    }

    // MARK: VAD (on `queue`)

    private func process(_ frame16: [Float], original: [Float], track t: Track, speaker: Speaker, time: Double) {
        func rmsOf(_ x: [Float]) -> Double { Double((x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot()) }
        let rms = rmsOf(frame16)
        // Min-tracking noise floor: drops fast, rises slowly.
        if rms < t.floor { t.floor = max(rms, 1e-4) } else { t.floor += (rms - t.floor) * 0.002 }
        let voiced = rms > max(t.floor * 3, 0.0008)

        if !t.inUtterance {
            if voiced {
                t.inUtterance = true
                t.utterance = t.preroll.flatMap { $0 }
                t.utteranceStart = max(0, time - Double(t.preroll.count) * Self.frameSeconds)
                t.preroll.removeAll()
                t.voiced = 0
                t.peak = 0
                t.silentRun = 0
            } else {
                t.preroll.append(frame16)
                if t.preroll.count > Self.prerollFrames { t.preroll.removeFirst() }
                return
            }
        }
        t.utterance.append(contentsOf: frame16)
        t.peak = max(t.peak, rmsOf(original))
        if voiced { t.voiced += Self.frameSeconds; t.silentRun = 0 } else { t.silentRun += Self.frameSeconds }
        let length = Double(t.utterance.count) / 16_000
        if t.silentRun >= Self.silenceCut { cut(t, speaker: speaker, trimSilence: true) }
        else if length >= Self.maxUtterance { cut(t, speaker: speaker, trimSilence: false) }
    }

    private func cut(_ t: Track, speaker: Speaker, trimSilence: Bool) {
        defer {
            t.utterance = []
            t.inUtterance = false
            t.voiced = 0
            t.peak = 0
            t.silentRun = 0
        }
        guard t.inUtterance, t.voiced >= Self.minVoiced else { return }
        // A quiet mic hearing the room (breath, rustle) is not the owner speaking.
        if speaker == .me, t.peak < Double(TranscriptText.quietMic) { return }
        var samples = t.utterance
        if trimSilence {
            let keep = Int(max(0, t.silentRun - 0.15) * 16_000)
            samples.removeLast(min(keep, samples.count))
        }
        continuation.yield(Job(samples: samples, speaker: speaker, start: t.utteranceStart))
    }
}
