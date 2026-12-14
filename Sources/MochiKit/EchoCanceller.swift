import Accelerate
import Foundation

/// Takes the other side's voice out of the mic when it plays on the Mac's speakers and comes back
/// in: the call track (what the call app played) is the reference. 16 kHz mono throughout.
///
/// A partitioned-block frequency-domain adaptive filter (overlap-save, 16 ms blocks, 320 ms of
/// echo path) in two copies, as in Speex: the background one always learns, the foreground one
/// makes the output and takes the background's weights only once they remove more. The bulk delay
/// between the tracks comes from cross-correlation (GCC-PHAT) every second, and the two clocks
/// drifting apart from the slope of that delay. The mic file on disk is never touched: this only
/// feeds the speech engine.
///
/// The rule above all: his words must never be lost. Leaving some echo in is the lesser harm. So
/// a block is never made louder than the mic was, the leftover-echo turn-down is gentle (6 dB at
/// most) and only where the mic is nothing but echo, and the caller decides per stretch of the call
/// whether to use the result at all.
public final class EchoCanceller {
    public static let rate = 16_000
    public static let block = 256
    static let size = 512
    static let partitions = 20
    /// Partitions kept before the measured delay, for a delay estimate a little late.
    static let lead = 2

    /// Absolute sample index (on the mic timeline) of the first mic block.
    public private(set) var origin: Int
    /// Mic blocks processed so far.
    public private(set) var blockIndex = 0
    /// Where the filter starts, in blocks of delay from the mic to the reference.
    private var base = -lead
    /// The measured delay, in samples (mic later than the call track), once it is sure.
    public private(set) var delay: Int?
    /// The smallest gain the leftover-echo turn-down may apply (1: off).
    public let floorGain: Float

    private var reference: Ring
    private var micHistory: Ring
    private var weights: [Spectrum]
    private var foreground: [Spectrum]
    private var cache: [Int: Spectrum] = [:]
    private var backSum: Float = 0, foreSum: Float = 0
    static let mu: Float = 0.5
    private var residue: Float = 0.1, gain: Float = 1, hold = 0
    private var correlation: [Float] = []
    private var candidate: (lag: Int, count: Int)?
    /// Clock drift between the two tracks (the speaker's clock against the mic's): the call
    /// track is read `warp(i)` samples earlier, so the filter sees an echo path that stays put.
    public private(set) var skew: Double = 0
    static let maxSkew = 200e-6
    private var warpBase: Double = 0, warpAnchor = 0
    private var lags: [(at: Int, lag: Double)] = []

    /// Energy of the mic and of what is left, over blocks where the other side plays.
    public private(set) var farBlocks = 0
    /// Of those, the blocks where at least 6 dB came out: echo the filter explains. Near-end speech
    /// blocks remove nothing, so this share, not the total, says whether there is echo even when
    /// he talks a lot.
    public private(set) var clearBlocks = 0
    /// Over blocks where the mic is nothing but the echo the filter predicts: the mic's energy and
    /// what the filter leaves (before any turn-down). How well the filter itself works there.
    private(set) var echoOnlyBlocks = 0
    private(set) var echoOnlyMic: Double = 0, echoOnlyLeft: Double = 0
    private(set) var micEnergy: Double = 0, leftEnergy: Double = 0
    private var recentMic: Double = 0, recentLeft: Double = 0
    /// Whether the echo is worth removing, from the last few seconds (with hysteresis).
    public private(set) var echoHeard = false

    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup
    private let bigForward: vDSP_DFT_Setup
    private let bigInverse: vDSP_DFT_Setup
    static let bigSize = 65_536

