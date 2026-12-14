import FluidAudio
import Foundation
import MochiKit

/// Voiceprints for live captions: the same WeSpeaker vectors as the after-call pass
/// (`OfflineDiarizerManager.embedSpans`), so a live voice can be matched to the people Mochi knows.
/// Its own manager, so it never shares models with `SpeakerFinder` running at the same time.
public actor LiveVoiceTagger {
    private var manager: OfflineDiarizerManager?

    public init() {}

    private func loaded() async throws -> OfflineDiarizerManager {
        if let manager { return manager }
        var config = OfflineDiarizerConfig.default
        config.segmentation.batchSize = 1
        let m = OfflineDiarizerManager(config: config)
        try await m.prepareModels()
        manager = m
        return m
    }

    /// Loads the models ahead of the first line.
    public func prepare() async { _ = try? await loaded() }

    /// One normalised voiceprint of 16 kHz mono `samples` (a whole live utterance).
    public func print(of samples: [Float]) async throws -> [Float] {
        let m = try await loaded()
        let seconds = Double(samples.count) / 16_000
        let out = try await m.embedSpans(audioSource: ArrayAudioSampleSource(samples: samples), spans: [0..<seconds])
        guard let v = out.first, !v.isEmpty, !v.contains(where: { !$0.isFinite }) else { throw CancellationError() }
        return Voices.normalized(v)
    }

    /// Calibration: voiceprints of spans (seconds) of one 16 kHz track.
    public static func embed(samples: [Float], spans: [Range<Double>]) async throws -> [[Float]] {
        let tagger = LiveVoiceTagger()
        let m = try await tagger.loaded()
        let out = try await m.embedSpans(audioSource: ArrayAudioSampleSource(samples: samples), spans: spans)
        return out.map(Voices.normalized)
    }
}
