import CoreGraphics
import Foundation
import Vision

/// Reads one picture of a call app's window, in memory: the names on the tiles (Apple's text
/// recognition, on this Mac) and which one is the active speaker. The picture is not kept.
public enum CallWindowReader {
    /// Which call app's look to expect. Each has its own small rule for the active speaker.
    public enum Layout: String, Sendable, CaseIterable { case meet, zoom, teams }

    /// The active speaker's highlight: a border or ring in one of these colours (sRGB, 0-255).
    public struct Rule: Sendable {
        public var colors: [(r: Int, g: Int, b: Int)]
        /// How far each channel may be from a colour and still count.
        public var tolerance: Int
    }

    public static func rule(_ layout: Layout) -> Rule {
        switch layout {
        // Meet: a blue outline around the tile of whoever talks (light blue on the dark theme).
        case .meet: Rule(colors: [(138, 180, 248), (26, 115, 232), (66, 133, 244)], tolerance: 40)
        // Zoom: a green border (older versions: yellow).
        case .zoom: Rule(colors: [(35, 217, 89), (0, 200, 83), (255, 214, 10)], tolerance: 40)
        // Teams: a purple border around the video, or a ring around the avatar.
        case .teams: Rule(colors: [(127, 133, 245), (91, 95, 199), (98, 100, 167)], tolerance: 36)
        }
    }

    /// The layout for a window, from the app and the window's title. For a browser, only a window
    /// whose title says it is a call; nil for anything else (no frame is read then).
    /// Only a meeting's own window: not Zoom's home window or its screen-share frame, not Teams'
    /// chat or calendar, not a mail about a Meet.
    /// Allow-lists of meeting-window titles: when unsure, nothing is read.
    public static func layout(bundleID: String, title: String) -> Layout? {
        let t = title.lowercased().trimmingCharacters(in: .whitespaces)
        if bundleID.hasPrefix("us.zoom") {
            return t.hasPrefix("zoom meeting") || t.hasPrefix("zoom webinar") ? .zoom : nil
        }
        if bundleID.hasPrefix("com.microsoft.teams") { return teamsMeeting(t) ? .teams : nil }
        // Browsers: the call's own tab only.
        if meetCall(t) { return .meet }
        if t.contains("| microsoft teams"), teamsMeeting(t) { return .teams }
        if t.contains("app.zoom.us/wc") || t.hasPrefix("zoom meeting") { return .zoom }
        return nil
    }

    /// A Meet call's tab: Meet's own title with the meeting code ("Meet - abc-defg-hij").
    static func meetCall(_ t: String) -> Bool {
        (t.hasPrefix("meet - ") || t.hasPrefix("meet – ")) && t.firstMatch(of: try! Regex("[a-z]{3}-[a-z]{4}-[a-z]{3}")) != nil
    }

    /// A Teams meeting or call window ("Meeting with Lena | Microsoft Teams", "Call with Marco"),
    /// never Chat, Activity, Copilot, Planner or a channel.
    static func teamsMeeting(_ t: String) -> Bool {
        t.hasPrefix("meeting") || t.contains("meeting with") || t.hasPrefix("call with") || t.hasPrefix("meeting compact view")
    }

    public struct Reading: Sendable, Equatable {
        public var names: [String]
        public var active: String?
    }

    struct Label { var name: String; var box: CGRect }   // box: 0...1, origin top-left

    /// The names in the picture and the active speaker, when it is clear.
    public static func read(_ image: CGImage, layout: Layout) -> Reading {
        let labels = recognise(image)
        let names = Array(Set(labels.map(\.name))).sorted()
        // No highlight, no active speaker: a pinned or spotlit tile is not who is talking.
        let ring = highlight(in: image, rule: rule(layout), smallRing: layout == .teams)
        return Reading(names: names, active: ring.flatMap { label(near: $0, in: labels, below: layout == .teams) })
    }