    /// `floorGain`: how far the leftover echo may be turned down (0.5 is 6 dB; 1 is off).
    public init(origin: Int = 0, floorGain: Float = 0.5) {
        self.origin = origin
        self.floorGain = floorGain
        reference = Ring(log2: 16)
        micHistory = Ring(log2: 16)
        micHistory.advance(to: origin)
        weights = Array(repeating: Spectrum(), count: Self.partitions)
        foreground = weights
        forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.size), .FORWARD)!
        inverse = vDSP_DFT_zop_CreateSetup(forward, vDSP_Length(Self.size), .INVERSE)!
        bigForward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.bigSize), .FORWARD)!
        bigInverse = vDSP_DFT_zop_CreateSetup(bigForward, vDSP_Length(Self.bigSize), .INVERSE)!
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
        vDSP_DFT_DestroySetup(bigForward)
        vDSP_DFT_DestroySetup(bigInverse)
    }

    /// Echo removed over the run so far, in dB (blocks where the other side plays).
    public var reductionDB: Double { leftEnergy > 0 ? 10 * log10(max(micEnergy, 1e-12) / leftEnergy) : 0 }

    /// The call track continues: samples from absolute index `referenceEnd` on.
    public func appendReference(_ samples: [Float]) { reference.append(samples.map { $0.isFinite ? $0 : 0 }) }
    /// The call track is silent up to absolute index `end`.
    public func silenceReference(upTo end: Int) { reference.advance(to: end) }
    public var referenceEnd: Int { reference.end }
    /// Reference samples the next block needs (absolute index, exclusive).
    public var referenceNeeded: Int {
        let end = origin + (blockIndex - base + 1) * Self.block
        return end + max(0, Int(-warp(end).rounded(.down))) + 5
    }
    /// Absolute index of the next mic sample.
    public var micPosition: Int { origin + blockIndex * Self.block }

    /// The mic jumped (a device switch, a long gap): the next block is at absolute `index`.
    /// Everything learned about the room and the clocks starts over; the call track is kept.
    public func restart(at index: Int) {
        origin = index - blockIndex * Self.block
        // Rebuilt: the jump may go backwards.
        micHistory = Ring(log2: 16)
        micHistory.advance(to: index)
        resetFilters()
        base = -Self.lead
        delay = nil
        correlation = []
        candidate = nil
        skew = 0
        warpBase = 0
        lags = []
        recentMic = 0
        recentLeft = 0
        echoHeard = false
    }

    private func resetFilters() {
        weights = Array(repeating: Spectrum(), count: Self.partitions)
        foreground = weights
        backSum = 0
        foreSum = 0
        cache = [:]
    }

    // MARK: Whole tracks

    public struct Report: Sendable {
        /// Echo removed where it was used, in dB, and the share of the call it was used for.
        public var reductionDB: Double
        public var windowsCleaned: Int
        public var windows: Int
        public var sampled: Bool
        /// For every 16 ms block of the mic: the energy the filter usually leaves of the echo it
        /// heard there (0 where the mic was kept as recorded). A line no louder than this after
        /// echo removal is residue; his voice is above it.
        public var residue: [Float] = []
        /// The stretches of the mic (sample ranges, adjacent windows merged) that were cleaned.
        public var cleaned: [Range<Int>] = []
    }

    /// Records `residue` per block (the after-call pass).
    var recordsResidue = false
    var residueTrack: [Float] = []

    /// Cleans `mic` in place, 30 s at a time, keeping the original wherever the echo removal did
    /// not clearly work (a headset stretch, his own talking, a filter gone stale after a switch).
    /// A few 60 s samples with the other side talking decide first whether there is any echo at all:
    /// a headset call costs those samples and nothing else, and its mic is left exactly as it was.
    /// `them` starts `themStart` seconds into the mic track. Returns nil when it stopped because
    /// `cancelled` said so (the mic is then partly cleaned: the caller must not use it).
    public static func clean(mic: inout [Float], them: [Float], themStart: Double,
                             cancelled: () -> Bool = { false }) -> Report? {
        // A start marker that makes no sense (not a number, days away) means no echo removal.
        guard themStart.isFinite, abs(themStart) < 86_400 else {
            return Report(reductionDB: 0, windowsCleaned: 0, windows: 0, sampled: true)
        }
        let offset = Int((themStart * Double(rate)).rounded())
        guard echoLikely(mic: mic, them: them, offset: offset, cancelled: cancelled) else {
            if cancelled() { return nil }
            return Report(reductionDB: 0, windowsCleaned: 0, windows: 0, sampled: true)
        }
        let canceller = EchoCanceller()
        canceller.recordsResidue = true
        let window = 30 * rate
        var fed = 0
        var cleanedWindows = 0, windows = 0
        var ranges: [Range<Int>] = []
        var usedMic = 0.0, usedLeft = 0.0
        var start = 0
        while start < mic.count {
            if cancelled() { return nil }
            let end = min(mic.count, start + window)
            var out = [Float]()
            out.reserveCapacity(end - start)
            let before = (canceller.micEnergy, canceller.leftEnergy, canceller.farBlocks, canceller.clearBlocks)
            let filterBefore = (canceller.echoOnlyBlocks, canceller.echoOnlyMic, canceller.echoOnlyLeft)
            var i = start
            while i < end {
                let n = min(block, end - i)
                var d = Array(mic[i..<i + n])
                if n < block { d += [Float](repeating: 0, count: block - n) }
                let need = max(canceller.referenceNeeded, i + block)
                if need > fed {
                    var chunk = [Float](repeating: 0, count: need - fed)
                    for k in 0..<chunk.count {
                        let j = fed + k - offset
                        if j >= 0 && j < them.count { chunk[k] = them[j] }
                    }
                    canceller.appendReference(chunk)
                    fed = need
                }
                out += canceller.process(d).prefix(n)
                i += n
            }
            windows += 1
            let m = canceller.micEnergy - before.0, l = canceller.leftEnergy - before.1
            let far = canceller.farBlocks - before.2, clear = canceller.clearBlocks - before.3
            // Used only where it clearly took echo out; anywhere else the mic stays as recorded.
            // And the filter itself takes 12 dB or more out where the mic is only echo: below that
            // (a speaker that distorts, a long room) its leftover reads as words, and the window
            // stays as recorded with the ordinary bleed check, like a headset window.
            let echoOnly = canceller.echoOnlyBlocks - filterBefore.0
            let filterDB = 10 * log10(max(canceller.echoOnlyMic - filterBefore.1, 1e-12) / max(canceller.echoOnlyLeft - filterBefore.2, 1e-12))
            if far >= 120, Self.echoClear(far: far, clear: clear), echoOnly >= 30, filterDB >= Self.minimumFilterDB {
                for k in 0..<out.count { mic[start + k] = out[k] }
                cleanedWindows += 1
                if let last = ranges.last, last.upperBound == start { ranges[ranges.count - 1] = last.lowerBound..<end } else { ranges.append(start..<end) }
                usedMic += m
                usedLeft += l
            } else {
                // Kept as recorded: no residue to judge there.
                let lo = start / block, hi = min(canceller.residueTrack.count, (end + block - 1) / block)
                if lo < hi { for k in lo..<hi { canceller.residueTrack[k] = 0 } }
            }
            start = end
        }
        let db = usedLeft > 0 ? 10 * log10(usedMic / usedLeft) : 0
        return Report(reductionDB: db, windowsCleaned: cleanedWindows, windows: windows, sampled: false,
                      residue: canceller.residueTrack, cleaned: ranges)
    }

    /// Up to four 60 s stretches where the other side talks most, each through a fresh canceller:
    /// echo shows as clear removal in at least one 10 s piece of one of them.
    static func echoLikely(mic: [Float], them: [Float], offset: Int, cancelled: () -> Bool = { false }) -> Bool {
        let length = 60 * rate
        guard mic.count > 0 else { return false }
        // Where the other side talks most, in 60 s steps along the mic timeline.
        var candidates: [(start: Int, energy: Double)] = []
        var s = 0
        while s + length / 2 <= mic.count {
            var e = 0.0
            var j = max(0, s - offset)
            let stop = min(them.count, s + length - offset)
            while j < stop { e += Double(them[j] * them[j]); j += 7 }
            candidates.append((s, e))
            s += length
        }
        let picks = candidates.filter { $0.energy > 0 }.sorted { $0.energy > $1.energy }.prefix(4)
        for pick in picks {
            if cancelled() { return false }
            let end = min(mic.count, pick.start + length)
            let c = EchoCanceller(origin: pick.start, floorGain: 1)
            c.silenceReference(upTo: max(0, pick.start - 4 * rate))
            var fed = c.referenceEnd
            var i = pick.start
            var mark = (0, 0)
            while i + block <= end {
                let need = c.referenceNeeded
                if need > fed {
                    var chunk = [Float](repeating: 0, count: need - fed)
                    for k in 0..<chunk.count {
                        let j = fed + k - offset
                        if j >= 0 && j < them.count { chunk[k] = them[j] }
                    }
                    c.appendReference(chunk)
                    fed = need
                }
                _ = c.process(Array(mic[i..<i + block]))
                i += block
                // After 10 s of learning the room, each 10 s on its own: the echo may be in
                // only part of the sample (a switch to a headset).
                let elapsed = i - pick.start
                if elapsed % (10 * rate) == 0 {
                    let far = c.farBlocks - mark.0, clear = c.clearBlocks - mark.1
                    if elapsed > 10 * rate, far >= 120, echoClear(far: far, clear: clear) { return true }
                    mark = (c.farBlocks, c.clearBlocks)
                }
            }
        }
        return false
    }

    /// A fifth of the blocks where the other side plays had 6 dB or more taken out. A headset call
    /// has next to none: the filter has nothing to explain.
    static let minimumFilterDB = 12.0

    static func echoClear(far: Int, clear: Int) -> Bool { far > 0 && Double(clear) / Double(far) >= 0.2 }

    // MARK: One block

    /// One block of mic (`block` samples, the next in line). The reference must reach
    /// `referenceNeeded`; what is missing counts as silence.
    public func process(_ input: [Float]) -> [Float] {
        precondition(input.count == Self.block)
        let d = input.map { $0.isFinite ? $0 : 0 }
        let n = Self.size, half = Self.block
        micHistory.append(d)
        if blockIndex > 0 && blockIndex % 62 == 0 { estimateDelay() }

        var yb = Spectrum(), yf = Spectrum()
        var power = [Float](repeating: 0, count: n)
        var farEnergy: Float = 0
        var inputs: [Spectrum] = []
        for p in 0..<Self.partitions {
            let x = spectrum(blockIndex - base - p)
            inputs.append(x)
            farEnergy += x.energy
            let w = weights[p], f = foreground[p]
            for k in 0..<n {
                yb.re[k] += w.re[k] * x.re[k] - w.im[k] * x.im[k]
                yb.im[k] += w.re[k] * x.im[k] + w.im[k] * x.re[k]
                yf.re[k] += f.re[k] * x.re[k] - f.im[k] * x.im[k]
                yf.im[k] += f.re[k] * x.im[k] + f.im[k] * x.re[k]
                power[k] += x.re[k] * x.re[k] + x.im[k] * x.im[k]
            }
        }
        let tb = dft(yb, inverse: true), tf = dft(yf, inverse: true)
        var eb = [Float](repeating: 0, count: half), e = eb, y = eb
        for i in 0..<half {
            y[i] = tf.re[half + i] / Float(n)
            eb[i] = d[i] - tb.re[half + i] / Float(n)
            e[i] = d[i] - y[i]
        }
        let micE = d.reduce(0) { $0 + $1 * $1 }
        var leftE = e.reduce(0) { $0 + $1 * $1 }
        let backE = eb.reduce(0) { $0 + $1 * $1 }
        let echoE = y.reduce(0) { $0 + $1 * $1 }
        let dy = zip(d, y).reduce(0) { $0 + $1.0 * $1.1 }

        // A bad number anywhere: start over rather than lose echo removal for the rest of the call.
        guard leftE.isFinite, backE.isFinite, echoE.isFinite else {
            resetFilters()
            if recordsResidue { residueTrack.append(0) }
            blockIndex += 1
            return d
        }
        // Never louder than the mic: a stale filter (the call moved to a headset) would add the
        // other side's words in.
        if leftE > micE + 1e-12 {
            e = d
            leftE = micE
        }

        // The other side plays when the reference under the filter is above a quiet room.
        let far = farEnergy / Float(Self.partitions * n) > 4e-6
        if far {
            farBlocks += 1
            if micE > 2.5e-6, micE >= 4 * leftE { clearBlocks += 1 }
            micEnergy += Double(micE)
            leftEnergy += Double(leftE)
            recentMic = recentMic * 0.995 + Double(micE)
            recentLeft = recentLeft * 0.995 + Double(leftE)
            let recent = recentLeft > 0 ? 10 * log10(max(recentMic, 1e-12) / recentLeft) : 0
            if farBlocks > 120 { echoHeard = echoHeard ? recent > 1 : recent > 3 }

            backSum = 0.9 * backSum + backE
            foreSum = 0.9 * foreSum + leftE
            if backSum < 0.8 * foreSum {
                foreground = weights          // the background removes more: use it
                foreSum = backSum
            } else if backSum > 4 * foreSum + 1e-6 {
                weights = foreground          // the background went wrong: start it again
                backSum = foreSum
            }
            adapt(error: eb, inputs: inputs, power: power)
            if !backSum.isFinite || !foreSum.isFinite { resetFilters() }
        }
        // How much the mic block is just the echo estimate (1: nothing else in it).
        let coherence = micE > 0 && echoE > 0 ? dy / (micE * echoE).squareRoot() : 0
        // Past the first 5 s, which are for learning the room.
        if far, coherence > 0.8, micE > 2.5e-6, blockIndex >= 5 * Self.rate / Self.block {
            echoOnlyBlocks += 1
            echoOnlyMic += Double(micE)
            echoOnlyLeft += Double(leftE)
        }
        suppressResidual(&e, left: leftE, echo: echoE, coherence: coherence)
        // Residue as it reaches the transcript: after the turn-down, like the line it is compared with.
        if recordsResidue { residueTrack.append(far ? residueRatio * echoE * gain * gain : 0) }
        blockIndex += 1
        cache = cache.filter { $0.key > blockIndex - base - Self.partitions - 2 }
        return e
    }

    /// What the filter cannot reach (the room's tail, a speaker that distorts) is still heard
    /// faintly and the speech engine can turn it into words. Only where the mic block is nothing
    /// but the echo (coherent with the estimate, no more left than the filter's usual residue) is
    /// it turned down, by `floorGain` at most; anything more passes whole, and stays whole 100 ms.
    /// What the filter usually leaves of its echo estimate (energy ratio), from blocks that are
    /// clearly echo only.
    private var residueRatio: Float { residue }

    private func suppressResidual(_ e: inout [Float], left: Float, echo: Float, coherence: Float) {
        if echo > 1e-7, left < 0.3 * echo { residue = 0.98 * residue + 0.02 * (left / echo) }
        guard floorGain < 1, echo > 1e-7 else { gain = 1; return }
        let onlyEcho = coherence > 0.9 && left <= 6 * residue * echo + 2e-5
        if !onlyEcho { gain = 1; hold = 6 } else if hold > 0 { hold -= 1 } else { gain = max(floorGain, gain * 0.8) }
        if gain < 1 { for i in e.indices { e[i] *= gain } }
    }

    /// Normalised frequency-domain LMS on the background filter, one step.
    private func adapt(error e: [Float], inputs: [Spectrum], power: [Float]) {
        let n = Self.size, half = Self.block
        var padded = Spectrum()
        for i in 0..<half { padded.re[half + i] = e[i] }
        let err = dft(padded, inverse: false)
        let meanPower = power.reduce(0, +) / Float(n)
        let delta = 1e-6 + 1e-3 * meanPower
        let step = power.map { Self.mu / ($0 + delta) }
        for p in 0..<Self.partitions {
            let x = inputs[p]
            var g = Spectrum()
            for k in 0..<n {
                // conj(X) * E
                g.re[k] = step[k] * (x.re[k] * err.re[k] + x.im[k] * err.im[k])
                g.im[k] = step[k] * (x.re[k] * err.im[k] - x.im[k] * err.re[k])
            }
            // Keep the filter causal and one block long (the overlap-save constraint).
            var t = dft(g, inverse: true)
            for i in 0..<half { t.re[i] /= Float(n); t.im[i] = 0 }
            for i in half..<n { t.re[i] = 0; t.im[i] = 0 }
            let gc = dft(t, inverse: false)
            for k in 0..<n { weights[p].re[k] += gc.re[k]; weights[p].im[k] += gc.im[k] }
        }
    }

    // MARK: Delay

    /// GCC-PHAT between the last two seconds of mic and the call track, lags -0.1 s to 0.6 s,
    /// smoothed over time. Moves the filter when three estimates in a row agree on a delay outside
    /// its comfortable range (one odd estimate, from music or a ringtone, moves nothing).
    private func estimateDelay() {
        let t = origin + blockIndex * Self.block
        let micLength = 32_000, refLength = 43_200, shift = 9_600, maxLag = 11_200
        var m = [Float](repeating: 0, count: Self.bigSize), r = m
        var me: Float = 0, re: Float = 0
        for i in 0..<micLength { let v = micHistory.get(t - 33_600 + i); m[i] = v; me += v * v }
        for i in 0..<refLength { let v = ref(t - 43_200 + i); r[i] = v; re += v * v }
        guard me / Float(micLength) > 1e-6, re / Float(refLength) > 4e-6 else { return }
        let zero = [Float](repeating: 0, count: Self.bigSize)
        let mf = bigDFT(m, zero, inverse: false), rf = bigDFT(r, zero, inverse: false)
        var cre = [Float](repeating: 0, count: Self.bigSize), cim = cre
        for k in 0..<Self.bigSize {
            // conj(M) * R, whitened
            let pr = mf.re[k] * rf.re[k] + mf.im[k] * rf.im[k]
            let pi = mf.re[k] * rf.im[k] - mf.im[k] * rf.re[k]
            let mag = (pr * pr + pi * pi).squareRoot() + 1e-9
            cre[k] = pr / mag
            cim[k] = pi / mag
        }
        let c = bigDFT(cre, cim, inverse: true).re
        guard c.allSatisfy(\.isFinite) else { return }
        if correlation.isEmpty { correlation = Array(c[0...maxLag]) } else {
            for i in 0...maxLag { correlation[i] = 0.7 * correlation[i] + 0.3 * c[i] }
        }
        var best = 0
        for i in 1...maxLag where correlation[i] > correlation[best] { best = i }
        let mean = correlation.reduce(0) { $0 + abs($1) } / Float(correlation.count)
        guard correlation[best] > 8 * mean else { candidate = nil; return }
        // Between samples: the peak of the parabola through the best lag and its neighbours.
        var fine = Double(best)
        if best > 0 && best < maxLag {
            let l = Double(correlation[best - 1]), c0 = Double(correlation[best]), r0 = Double(correlation[best + 1])
            let curve = l - 2 * c0 + r0
            if curve < 0 { fine += 0.5 * (l - r0) / curve }
        }
        let lag = shift - Int(fine.rounded())
        if let cand = candidate, abs(cand.lag - lag) <= 64 { candidate = (lag, cand.count + 1) } else { candidate = (lag, 1) }
        guard let agreed = candidate, agreed.count >= 3 else { return }
        delay = lag
        let blocks = Int((Double(lag) / Double(Self.block)).rounded(.down))
        let place = blocks - base
        if place < 1 || place > Self.partitions - 4 {
            move(to: blocks - Self.lead)
            lags.removeAll()
        } else {
            trackDrift(at: t, lag: Double(shift) - fine)
        }
    }

    /// The delay creeping by a steady amount per second is the clocks drifting apart: the slope
    /// over the last 30 s (at least 8 s of sure measurements) goes into the warp, within 200 ppm.
    private func trackDrift(at t: Int, lag: Double) {
        lags.append((t, lag))
        lags.removeAll { $0.at < t - 30 * Self.rate }
        guard lags.count >= 6, let first = lags.first, t - first.at >= 8 * Self.rate else { return }
        let mt = lags.reduce(0.0) { $0 + Double($1.at) } / Double(lags.count)
        let ml = lags.reduce(0.0) { $0 + $1.lag } / Double(lags.count)
        var cov = 0.0, vart = 0.0
        for p in lags { cov += (Double(p.at) - mt) * (p.lag - ml); vart += (Double(p.at) - mt) * (Double(p.at) - mt) }
        let slope = cov / vart
        guard slope.isFinite, abs(slope) > 2e-6 else { return }
        let next = max(-Self.maxSkew, min(Self.maxSkew, skew + slope))
        guard next != skew else { return }
        warpBase = warp(t)
        warpAnchor = t
        skew = next
        lags.removeAll()
    }

    private func warp(_ i: Int) -> Double { warpBase + skew * Double(i - warpAnchor) }

    /// The call track at mic sample `i`, drift taken out (Lanczos interpolation between samples).
    private func ref(_ i: Int) -> Float {
        let w = warp(i)
        if w == 0 { return reference.get(i) }
        let pos = Double(i) - w
        let j = Int(pos.rounded(.down))
        let f = pos - Double(j)
        if f < 1e-6 { return reference.get(j) }
        var sum: Float = 0
        for k in -3...4 {
            let x = f - Double(k)
            let px = Double.pi * x
            let weight = sin(px) / px * sin(px / 4) / (px / 4)
            sum += Float(weight) * reference.get(j + k)
        }
        return sum
    }

    /// Moves the filter to start `newBase` blocks in, keeping what it learned for the lags both cover.
    private func move(to newBase: Int) {
        let k = newBase - base
        guard k != 0 else { return }
        func shifted(_ w: [Spectrum]) -> [Spectrum] {
            var moved = Array(repeating: Spectrum(), count: Self.partitions)
            for p in 0..<Self.partitions where p + k >= 0 && p + k < Self.partitions { moved[p] = w[p + k] }
            return moved
        }
        weights = shifted(weights)
        foreground = shifted(foreground)
        base = newBase
    }

    // MARK: Spectra

    struct Spectrum {
        var re = [Float](repeating: 0, count: EchoCanceller.size)
        var im = [Float](repeating: 0, count: EchoCanceller.size)
        var energy: Float = 0
    }

    /// The reference spectrum for relative block `j`: its samples and the block before (overlap-save).
    private func spectrum(_ j: Int) -> Spectrum {
        if let hit = cache[j] { return hit }
        var s = Spectrum()
        let start = origin + (j - 1) * Self.block
        for i in 0..<Self.size { s.re[i] = ref(start + i) }
        let energy = s.re.reduce(0) { $0 + $1 * $1 }
        s = dft(s, inverse: false)
        s.energy = energy
        cache[j] = s
        return s
    }

    private func dft(_ x: Spectrum, inverse: Bool) -> Spectrum {
        var out = Spectrum()
        x.re.withUnsafeBufferPointer { ir in x.im.withUnsafeBufferPointer { ii in
            out.re.withUnsafeMutableBufferPointer { or in out.im.withUnsafeMutableBufferPointer { oi in
                vDSP_DFT_Execute(inverse ? self.inverse : forward, ir.baseAddress!, ii.baseAddress!, or.baseAddress!, oi.baseAddress!)
            } }
        } }
        return out
    }

    private func bigDFT(_ re: [Float], _ im: [Float], inverse: Bool) -> (re: [Float], im: [Float]) {
        var ore = [Float](repeating: 0, count: Self.bigSize), oim = ore
        re.withUnsafeBufferPointer { ir in im.withUnsafeBufferPointer { ii in
            ore.withUnsafeMutableBufferPointer { or in oim.withUnsafeMutableBufferPointer { oi in
                vDSP_DFT_Execute(inverse ? bigInverse : bigForward, ir.baseAddress!, ii.baseAddress!, or.baseAddress!, oi.baseAddress!)
            } }
        } }
        return (ore, oim)
    }

    /// The last 2^n samples, by absolute index; anything older, later or before 0 reads as silence.
    struct Ring {
        private var buffer: [Float]
        private let mask: Int
        private(set) var end = 0
        init(log2 n: Int) { buffer = [Float](repeating: 0, count: 1 << n); mask = (1 << n) - 1 }
        mutating func append(_ x: [Float]) { for v in x { buffer[end & mask] = v; end += 1 } }
        /// Silence up to absolute index `i`.
        mutating func advance(to i: Int) {
            guard i > end else { return }
            for k in max(end, i - buffer.count)..<i { buffer[k & mask] = 0 }
            end = i
        }
        func get(_ i: Int) -> Float { i < 0 || i >= end || i < end - buffer.count ? 0 : buffer[i & mask] }
    }
}

