import AppKit
import CoreText
import XCTest
@testable import MochiKit

/// Names from the call window, on pictures drawn here: look-alike Meet, Zoom and Teams windows
/// with made-up people, gallery and speaker view, light and dark. No real call is used.
final class CallWindowTests: XCTestCase {
    static let people = ["Lena Fischer", "Marco Ruiz", "Priya Nair", "Tomas Berg"]

    struct Look {
        var background: CGColor, tile: CGColor, text: CGColor, highlight: CGColor
    }

    static func look(_ layout: CallWindowReader.Layout, dark: Bool) -> Look {
        func c(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
            CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
        let bg = dark ? c(32, 33, 36) : c(245, 245, 245), tile = dark ? c(60, 64, 67) : c(214, 214, 218)
        let text = dark ? c(255, 255, 255) : c(36, 36, 36)
        switch layout {
        case .meet: return Look(background: bg, tile: tile, text: text, highlight: dark ? c(138, 180, 248) : c(26, 115, 232))
        case .zoom: return Look(background: dark ? c(26, 26, 26) : c(240, 240, 240), tile: tile, text: text, highlight: c(35, 217, 89))
        case .teams: return Look(background: dark ? c(31, 31, 31) : c(245, 245, 245), tile: tile, text: text,
                                 highlight: dark ? c(127, 133, 245) : c(91, 95, 199))
        }
    }

    /// A 1280x720 call window. `active`: index of the highlighted tile (nil: none). `speaker`:
    /// one big tile (people[0]) and a strip of small ones on the right. `avatarRing`: Teams'
    /// ring around a round avatar instead of a border around the tile.
    static func window(_ layout: CallWindowReader.Layout, dark: Bool, active: Int?, speaker: Bool = false,
                       avatarRing: Bool = false, own: String = "You", ownTile: Bool = false,
                       blueCard: Bool = false) -> CGImage {
        let w = 1280, h = 720
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let l = look(layout, dark: dark)
        ctx.setFillColor(l.background)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CoreGraphics' origin is bottom left: tiles laid out top-down by flipping y.
        func rect(_ x: Int, _ yTop: Int, _ rw: Int, _ rh: Int) -> CGRect { CGRect(x: x, y: h - yTop - rh, width: rw, height: rh) }
        func text(_ s: String, at x: Int, _ yTop: Int, size: CGFloat) {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: l.text])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: CGFloat(x), y: CGFloat(h - yTop))
            CTLineDraw(line, ctx)
        }
        var tiles: [(CGRect, String)] = []
        var names = people + [own]
        if ownTile { names[3] = own }   // his own tile in the grid
        if speaker {
            tiles.append((rect(16, 16, 960, 620), names[0]))
            for (i, n) in names.dropFirst().prefix(4).enumerated() { tiles.append((rect(992, 16 + i * 155, 272, 145), n)) }
        } else {
            for (i, n) in names.prefix(4).enumerated() {
                tiles.append((rect(16 + (i % 2) * 632, 16 + (i / 2) * 318, 616, 306), n))
            }
        }
        for (i, (r, name)) in tiles.enumerated() {
            ctx.setFillColor(l.tile)
            ctx.fill(r)
            if avatarRing {
                let d: CGFloat = min(r.width, r.height) * 0.45
                let circle = CGRect(x: r.midX - d / 2, y: r.midY - d / 2 + 10, width: d, height: d)
                ctx.setFillColor(l.background)
                ctx.fillEllipse(in: circle)
                if i == active {
                    ctx.setStrokeColor(l.highlight)
                    ctx.setLineWidth(5)
                    ctx.strokeEllipse(in: circle.insetBy(dx: -6, dy: -6))
                }
            } else if i == active {
                ctx.setStrokeColor(l.highlight)
                ctx.setLineWidth(5)
                ctx.stroke(r.insetBy(dx: 2.5, dy: 2.5))
            }
            // The name at the bottom left of the tile, as all three apps show it.
            text(name, at: Int(r.minX) + 14, h - Int(r.minY) - 14, size: speaker && i > 0 ? 15 : 18)
        }
        if blueCard {
            // A shared screen's outlined card in the app's colour, with a title in it.
            ctx.setStrokeColor(l.highlight)
            ctx.setLineWidth(3)
            ctx.stroke(rect(200, 120, 110, 60))
            text("Next Steps", at: 210, 160, size: 15)
        }
        // The toolbar: buttons and a clock that are not names.
        text("10:42", at: 24, 700, size: 15)
        text("Mute", at: 560, 700, size: 15)
        text("Leave call", at: 660, 700, size: 15)
        return ctx.makeImage()!
    }

    func testGalleryWithHighlightEveryAppAndLook() {
        for layout in CallWindowReader.Layout.allCases {
            for dark in [true, false] {
                for active in 0..<3 {
                    let reading = CallWindowReader.read(Self.window(layout, dark: dark, active: active), layout: layout)
                    XCTAssertEqual(reading.active, Self.people[active], "\(layout) dark \(dark) tile \(active)")
                    XCTAssertTrue(Set(Self.people).isSubset(of: Set(reading.names)), "\(layout) dark \(dark): \(reading.names)")
                    XCTAssertFalse(reading.names.contains { ["You", "Mute", "Leave call"].contains($0) }, "\(reading.names)")
                }
            }
        }
    }

    func testNobodyHighlightedMeansNobody() {
        for layout in CallWindowReader.Layout.allCases {
            XCTAssertNil(CallWindowReader.read(Self.window(layout, dark: true, active: nil), layout: layout).active, "\(layout)")
        }
    }

    func testAPinnedBigTileIsNotTheSpeaker() {
        // Speaker view or a pinned tile with no highlight: nobody, so a pinned person never
        // collects every voice's votes. The names are still read.
        for layout in CallWindowReader.Layout.allCases {
            for dark in [true, false] {
                let reading = CallWindowReader.read(Self.window(layout, dark: dark, active: nil, speaker: true), layout: layout)
                XCTAssertNil(reading.active, "\(layout) dark \(dark)")
                XCTAssertTrue(reading.names.contains("Lena Fischer"))
            }
        }
    }

    func testSpeakerViewWithHighlight() {
        for layout in CallWindowReader.Layout.allCases {
            let reading = CallWindowReader.read(Self.window(layout, dark: true, active: 0, speaker: true), layout: layout)
            XCTAssertEqual(reading.active, "Lena Fischer", "\(layout)")
        }
    }

    func testTeamsAvatarRing() {
        for dark in [true, false] {
            let reading = CallWindowReader.read(Self.window(.teams, dark: dark, active: 1, avatarRing: true), layout: .teams)
            XCTAssertEqual(reading.active, "Marco Ruiz", "dark \(dark)")
        }
    }

    func testAnotherAppsColourIsNotAHighlight() {
        // A Zoom-green border read with Meet's rule: no active speaker rather than a guess.
        let reading = CallWindowReader.read(Self.window(.zoom, dark: true, active: 0), layout: .meet)
        XCTAssertNil(reading.active)
    }

    func testReadingCost() {
        let image = Self.window(.meet, dark: true, active: 1)
        _ = CallWindowReader.read(image, layout: .meet)   // models load once
        let start = Date()
        for _ in 0..<5 { _ = CallWindowReader.read(image, layout: .meet) }
        let each = Date().timeIntervalSince(start) / 5
        print("CallWindowReader: \(Int(each * 1000)) ms a frame at 1280x720")
        XCTAssertLessThan(each, 1.0)
    }

    func testLayoutFromWindow() {
        XCTAssertEqual(CallWindowReader.layout(bundleID: "com.google.Chrome", title: "Meet - abc-defg-hij - Google Chrome"), .meet)
        XCTAssertEqual(CallWindowReader.layout(bundleID: "us.zoom.xos", title: "Zoom Meeting"), .zoom)
        XCTAssertEqual(CallWindowReader.layout(bundleID: "com.microsoft.teams2", title: "Meeting with Lena Fischer | Microsoft Teams"), .teams)
        XCTAssertEqual(CallWindowReader.layout(bundleID: "com.microsoft.teams2", title: "Call with Marco Ruiz | Microsoft Teams"), .teams)
        for notCall in ["Copilot | Microsoft Teams", "Planner | Microsoft Teams", "General | Plinth Team | Microsoft Teams",
                        "Weekly sync | Microsoft Teams"] {
            XCTAssertNil(CallWindowReader.layout(bundleID: "com.microsoft.teams2", title: notCall), notCall)
        }
        XCTAssertNil(CallWindowReader.layout(bundleID: "com.google.Chrome", title: "Meet - Q3 plan - Gmail"), "a mail subject")
        XCTAssertNil(CallWindowReader.layout(bundleID: "com.google.Chrome", title: "Activity | Microsoft Teams"), "Teams web, not a call")
        XCTAssertNil(CallWindowReader.layout(bundleID: "com.google.Chrome", title: "Inbox (3) - Gmail"), "a browser tab that is not a call")
    }

    // MARK: Names and suggestions

    func testCleaningNames() {
        XCTAssertEqual(WindowNames.clean("Marco Ruiz (Host)"), "Marco Ruiz")
        XCTAssertEqual(WindowNames.clean("Priya Nair"), "Priya Nair")
        XCTAssertEqual(WindowNames.clean("José Álvarez-Ruiz"), "José Álvarez-Ruiz")
        for junk in ["You", "Mute", "10:42", "Leave call", "lena@example.com", "Present now", "3 others", "presenting"] {
            XCTAssertNil(WindowNames.clean(junk), junk)
        }
    }

    func testSuggestionsFromSightings() {
        // Voice s1 talks 0-10 s and 20-30 s, s2 10-20 s; his own tile sometimes lights up too.
        let segments = [
            Segment(speaker: .them, start: 0, end: 10, text: "a", speakerID: "s1"),
            Segment(speaker: .them, start: 10, end: 20, text: "b", speakerID: "s2"),
            Segment(speaker: .them, start: 20, end: 30, text: "c", speakerID: "s1"),
            Segment(speaker: .me, start: 30, end: 33, text: "d"),
        ]
        var sightings: [WindowSighting] = []
        for t in stride(from: 1.0, to: 10, by: 3) { sightings.append(.init(time: t, names: Self.people, active: "Lena Fischer")) }
        for t in stride(from: 11.0, to: 20, by: 3) { sightings.append(.init(time: t, names: Self.people, active: "Marco Ruiz")) }
        for t in stride(from: 21.0, to: 30, by: 3) { sightings.append(.init(time: t, names: Self.people, active: "Lena Fischer")) }
        sightings.append(.init(time: 31, names: Self.people, active: "Sam Rivera"))
        let own: Set<String> = ["Sam Rivera", "Oli"]
        let out = WindowNames.suggestions(sightings, segments: segments, own: own, invitees: ["Lena"])
        XCTAssertEqual(out["s1"], "Lena", "the invitee's own spelling")
        XCTAssertEqual(out["s2"], "Marco Ruiz")
        XCTAssertEqual(WindowNames.seen(sightings, own: own, invitees: ["Lena"]).first, "Lena")
        XCTAssertFalse(WindowNames.seen(sightings, own: own).contains("Sam Rivera"))
    }

    func testUnclearEvidenceSuggestsNothing() {
        let segments = [Segment(speaker: .them, start: 0, end: 30, text: "a", speakerID: "s1")]
        // Split votes, and too few of them.
        let split = (0..<6).map { WindowSighting(time: Double($0) * 4, names: [], active: $0 % 2 == 0 ? "Lena Fischer" : "Marco Ruiz") }
        XCTAssertTrue(WindowNames.suggestions(split, segments: segments, own: []).isEmpty)
        let few = [WindowSighting(time: 1, names: [], active: "Lena Fischer"), WindowSighting(time: 5, names: [], active: "Lena Fischer")]
        XCTAssertTrue(WindowNames.suggestions(few, segments: segments, own: []).isEmpty)
        // His own name never.
        let mine = (0..<6).map { WindowSighting(time: Double($0) * 4, names: [], active: "Sam Rivera") }
        XCTAssertTrue(WindowNames.suggestions(mine, segments: segments, own: ["Sam"]).isEmpty)
    }

    func testOneNameForOneVoice() {
        let segments = [Segment(speaker: .them, start: 0, end: 20, text: "a", speakerID: "s1"),
                        Segment(speaker: .them, start: 20, end: 30, text: "b", speakerID: "s2")]
        // The window kept Lena highlighted through both voices: the one with more votes keeps her.
        let s = stride(from: 1.0, to: 30, by: 2).map { WindowSighting(time: $0, names: [], active: "Lena Fischer") }
        let out = WindowNames.suggestions(s, segments: segments, own: [])
        XCTAssertEqual(out, ["s1": "Lena Fischer"])
    }

    func testHisOwnHighlightedTileIsNobody() {
        // Meet labels his tile "You": highlighted, it must not hand the vote to the tile below.
        let reading = CallWindowReader.read(Self.window(.meet, dark: true, active: 3, ownTile: true), layout: .meet)
        XCTAssertNil(reading.active)
    }

    func testASharedScreensCardIsNotASpeaker() {
        let reading = CallWindowReader.read(Self.window(.meet, dark: true, active: nil, blueCard: true), layout: .meet)
        XCTAssertNil(reading.active)
    }

    func testOnlyTheMeetingWindow() {
        XCTAssertNil(CallWindowReader.layout(bundleID: "us.zoom.xos", title: "Zoom Workplace"), "Zoom's home window")
        XCTAssertNil(CallWindowReader.layout(bundleID: "us.zoom.xos", title: ""), "the share border")
        XCTAssertNil(CallWindowReader.layout(bundleID: "com.microsoft.teams2", title: "Chat | Lena Fischer | Microsoft Teams"))
        XCTAssertNil(CallWindowReader.layout(bundleID: "com.google.Chrome", title: "Google Meet invitation - Gmail"))
        XCTAssertNil(CallWindowReader.layout(bundleID: "com.google.Chrome", title: "Meet - Plinth review"), "no meeting code: unsure, nothing")
    }

    func testOnlyTileNamesAreKept() {
        // Tile names stay in every frame; a slide title shows once and is never active: dropped.
        var s = (0..<10).map { WindowSighting(time: Double($0), names: ["Lena Fischer", "Marco Ruiz"], active: nil) }
        s[2].names.append("Quarterly Plan")
        s[4].active = "Marco Ruiz"
        // A bookmark seen in every frame, never active and not invited: dropped too.
        for i in s.indices { s[i].names.append("Linked Bank") }
        let kept = WindowNames.kept(s, invitees: ["Lena"])
        XCTAssertFalse(kept.flatMap(\.names).contains("Quarterly Plan"))
        XCTAssertFalse(kept.flatMap(\.names).contains("Linked Bank"))
        XCTAssertTrue(kept.allSatisfy { $0.names.contains("Lena Fischer") }, "an invitee")
        XCTAssertTrue(kept.allSatisfy { $0.names.contains("Marco Ruiz") }, "was the active speaker once")
    }

    func testAConfirmedNameIsNotSuggestedAgain() {
        var segments = [Segment(speaker: .them, start: 0, end: 10, text: "a", speakerID: "s1"),
                        Segment(speaker: .them, start: 10, end: 30, text: "b", speakerID: "s2")]
        segments[0].name = "Lena"
        let s = stride(from: 11.0, to: 30, by: 2).map { WindowSighting(time: $0, names: [], active: "Lena Fischer") }
        XCTAssertTrue(WindowNames.suggestions(s, segments: segments, own: []).isEmpty)
    }

    func testHisOwnDisplayNameLearnedFromWhenOnlyHeTalks() {
        // "S. Rivera" is not a name Mochi knows him by, but it lights up when only he talks.
        let segments = [Segment(speaker: .them, start: 0, end: 40, text: "a", speakerID: "s1")]
        // Lit up while only he talked, and a few times while both talked.
        var s = [2.0, 6, 10].map { WindowSighting(time: $0, names: [], active: "S Rivera") }
        s += [41.0, 45, 49, 53, 57].map { WindowSighting(time: $0, names: [], active: "S Rivera", meOnly: true) }
        XCTAssertTrue(WindowNames.suggestions(s, segments: segments, own: ["Sam"]).isEmpty)
        // Someone lit up while the other side talks is still suggested.
        s += [14.0, 18, 22, 26, 30, 34].map { WindowSighting(time: $0, names: [], active: "Lena Fischer") }
        XCTAssertEqual(WindowNames.suggestions(s, segments: segments, own: ["Sam"])["s1"], "Lena Fischer")
    }

    func testSameName() {
        XCTAssertTrue(WindowNames.same("Lena Fischer", "lena"))
        XCTAssertTrue(WindowNames.same("Léna", "Lena"))
        XCTAssertFalse(WindowNames.same("Lena Fischer", "Marco"))
    }
}
