import AppKit
import SwiftUI
import MochiCapture
import MochiKit

/// Screenshot and review runs only: environment variables that set the appearance and the screen
/// shown at launch. Ignored in normal use (none of them is set).
@MainActor
enum DevHooks {
    static func apply() {
        let env = ProcessInfo.processInfo.environment
        if let look = env["MOCHI_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        }
        let model = AppModel.shared
        switch env["MOCHI_SECTION"] {
        case "upcoming": model.section = .upcoming
        case "calls": model.section = .calls
        case "tasks": model.section = .tasks
        case "northwind": model.section = .project("northwind")
        default: break
        }
        if let bundle = env["MOCHI_AUTOSTART_APP"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                model.startRecording(app: CallApp(name: "Test app", bundlePrefix: bundle))
            }
            // The made-up call app never uses audio, so "Call ended?" would fire: hold it off.
            if env["MOCHI_KEEP"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.keepRecording() }
            }
            if let after = env["MOCHI_AUTOSTOP_AFTER"].flatMap(Double.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1 + after) { model.stopRecording() }
            }
        }
        // A made-up meeting for the reminder card, starting in this many seconds.
        if let seconds = env["MOCHI_FAKE_MEETING"].flatMap(Double.init) {
            let names = (env["MOCHI_FAKE_ATTENDEES"] ?? "Dana,Leo,Tess,Mira,Sam,Ivo,Noor").split(separator: ",").map(String.init)
            ReminderController.shared.fake = Meeting(
                id: "fake-1", title: env["MOCHI_FAKE_TITLE"] ?? "Kick-off: Garden Planner Redesign",
                start: Date().addingTimeInterval(seconds), end: Date().addingTimeInterval(seconds + 1800),
                appName: "Google Meet", attendees: names, calendarName: "Work",
                link: env["MOCHI_FAKE_NOLINK"] == nil ? URL(string: "https://meet.google.com/abc-defg-hij") : nil)
        }
        if env["MOCHI_TUCKED"] != nil { PillController.shared.tucked = env["MOCHI_TUCKED"] == "1" }
        if let id = env["MOCHI_CALL"], !id.isEmpty { model.selectedCallID = id }
        // Opens this task in place for editing, like a double-click (list or board, per taskLayout).
        if let id = env["MOCHI_EDIT_TASK"].flatMap(UUID.init(uuidString:)) { model.newTaskID = id }
        if let id = env["MOCHI_SUMMARIZE"], !id.isEmpty { model.summarize(id) }
        // Writes the selected call's notes as Markdown and PDF into this folder, to check the export.
        if let dir = env["MOCHI_EXPORT"], let id = env["MOCHI_CALL"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let call = model.call(id), let summary = model.summary(id) else { return }
                let base = URL(fileURLWithPath: dir)
                for full in [false, true] {
                    let name = NotesExport.fileName(call: call, full: full)
                    try? NotesExport.markdown(summary, call: call, full: full)
                        .write(to: base.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
                    try? NotesExport.pdf(summary, call: call, full: full)?.write(to: base.appendingPathComponent(name + ".pdf"))
                }
            }
        }
        if env["MOCHI_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                // Off-screen review captures must not take focus from whatever is in front.
                if env["MOCHI_OFFSCREEN"] == nil { NSApp.activate(ignoringOtherApps: true) }
                // showSettingsWindow: no longer opens SwiftUI's Settings scene; press the menu item.
                if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," }),
                   let action = item.action {
                    NSApp.sendAction(action, to: item.target, from: item)
                }
            }
        }
        // A locked screen gives screencapture nothing: this draws the Settings window's own views
        // (title bar included) into a PNG instead. Second best to a real capture.
        // The live board of MOCHI_CALL (its board.json) mid-call and paused, and the recording pill
        // with its board button (a session that is never started: no device is opened), drawn
        // into the folder MOCHI_BOARD_SNAPSHOT for review captures.
        if let dir = env["MOCHI_BOARD_SNAPSHOT"], let id = env["MOCHI_CALL"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let call = model.call(id) else { return }
                let look = env["MOCHI_APPEARANCE"] ?? "light"
                let controller = LiveBoardController(callID: id, folder: model.storage.folder(for: id))
                func draw(_ view: some View, _ name: String, size: CGSize? = nil, then: @escaping () -> Void = {}) {
                    let host = NSHostingView(rootView: view.environment(model).background(Color(nsColor: .windowBackgroundColor)))
                    host.frame.size = size ?? host.fittingSize
                    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: host.frame.size),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
                    window.contentView = host
                    window.orderFrontRegardless()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(look).png"))
                        }
                        window.orderOut(nil)
                        then()
                    }
                }
                controller.reviewStatus(.updated(Date().addingTimeInterval(-20)))
                draw(BoardWindowView(controller: controller), "board", size: CGSize(width: 400, height: 640)) {
                    controller.reviewStatus(.paused("Paused: Claude plan limit, resumes about 3pm"))
                    draw(BoardWindowView(controller: controller), "board-paused", size: CGSize(width: 400, height: 640)) {
                        let session = RecordingSession(call: call, folder: FileManager.default.temporaryDirectory.appending(path: "mochi-pill-review"), app: nil)
                        draw(RecordingPillContent(session: session).padding(12), "pill")
                    }
                }
            }
        }
        // The naming popover's content for one voice of MOCHI_CALL, drawn into MOCHI_SNAPSHOT
        // (without the popover's arrow and glass): review captures of name suggestions.
        if let path = env["MOCHI_SNAPSHOT"], let speakerID = env["MOCHI_POPOVER"], let id = env["MOCHI_CALL"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let call = model.call(id) else { return }
                let turn = Turn(id: UUID(), speaker: .them, start: 5, text: "", speakerID: speakerID)
                let voices = TranscriptText.voiceCount(model.storage.transcript(for: id))
                let view = NSHostingView(rootView: NameVoicePopover(call: call, turn: turn, voices: voices, name: .constant(""), done: { _ in })
                    .environment(model).background(Color(nsColor: .windowBackgroundColor)))
                view.frame.size = view.fittingSize
                let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: view.fittingSize),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = view
                window.orderFrontRegardless()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
            }
        } else if let path = env["MOCHI_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard let window = NSApp.windows.first(where: { $0.title.contains("Settings") }),
                      let view = window.contentView?.superview ?? window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        // Tells an in-person recording's voices apart at launch, as when its audio reaches this Mac.
        if let id = env["MOCHI_FIND_ROOM"], !id.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { model.findRoomSpeakers(id) }
        }
        // Test builds only: a demo root, the test bundle id, and Claude through the CLI on purpose.
        if let id = env["MOCHI_BOARD_REPLAY"], let out = env["MOCHI_REPLAY_OUT"], CloudSync.isDemoRun,
           Bundle.main.bundleIdentifier == "com.example.mochi.v2", env["MOCHI_CLI"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { await replayBoard(id, out: out, env: env) } }
        }
        if let size = env["MOCHI_OFFSCREEN"] {
            // Review captures without taking the screen: every window of the app (popovers too)
            // sits behind the desktop picture and the app never activates; capture a window by its
            // number (screencapture -l). MOCHI_ONSCREEN puts the hidden window on the main display,
            // which popovers need to draw; otherwise it is pushed off every display.
            let parts = size.split(separator: "x").compactMap { Double($0) }
            let w = parts.count == 2 ? parts[0] : 1040, h = parts.count == 2 ? parts[1] : 680
            let origin = env["MOCHI_ONSCREEN"] != nil ? NSPoint(x: 80, y: 80) : NSPoint(x: -20000, y: -20000)
            let behind = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            func lower() { for win in NSApp.windows where win.level != behind { win.level = behind } }
            NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { lower() }
            }
            func park() {
                lower()
                // The main window is titled after the section shown ("Calls"), so match by kind.
                for win in NSApp.windows where win.styleMask.contains(.titled) && !(win is NSPanel) {
                    win.setFrame(NSRect(origin: origin, size: CGSize(width: w, height: h)), display: true)
                    win.orderFrontRegardless()
                    win.setFrameOrigin(origin)
                }
            }
            for t in [0.0, 0.05, 0.2, 0.5, 1, 2, 3] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { park() } }
        } else if env["MOCHI_SECTION"] != nil {
            // Screenshots need the active window look (red buttons, coloured traffic lights).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.title == "Mochi" }?.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// Offline replay of the live board on a copy of a past call (MOCHI_ROOT, MOCHI_CLI=1): the
    /// context and brief as at its start, then the board's first MOCHI_REPLAY_UPDATES updates as
    /// the transcript reached them, with the history (MOCHI_REPLAY_HISTORY=1) or without. Writes
    /// timings and token use as JSON to MOCHI_REPLAY_OUT, then quits.
    static func replayBoard(_ id: String, out: String, env: [String: String]) async {
        let model = AppModel.shared
        var report: [String: Any] = ["call": id]
        defer {
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
        guard let call = model.call(id) else { report["error"] = "no such call"; return }
        // The subscription through the CLI only: never an API key (and demo runs never read the Keychain).
        guard Summarizer.source == .subscription else { report["error"] = "set claudeSource to subscription"; return }
        func usage(_ u: BoardClaude.Usage) -> [String: Any] {
            ["ms": Int(u.seconds * 1000), "input": u.input, "cacheRead": u.cacheRead, "cacheWrite": u.cacheWrite, "output": u.output]
        }
        let withHistory = env["MOCHI_REPLAY_HISTORY"] == "1"
        // The invitees as the calendar would give them: the names he gave this call's voices.
        let voices = model.storage.loadVoices()
        let named = (model.storage.speakers(for: id)?.speakers ?? []).compactMap { sp in voices.first { $0.id == sp.voiceID }?.name }
        let context = await model.callContext(for: call, invitees: named + (call.themName.map { [$0] } ?? []))
        let history = withHistory ? context.text() : ""
        report["history"] = withHistory
        report["contextChars"] = history.count
        report["contextText"] = history
        report["pastCalls"] = context.past.map { "\($0.id) \($0.title)" }
        if withHistory, !context.isEmpty {
            do {
                let (brief, u) = try await BoardClaude.brief(title: call.title, history: history)
                var b = LiveBoard()
                b.setBrief(brief)
                let made = b.brief ?? LiveBoard.Brief()
                let open: [String] = made.open.map { "\($0.owner): \($0.text)" }
                let parts: [String: [String]] = ["who": made.who.map(\.text), "lastTime": made.lastTime.map(\.text),
                                                 "open": open, "ask": made.ask.map(\.text)]
                report["brief"] = parts
                report["briefUsage"] = usage(u)
            } catch { report["briefError"] = String(describing: error) }
        }
        // The board as the call went on: a request each minute with 4+ new lines, as BoardEngine.due.
        let segments = model.storage.transcript(for: id)
        let all = BoardEngine.transcript(segments)
        let ctx = model.boardContext(id)
        let limit = Int(env["MOCHI_REPLAY_UPDATES"] ?? "5") ?? 5
        let fence = "=====MOCHI-DATA-\(UUID().uuidString)====="
        var board = LiveBoard(), sent = 0, applied = 0, updates: [[String: Any]] = [], due30 = 0
        let sorted = segments.sorted { $0.start < $1.start }
        for minute in 1...30 {
            let lines = BoardEngine.transcript(sorted.filter { $0.end <= Double(minute * 60) })
            guard lines.count - sent >= BoardEngine.minNewLines else { continue }
            due30 += 1
            sent = lines.count
            guard updates.count < limit else { continue }
            let window = BoardEngine.window(lines, applied: applied)
            do {
                let (update, u) = try await BoardClaude.update(title: call.title, context: ctx, history: history, fence: fence,
                                                               lines: window.lines, board: board)
                board.apply(update)
                applied = lines.count
                var row = usage(u)
                row["minute"] = minute
                updates.append(row)
            } catch { updates.append(["minute": minute, "error": String(describing: error)]) }
        }
        report["transcriptLines"] = all.count
        report["updatesDueIn30Min"] = due30
        report["updates"] = updates
        report["board"] = BoardEngine.boardText(board)
    }

    /// Review captures only (MOCHI_CAPTURE): a plain wallpaper-like window just behind a floating
    /// panel, so captures show the glass over a neutral desktop instead of whatever is on screen.
    private static var backdrops: [ObjectIdentifier: NSWindow] = [:]
    static func backdrop(behind panel: NSWindow) {
        guard ProcessInfo.processInfo.environment["MOCHI_CAPTURE"] != nil else { return }
        let window = backdrops[ObjectIdentifier(panel)] ?? {
            let w = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = panel.level
            w.ignoresMouseEvents = true
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let view = NSView()
            view.wantsLayer = true
            let gradient = CAGradientLayer()
            gradient.colors = dark ? [NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 1).cgColor,
                                      NSColor(calibratedRed: 0.22, green: 0.16, blue: 0.26, alpha: 1).cgColor]
                                   : [NSColor(calibratedRed: 0.80, green: 0.87, blue: 0.95, alpha: 1).cgColor,
                                      NSColor(calibratedRed: 0.95, green: 0.88, blue: 0.84, alpha: 1).cgColor]
            gradient.startPoint = CGPoint(x: 0, y: 0)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            view.layer = gradient
            w.contentView = view
            backdrops[ObjectIdentifier(panel)] = w
            return w
        }()
        window.setFrame(panel.frame.insetBy(dx: -24, dy: -24), display: true)
        window.order(.below, relativeTo: panel.windowNumber)
    }
}