/// Live captions: lines the mic and the call track up as they arrive (each from its own device,
/// at its own pace) and gives back the mic with the echo removed where there is echo, else as it
/// was. Mic audio waits for the call track, at most half a second; past that the call track counts
/// as silent. Not thread safe: one caller (LiveTranscriber's own queue).
public final class EchoStream {
    public struct Chunk: Sendable {
        /// What the speech engine gets, and the mic as recorded (for the loudness checks).
        public var samples: [Float]
        public var original: [Float]
        public var time: Double
    }

    private var canceller: EchoCanceller?
    private var pending: [Float] = []
    private var pendingStart = 0
    private var early: [(start: Int, samples: [Float])] = []
    /// A jump in the mic's timeline larger than this restarts the canceller.
    static let gapTolerance = EchoCanceller.rate / 5

    public init() {}

    /// The call track, 16 kHz, `time` in seconds on the mic timeline.
    public func reference(_ samples: [Float], time: Double) {
        let start = Int((time * Double(EchoCanceller.rate)).rounded())
        guard let c = canceller else {
            early.append((start, samples))
            while early.count > 200 { early.removeFirst() }
            return
        }
        feed(c, start: start, samples: samples)
    }

    /// The mic, 16 kHz, `time` in seconds. Returns what is ready, each chunk with its time.
    public func mic(_ samples: [Float], time: Double) -> [Chunk] {
        let start = Int((time * Double(EchoCanceller.rate)).rounded())
        var out: [Chunk] = []
        if canceller == nil {
            let c = EchoCanceller(origin: start)
            canceller = c
            pendingStart = start
            for r in early { feed(c, start: r.start, samples: r.samples) }
            early = []
        }
        let end = pendingStart + pending.count
        if start > end + Self.gapTolerance || start < end - Self.gapTolerance {
            // A gap (a device switch, a Bluetooth reconnect, silence filled in the file): finish
            // what is waiting, then carry on at the real time with a canceller that starts over.
            out += drain(force: true)
            pendingStart = start
            canceller?.restart(at: start)
        } else if start > end {
            pending += [Float](repeating: 0, count: start - end)
        }
        let now = pendingStart + pending.count
        pending += start < now ? Array(samples.dropFirst(min(samples.count, now - start))) : samples
        return out + drain(force: false)
    }

