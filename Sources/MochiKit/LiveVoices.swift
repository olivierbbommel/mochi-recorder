import Foundation

/// Tells the other side's voices apart during a call, one live caption at a time: each caption's
/// voiceprint joins the closest voice heard so far in this call, or starts a new one. Voices that
/// sound like someone Mochi knows get that name. A first guess only: the after-call pass over the
/// whole track replaces these labels.
public struct LiveVoices: Sendable {
    /// Cosine distance at or under which a long caption is the same voice as one already heard.
    /// Calibrated on call 2026-12-09_155920 (two voices): captions over 4 s of one voice sit
    /// 0.15 to 0.48 from each other, of two voices 0.90 to 1.07.
    public static let joinDistance: Float = 0.6
    /// Shorter captions say too little about a voice to start a new one, move its average or name
    /// it (under 1.5 s two voices are as far apart as one): they only join the closest voice.
    public static let minSeconds = 4.0

    private struct Heard: Sendable {
        var id: String
        var sum: [Float]
        var seconds: Double
        var centroid: [Float] { Voices.normalized(sum) }
    }

    private var heard: [Heard] = []
    private let known: [Voice]

    /// `known`: the people Mochi remembers (voices.json). "Me" is left out: this is the other side.
    public init(known: [Voice]) {
        self.known = known.filter { !Voices.isMe($0.name) }
    }

    /// How many voices this call has so far.
    public var count: Int { heard.count }

    /// The voice ("s2") a caption of `seconds` with this voiceprint belongs to. Nil only for a short
    /// caption before any voice was heard.
    public mutating func assign(_ print: [Float], seconds: Double) -> String? {
        let p = Voices.normalized(print)
        let nearest = heard.indices.map { ($0, Voices.distance(p, heard[$0].centroid)) }.min { $0.1 < $1.1 }
        let long = seconds >= Self.minSeconds
        if let (i, d) = nearest, d <= Self.joinDistance || !long {
            if long {
                for k in heard[i].sum.indices { heard[i].sum[k] += p[k] * Float(seconds) }
                heard[i].seconds += seconds
            }
            return heard[i].id
        }
        guard long else { return nil }
        let id = "s\(heard.count + 1)"
        heard.append(Heard(id: id, sum: p.map { $0 * Float(seconds) }, seconds: seconds))
        return id
    }

    /// The names of the voices that are surely someone Mochi knows ("s2": "Kay Fischer"). One person
    /// is never given to two voices.
    public func names() -> [String: String] {
        let speakers = heard.map { CallSpeaker(id: $0.id, seconds: $0.seconds, voiceprint: $0.centroid) }
        var out: [String: String] = [:]
        for (id, match) in Voices.recognise(speakers, among: known) {
            if case .sure(let voiceID) = match, let name = known.first(where: { $0.id == voiceID })?.name { out[id] = name }
        }
        return out
    }
}
