import Foundation
import MochiKit
import MochiTranscribe

/// Live captions during a recording: the capture's samples go to the local engine, finished
/// lines come back on `onSegment`.
final class LiveCaptions: @unchecked Sendable {
    var onSegment: ((Segment) -> Void)?
    /// The other side's voices that are surely known people, whenever that changes ("s2": "Kay").
    var onNames: (([String: String]) -> Void)?
    private var transcriber: LiveTranscriber!

    /// `knownVoices`: the people Mochi remembers, to tell the other side apart live.
    /// `removeEcho`: take the other side out of the mic when it comes back from the speakers.
    init(knownVoices: [Voice], removeEcho: Bool) {
        transcriber = LiveTranscriber(knownVoices: knownVoices, removeEcho: removeEcho,
                                      onNames: { [weak self] names in self?.onNames?(names) },
                                      onSegment: { [weak self] segment in self?.onSegment?(segment) })
    }

    /// Called on audio IO queues; never blocks.
    func append(_ samples: [Float], speaker: Speaker, time: Double) {
        transcriber.append(samples, speaker: speaker, time: time)
    }

    func finish() async {
        await transcriber.finish()
    }
}