    /// What is still waiting, at the end of the recording.
    public func flush() -> [Chunk] { drain(force: true) }

    private func drain(force: Bool) -> [Chunk] {
        guard let c = canceller else { return [] }
        let block = EchoCanceller.block, rate = Double(EchoCanceller.rate)
        var out: [Chunk] = []
        while pending.count >= block || (force && !pending.isEmpty) {
            let ready = c.referenceEnd >= c.referenceNeeded
            // The call track is late or absent: do not hold the captions back for it.
            let waitedTooLong = pending.count > EchoCanceller.rate / 2
            guard ready || waitedTooLong || force else { break }
            if !ready { c.silenceReference(upTo: c.referenceNeeded) }
            let n = min(block, pending.count)
            var d = Array(pending.prefix(n))
            if n < block { d += [Float](repeating: 0, count: block - n) }
            let cleaned = c.process(d)
            let original = Array(d.prefix(n))
            out.append(Chunk(samples: c.echoHeard ? Array(cleaned.prefix(n)) : original, original: original,
                             time: Double(pendingStart) / rate))
            pending.removeFirst(n)
            pendingStart += n
        }
        return out
    }

    private func feed(_ c: EchoCanceller, start: Int, samples: [Float]) {
        if start > c.referenceEnd { c.silenceReference(upTo: start) }
        let skip = max(0, c.referenceEnd - start)
        if skip < samples.count { c.appendReference(Array(samples.dropFirst(skip))) }
    }
}

