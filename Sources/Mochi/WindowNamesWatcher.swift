import CoreGraphics
import Foundation
import MochiCapture
import MochiKit
import os
import ScreenCaptureKit

/// Settings, "Name speakers from the call window" (off unless he turns it on). While recording,
/// every few seconds while the other side talks, one small picture of the call app's window is
/// read in memory (names on the tiles, the highlighted one) and dropped. Only the names and times
/// are kept, in the call's folder; no picture is saved or sent anywhere.
final class WindowNamesWatcher: @unchecked Sendable {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "namesFromWindow") }
    /// Screen Recording allowed. Never asks: only the Settings switch does.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    private static let log = Logger(subsystem: "com.example.mochi", category: "window-names")
    private let folder: URL
    private let lock = NSLock()
    private var busy = false
    private var stopped = false
    private var sightings: [WindowSighting] = []
    private var frames = 0
    private var seconds = 0.0
    private var meOnlyTicks = 0
    private let invitees: [String]

    init(folder: URL, invitees: [String]) {
        self.folder = folder
        self.invitees = invitees
    }

    /// Still wanted: the call is on and the switch is on (it can go off mid-call).
    private var wanted: Bool { Self.enabled && !lock.withLock { stopped } }

    /// From the recording's timer. `time`: seconds on the call's timeline. A frame is taken when
    /// the other side is talking, and now and then while only he talks (a name lit up then is his
    /// own tile), and only when the last one is done (never a queue of them).
    func offer(app: CallApp?, time: Double, themTalking: Bool, meTalking: Bool) {
        guard let app, Self.enabled else { return }
        let meOnly = !themTalking && meTalking
        if meOnly {
            meOnlyTicks += 1
            guard meOnlyTicks % 3 == 0 else { return }
        } else if !themTalking { return }
        let go: Bool = lock.withLock {
            guard !busy, !stopped else { return false }
            busy = true
            return true
        }
        guard go else { return }
        Task.detached(priority: .utility) { [self] in
            let started = Date()
            let reading = await Self.read(app: app) { [weak self] in self?.wanted ?? false }
            let took = Date().timeIntervalSince(started)
            lock.withLock {
                busy = false
                frames += 1
                seconds += took
                if let reading, !stopped, !(reading.names.isEmpty && reading.active == nil) {
                    sightings.append(WindowSighting(time: time, names: reading.names, active: reading.active, meOnly: meOnly))
                    if sightings.count % 20 == 0 { WindowNames.save(WindowNames.kept(sightings, invitees: invitees), to: folder) }
                }
            }
        }
    }

    /// The call ended: keep what was read.
    func stop() {
        let (all, n, s) = lock.withLock { () -> ([WindowSighting], Int, Double) in
            stopped = true
            return (sightings, frames, seconds)
        }
        if !all.isEmpty { WindowNames.save(WindowNames.kept(all, invitees: invitees), to: folder) }
        if n > 0 {
            Self.log.info("window names: \(n) frames, \(Int(s / Double(n) * 1000)) ms each, \(all.count) kept")
        }
    }

    /// One frame of the call's window, read and dropped. Nil when there is no call window (a
    /// browser tab that is not a call, a closed or minimised window) or capture fails.
    private static func read(app: CallApp, wanted: () -> Bool) async -> CallWindowReader.Reading? {
        guard allowed, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return nil }
        let candidates = content.windows.compactMap { w -> (SCWindow, CallWindowReader.Layout)? in
            guard let bundle = w.owningApplication?.bundleIdentifier, owns(app, bundle),
                  w.frame.width >= 320, w.frame.height >= 240,
                  let layout = CallWindowReader.layout(bundleID: bundle, title: w.title ?? "") else { return nil }
            return (w, layout)
        }
        // On screen first (the meeting he is in), then the largest.
        func rank(_ c: (SCWindow, CallWindowReader.Layout)) -> (Int, CGFloat) { (c.0.isOnScreen ? 1 : 0, c.0.frame.width * c.0.frame.height) }
        guard let (window, layout) = candidates.max(by: { rank($0) < rank($1) }) else { return nil }
        let config = SCStreamConfiguration()
        // About 1280 px wide: names stay readable, the frame stays small.
        let scale = min(1, 1280 / window.frame.width)
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        // Right before the capture: the call may have ended or the switch gone off meanwhile.
        guard wanted(), let shot = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config) else { return nil }
        // The tab may have changed between listing and capture: the same window must still be the call.
        guard let now = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let same = now.windows.first(where: { $0.windowID == window.windowID }), same.title == window.title else { return nil }
        // A browser's tabs, address and bookmarks bar are not the call: cut them off first.
        let browser = !(app.bundlePrefix.hasPrefix("us.zoom") || app.bundlePrefix.hasPrefix("com.microsoft.teams"))
        let top = browser ? min(shot.height / 4, Int(130 * scale)) : 0
        guard let image = shot.cropping(to: CGRect(x: 0, y: top, width: shot.width, height: shot.height - top)) else { return nil }
        // Text recognition on its own queue, off Swift's shared threads.
        return await withCheckedContinuation { done in
            readQueue.async { done.resume(returning: CallWindowReader.read(image, layout: layout)) }
        }
    }

    private static let readQueue = DispatchQueue(label: "mochi.window-names", qos: .utility)

    /// The app whose audio Mochi records owns this window (Safari's audio comes from WebKit).
    static func owns(_ app: CallApp, _ bundle: String) -> Bool {
        bundle.hasPrefix(app.bundlePrefix) || (app.bundlePrefix.hasPrefix("com.apple.WebKit") && bundle == "com.apple.Safari")
    }
}
