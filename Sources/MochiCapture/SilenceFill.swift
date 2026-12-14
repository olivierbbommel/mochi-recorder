import AVFoundation

/// Turns a gap in seconds into frames of silence without ever trapping, and writes it in small
/// pieces. Every number here comes from clocks (wall time, host time) that can jump by days across
/// sleep or a recorder that outlived its call, so the gap may be negative, NaN, infinite or huge:
/// `AVAudioFrameCount(...)` on such a Double crashes the app inside the audio callback (16 Nov 2026).
enum SilenceFill {
    /// The longest gap written as silence. A real pause mid-call (a headset switching profile, a
    /// tap rebuilt) is well under a second; anything past this is a broken clock, not a call.
    static let maxSeconds = 600.0
    /// Written in pieces of this many frames, so a long gap never allocates one huge buffer.
    static let chunk: AVAudioFrameCount = 48_000

    /// Whether `seconds` is longer than what gets written.
    static func capped(_ seconds: Double) -> Bool { !(seconds <= maxSeconds) }

    /// `value` (frames, as a Double) as a frame count, plus `extra`, or nil when it is not a sane
    /// number. Never traps.
    static func frames(_ value: Double, extra: AVAudioFrameCount = 0) -> AVAudioFrameCount? {
        guard value.isFinite, value >= 0 else { return nil }
        let limit = Double(AVAudioFrameCount.max - extra) - 1
        guard value < limit else { return nil }
        return AVAudioFrameCount(value.rounded(.up)) + extra
    }

    /// Frames of silence for `seconds` at `rate`, clamped to `maxSeconds`; 0 for anything not sane.
    static func frameCount(seconds: Double, rate: Double) -> AVAudioFramePosition {
        guard seconds.isFinite, seconds > 0, rate.isFinite, rate > 0 else { return 0 }
        let clamped = min(seconds, maxSeconds) * rate
        guard clamped.isFinite, clamped >= 1 else { return 0 }
        return AVAudioFramePosition(clamped)
    }

    /// Writes the silence for `seconds` to `file` and returns how many frames it wrote.
    static func write(seconds: Double, rate: Double, format: AVAudioFormat, to file: AVAudioFile) -> AVAudioFramePosition {
        var left = frameCount(seconds: seconds, rate: rate)
        guard left > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return 0 }
        var written: AVAudioFramePosition = 0
        while left > 0 {
            let n = AVAudioFrameCount(min(left, AVAudioFramePosition(chunk)))
            buffer.frameLength = n   // zero-filled, never written to
            do { try file.write(from: buffer) } catch { break }
            written += AVAudioFramePosition(n)
            left -= AVAudioFramePosition(n)
        }
        return written
    }
}

/// A rate for a log line, without trapping on NaN or infinity.
func hz(_ rate: Double) -> String { rate.isFinite ? String(Int(rate.rounded())) : "?" }