/// 48 kHz to 16 kHz for the live captions: a 64-tap windowed-sinc low-pass (6.5 kHz) before keeping
/// every third sample, so nothing above 8 kHz folds down into the speech band.
public struct Decimator {
    static let taps: [Float] = {
        let n = 64, cutoff = 6_500.0 / 48_000.0
        var h = (0..<n).map { i -> Float in
            let x = Double(i) - Double(n - 1) / 2
            let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
            let window = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(n - 1)) + 0.08 * cos(4 * .pi * Double(i) / Double(n - 1))
            return Float(sinc * window)
        }
        let sum = h.reduce(0, +)
        for i in h.indices { h[i] /= sum }
        return h
    }()
    /// Seconds from an input sample to the output sample centred on it.
    public static let delay = Double(taps.count - 1) / 2 / 48_000

    private var history: [Float] = []
    /// Time of `history[0]`, seconds.
    private var historyTime = 0.0

    public init() {}

    /// 48 kHz samples starting at `time`. Returns 16 kHz samples and the time of the first.
    /// A jump in time starts afresh.
    public mutating func process(_ x: [Float], time: Double) -> (samples: [Float], time: Double) {
        let expected = historyTime + Double(history.count) / 48_000
        if history.isEmpty || abs(time - expected) > 0.05 { history = []; historyTime = time }
        history += x
        let n = Self.taps.count
        guard history.count >= n else { return ([], historyTime + Self.delay) }
        let count = (history.count - n) / 3 + 1
        var out = [Float](repeating: 0, count: count)
        vDSP_desamp(history, 3, Self.taps, &out, vDSP_Length(count), vDSP_Length(n))
        let first = historyTime + Self.delay
        history.removeFirst(count * 3)
        historyTime += Double(count * 3) / 48_000
        return (out, first)
    }
}