    /// Text recognition: lines that read as a person's name, with where they are.
    static func recognise(_ image: CGImage) -> [Label] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // names are not dictionary words
        request.minimumTextHeight = 0.012
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string, let name = WindowNames.clean(text) else { return nil }
            let b = obs.boundingBox   // origin bottom-left
            return Label(name: name, box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height))
        }
    }

    /// The highlight: the largest connected patch in the app's colour that is shaped like a
    /// border or ring (thin around a large area), not a filled button. Box in 0...1, top-left origin.
    /// `smallRing`: Teams' avatar ring counts; elsewhere only a tile-sized border does (a blue
    /// card or field in a shared screen is not a speaker's tile).
    static func highlight(in image: CGImage, rule: Rule, smallRing: Bool = false) -> CGRect? {
        // Scan at about 480 px wide: borders stay a few pixels thick, and it is cheap.
        let scale = min(1, 480 / Double(image.width))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var hit = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(pixels[i * 4]), g = Int(pixels[i * 4 + 1]), b = Int(pixels[i * 4 + 2])
            hit[i] = rule.colors.contains { abs($0.r - r) <= rule.tolerance && abs($0.g - g) <= rule.tolerance && abs($0.b - b) <= rule.tolerance }
        }
        // Connected patches (4-neighbour), largest border-shaped one wins.
        var seen = [Bool](repeating: false, count: w * h)
        var best: (count: Int, box: (x0: Int, y0: Int, x1: Int, y1: Int))?
        for start in 0..<(w * h) where hit[start] && !seen[start] {
            var stack = [start], count = 0
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            seen[start] = true
            while let p = stack.popLast() {
                count += 1
                let x = p % w, y = p / w
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for q in [p - 1, p + 1, p - w, p + w] where q >= 0 && q < w * h && hit[q] && !seen[q] {
                    if (q == p - 1 && x == 0) || (q == p + 1 && x == w - 1) { continue }
                    seen[q] = true
                    stack.append(q)
                }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            // A border: big enough to frame a face, covering at least half its outline, and
            // mostly hollow (a filled blue button is not a speaker's tile).
            guard bw >= 24, bh >= 24, count >= (bw + bh), count <= bw * bh / 3 else { continue }
            if !smallRing && (Double(bw) < 0.12 * Double(w) || Double(bh) < 0.12 * Double(h)) { continue }
            if best == nil || count > best!.count { best = (count, (x0, y0, x1, y1)) }
        }
        guard let b = best?.box else { return nil }
        // The bitmap's first row is the top of the picture.
        return CGRect(x: Double(b.x0) / Double(w), y: Double(b.y0) / Double(h),
                      width: Double(b.x1 - b.x0 + 1) / Double(w), height: Double(b.y1 - b.y0 + 1) / Double(h))
    }

    /// The name inside the highlighted tile (the lowest one there: tiles put the name at the
    /// bottom), else the one just below it (Teams puts it under the avatar ring).
    /// `below`: Teams only. In Meet a highlighted tile with no name in it is his own ("You"):
    /// nobody, rather than the tile under it.
    static func label(near box: CGRect, in labels: [Label], below: Bool) -> String? {
        let inside = labels.filter { box.insetBy(dx: -0.01, dy: -0.01).contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
        if let lowest = inside.max(by: { $0.box.midY < $1.box.midY }) { return lowest.name }
        guard below else { return nil }
        // Teams' ring is small, the name sits at the bottom left of the same tile: the nearest
        // name not far below the ring.
        let below = labels.filter {
            $0.box.minY >= box.maxY - 0.01 && $0.box.minY - box.maxY <= max(0.08, box.height * 0.6)
                && abs($0.box.midX - box.midX) <= max(box.width * 0.75, 0.25)
        }
        func distance(_ l: Label) -> Double { hypot(l.box.midX - box.midX, l.box.minY - box.maxY) }
        return below.min(by: { distance($0) < distance($1) })?.name
    }

}
