import MochiKit
import ServiceManagement
import SwiftUI

struct UpcomingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if !model.calendar.authorized {
                ContentUnavailableView {
                    Label("Calendar access is off", systemImage: "calendar")
                } description: {
                    Text("Mochi reads your macOS Calendar to list meetings and name recordings. It never writes to it.")
                } actions: {
                    Button("Allow Calendar Access") {
                        Task {
                            await model.calendar.requestAccess()
                            if !model.calendar.authorized { CapturePermission.openSettings("Privacy_Calendars") }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if model.calendar.meetings.isEmpty {
                ContentUnavailableView("Nothing scheduled", systemImage: "calendar",
                                       description: Text("Meetings with a call link in the next 7 days appear here."))
            } else {
                List {
                    ForEach(days, id: \.0) { day in
                        SwiftUI.Section(day.0) {
                            ForEach(day.1) { MeetingRow(meeting: $0, showCalendar: true) }
                        }
                    }
                    Text("From the Calendar app on this Mac (\(model.calendar.sourceSummary)): meetings with a Zoom, Meet, FaceTime or Teams link, or \"call\" in the title, for the next 7 days. Mochi records only when you press Record or accept the prompt.")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.inset)
            }
        }
        .toolbar {
        }
        .navigationTitle("Upcoming")
        .navigationSubtitle("Next 7 days, from the Calendar app")
        .onAppear { model.calendar.refresh() }
    }

    private var days: [(String, [Meeting])] {
        var out: [(String, [Meeting])] = []
        for m in model.calendar.meetings {
            let key = m.start.dayHeader
            if let i = out.firstIndex(where: { $0.0 == key }) { out[i].1.append(m) } else { out.append((key, [m])) }
        }
        return out
    }
}

struct ProjectView: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var state = TaskEditState()

    var body: some View {
        List(selection: $state.selection) {
            SwiftUI.Section("Calls") {
                let calls = model.calls.filter { $0.projectID == project.id }
                if calls.isEmpty { Text("No calls tagged \(project.name) yet.").foregroundStyle(.tertiary) }
                ForEach(calls) { call in
                    CallRow(call: call)
                        .contentShape(.rect)
                        .onTapGesture { model.selectedCallID = call.id; model.section = .calls }
                }
            }
            let review = model.pendingSuggestions.filter { $0.suggestion.projectID == project.id }
            if !review.isEmpty {
                SwiftUI.Section("To Review") {
                    ForEach(review) { SuggestionRow(callID: $0.callID, suggestion: $0.suggestion) }
                }
            }
            SwiftUI.Section("Tasks") {
                let tasks = model.tasks.filter { $0.projectID == project.id && !$0.done }
                if tasks.isEmpty { Text("No open tasks.").foregroundStyle(.tertiary) }
                ForEach(tasks) { TaskListRow(task: $0, state: $state) }
            }
        }
        .listStyle(.inset)
        .taskListActions($state)
        .navigationTitle(project.name)
        .navigationSubtitle("Project")
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let session = model.session {
            Text("Recording · \(TranscriptText.clock(session.savedSeconds))")
            Text(session.call.title)
            Divider()
            Button(session.paused ? "Resume" : "Pause") { model.togglePause() }
                .keyboardShortcut("p", modifiers: [.control, .option])
            Button("Stop Recording") { model.stopRecording() }
                .keyboardShortcut("r", modifiers: [.control, .option])
            Button("Copy Transcript So Far") { model.copyTranscript(session.call.id) }
            if session.board != nil { Button("Show Live Board") { model.showBoard() } }
        } else {
            if let app = model.detectedApp {
                Button("Record \(app.name) Call") { model.startRecording(app: app) }
                Divider()
            }
            Button("Start Recording") { model.startRecording() }
                .keyboardShortcut("r", modifiers: [.control, .option])
            if Updater.shared.available != nil {
                Button("Install Mochi Update") { Updater.shared.install() }
            }
            if model.calendar.authorized, !model.calendar.meetings.isEmpty {
                Divider()
                Text("Upcoming")
                ForEach(model.calendar.meetings.prefix(3)) { m in
                    Button("\(m.start.formatted(.dateTime.hour().minute()))  \(m.title)") { model.startRecording(event: m) }
                }
            }
        }
        Divider()
        Button("Open Mochi") {
            openWindow(id: "main")
            NSApp.activate()
        }
        .keyboardShortcut("o")
        SettingsLink { Text("Settings…") }.keyboardShortcut(",")
        Button("Quit Mochi") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBar") private var showMenuBar = true
    @AppStorage("showPill") private var showPill = true
    @AppStorage("language") private var language = "auto"
    @AppStorage("summaries") private var summaries = "claude"
    @AppStorage("cloudSync") private var cloudSync = true
    @AppStorage("echoRemoval") private var echoRemoval = true
    @AppStorage("namesFromWindow") private var namesFromWindow = false
    @AppStorage("liveBoard") private var liveBoard = false
    @State private var screenAllowed = CGPreflightScreenCaptureAccess()
    @AppStorage("remindBefore") private var remindBefore = 1
    @AppStorage("recordOnJoin") private var recordOnJoin = true
    @State private var setupCode = ""
    @State private var hasKey = Summarizer.apiKey() != nil
    @State private var newKey = ""
    @State private var cliStatus: ClaudeCLI.Status?
    @State private var testing = false
    @State private var finding = false
    /// Bumped when the window comes forward, so the Claude Code check runs again (just installed).
    @State private var checkAgain = 0
    @State private var signedIn = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var refresh = 0

    var body: some View {
        // Reading `refresh` re-evaluates the form (permissions, keys) without rebuilding it: an
        // .id(refresh) here threw the scroll position back to the top on every calendar switch.
        let _ = refresh
        Form {
            AccountSection()
            ProfileSection()
            SwiftUI.Section("Permissions") {
                permissionRow("Microphone", hint: "Your side of the call", granted: CapturePermission.microphoneGranted,
                              pane: "Privacy_Microphone")
                permissionRow("System Audio Recording", hint: "The other side, from the call app only. No screen recording.",
                              granted: nil, pane: "Privacy_AudioCapture")
                permissionRow("Calendar", hint: "Upcoming meetings and call names", granted: model.calendar.authorized,
                              pane: "Privacy_Calendars")
            }
            if model.calendar.authorized {
                SwiftUI.Section {
                    ForEach(model.calendar.choices) { c in
                        Toggle(isOn: Binding(get: { c.included }, set: { model.calendar.setIncluded(c.id, $0); refresh += 1 })) {
                            Text(c.title)
                            Text(c.account).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Calendars")
                } footer: {
                    Text("Mochi lists meetings only from the calendars switched on. Subscribed and other people's calendars start off.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.calendar.authorized {
                SwiftUI.Section {
                    Picker("Remind me", selection: $remindBefore) {
                        Text("Off").tag(-1)
                        Text("When it starts").tag(0)
                        Text("1 minute before").tag(1)
                        Text("2 minutes before").tag(2)
                        Text("5 minutes before").tag(5)
                        Text("10 minutes before").tag(10)
                    }
                    Toggle(isOn: $recordOnJoin) {
                        Text("Record when I join")
                        Text("Join on the reminder opens the call and starts recording.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(remindBefore < 0)
                } header: {
                    Text("Meeting Reminders")
                } footer: {
                    Text("A card at the top right for meetings with a call link, with Join, Start Recording and Snooze.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            SwiftUI.Section("Transcription") {
                Picker("Language", selection: $language) {
                    Text("Automatic (English, Dutch)").tag("auto")
                    Text("English").tag("en")
                    Text("Dutch").tag("nl")
                }
                LabeledContent("Engine") {
                    Text("Parakeet, on this Mac").foregroundStyle(.secondary)
                }
                Toggle(isOn: $echoRemoval) {
                    Text("Remove speaker echo from my mic")
                    Text("Without headphones the other side comes back into your mic from the speakers. Mochi takes it out before writing the transcript; your recording stays as it is.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle(isOn: Binding(get: { namesFromWindow }, set: { on in
                    namesFromWindow = on
                    // Only this switch ever asks for Screen Recording.
                    if on && !CGPreflightScreenCaptureAccess() { screenAllowed = CGRequestScreenCaptureAccess() }
                })) {
                    Text("Name speakers from the call window")
                    Text("During a call Mochi looks at the call app's window every few seconds and reads the names on it, on this Mac, to suggest who each voice is. It keeps only the names: no picture is saved or sent. macOS may now and then ask you to confirm that Mochi can keep looking.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if namesFromWindow && !screenAllowed {
                    LabeledContent {
                        Button("Open System Settings") { CapturePermission.openSettings("Privacy_ScreenCapture") }
                    } label: {
                        Text("Screen Recording")
                        Text("Turn Mochi on under Screen & System Audio Recording, then quit and reopen Mochi.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker(selection: $summaries) {
                    Text("Claude").tag("claude")
                    Text("Off").tag("off")
                } label: {
                    Text("Summaries")
                    Text("After each call, the transcript is sent to Claude for a summary and suggested tasks, with your project names and notes and your open tasks so the suggestions fit. Nothing is added until you review it. Recordings stay on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if summaries == "claude" {
                    Picker("Write notes with", selection: Binding(get: { Summarizer.source },
                                                                  set: { Summarizer.source = $0; refresh += 1 })) {
                        Text("Claude subscription").tag(Summarizer.Source.subscription)
                        Text("API key").tag(Summarizer.Source.key)
                    }
                }
                if summaries == "claude", Summarizer.source == .subscription {
                    LabeledContent {
                        HStack {
                            cliStatusLabel
                            if cliStatus == .missing {
                                Button(finding ? "Looking…" : "Find") {
                                    finding = true
                                    Task {
                                        _ = await ClaudeCLI.lookUp()
                                        cliStatus = await ClaudeCLI.signInStatus()
                                        finding = false
                                    }
                                }
                                .disabled(finding)
                                .help("Ask your shell where claude is installed")
                            } else {
                                Button("Test") {
                                    testing = true; cliStatus = nil
                                    Task { cliStatus = await ClaudeCLI.test(); testing = false }
                                }
                                .disabled(testing)
                            }
                        }
                    } label: {
                        Text("Claude Code")
                        switch cliStatus {
                        case .missing:
                            Link("Install Claude Code and sign in once", destination: URL(string: "https://claude.com/claude-code")!)
                                .font(.caption)
                        case .signedOut:
                            Text("Open Terminal, run claude and sign in once.").font(.caption).foregroundStyle(.secondary)
                        case .outdated:
                            Text("Update Claude Code: run claude update in Terminal.").font(.caption).foregroundStyle(.secondary)
                        default:
                            Text("Notes use your Claude plan through Claude Code on this Mac. No key needed."
                                 + (ClaudeCLI.binary().map { "\n\($0)" } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .task(id: checkAgain) { if !testing { cliStatus = await ClaudeCLI.signInStatus() } }
                }
                if summaries == "claude" {
                    Toggle(isOn: $liveBoard) {
                        Text("Live board during calls")
                        Text("About once a minute during a call, sends the live transcript, your projects and open tasks, the calendar invite and Mochi's notes of earlier calls with the same people to Claude, on your Claude plan or API key. You get a brief before the call and a board of topics, actions and questions to ask next.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if summaries == "claude", Summarizer.source == .key {
                    LabeledContent("Claude API key") {
                        if hasKey {
                            Label("Saved in Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            SecureField("sk-ant-…", text: $newKey)
                                .frame(width: 200)
                                .onSubmit {
                                    let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                    Summarizer.saveKey(key); newKey = ""; hasKey = Summarizer.apiKey() != nil
                                    Task { await CloudSync.shared.saveClaudeKey(key) }
                                }
                        }
                    }
                }
            }
            VoicesSection()
            SwiftUI.Section("General") {
                LabeledContent("Start or stop recording") { Text("⌃⌥R").foregroundStyle(.secondary) }
                Toggle("Show in menu bar", isOn: $showMenuBar)
                Toggle("Show the recording pill", isOn: $showPill)
                if MochiServer.isConfigured {
                    Toggle(isOn: $cloudSync) {
                        Text("Sync to Supabase")
                        Text("A text copy of calls, summaries and tasks for the Claude connector. Audio stays on this Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if cloudSync && MochiServer.isConfigured {
                    if CloudSync.token() != nil {
                        LabeledContent {
                            CopyButton(title: "Copy Setup Code", prominent: false) {
                                if let code = CloudSync.setupCode() {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(code, forType: .string)
                                }
                            }
                        } label: {
                            Text("Another Mac")
                            Text("Paste this code in Mochi's Settings on your other Mac: it connects the sync and brings the Claude key along.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if !signedIn && MochiServer.isLegacyOwner {
                        LabeledContent {
                            SecureField("mochi-setup:…", text: $setupCode)
                                .frame(width: 200)
                                .onSubmit {
                                    if CloudSync.apply(setupCode: setupCode) {
                                        setupCode = ""
                                        refresh += 1
                                        CloudSync.shared.start()
                                    }
                                }
                        } label: {
                            Text("Setup code")
                            Text("Not needed when you sign in above. Otherwise: Copy Setup Code in Mochi's Settings on your Mac mini.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if signedIn || CloudSync.token() != nil {
                    LabeledContent {
                        HStack {
                            CopyButton(title: "Copy URL", prominent: false) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(CloudSync.connectorURL, forType: .string)
                            }
                            CopyButton(title: "Copy Key", prominent: false) {
                                if let value = CloudSync.connectorHeaderValue() {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(value, forType: .string)
                                }
                            }
                        }
                    } label: {
                        Text("Claude connector")
                        Text("In claude.ai: Settings, Connectors, Add custom connector. Paste the URL, choose No sign-in, and add a request header named x-api-key with the key as its value.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    }
                }
                LabeledContent("Version") {
                    Text("\(Updater.shared.currentVersion) (build \(Updater.shared.currentBuild))").foregroundStyle(.secondary)
                }
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    }
                LabeledContent {
                    Button("Show in Finder") { NSWorkspace.shared.open(model.storage.root) }
                } label: {
                    Text("Recordings")
                    Text(model.storage.root.path(percentEncoded: false)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        // The grouped form scrolls on its own; the window resizes, and opens tall enough for most of it.
        .frame(minWidth: 480, idealWidth: 560, maxWidth: 800, minHeight: 360, idealHeight: 640)
        .task { signedIn = await Account.shared.email() != nil }
        .onReceive(NotificationCenter.default.publisher(for: .accountChanged)) { _ in
            hasKey = Summarizer.apiKey() != nil
            Task { signedIn = await Account.shared.email() != nil }
            refresh += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            hasKey = Summarizer.apiKey() != nil
            launchAtLogin = SMAppService.mainApp.status == .enabled
            screenAllowed = CGPreflightScreenCaptureAccess()
            // Only the Settings window coming forward checks Claude Code again.
            if (note.object as? NSWindow)?.title.localizedCaseInsensitiveContains("Settings") == true { checkAgain += 1 }
            refresh += 1
        }
    }

    /// Where Claude Code stands, in a few words; green once a test went through.
    @ViewBuilder private var cliStatusLabel: some View {
        switch cliStatus {
        case nil: Text(testing ? "Testing…" : "Checking…").foregroundStyle(.secondary)
        case .missing: Text("Not installed").foregroundStyle(.secondary)
        case .signedOut: Text("Not signed in").foregroundStyle(.orange)
        case .signedIn: Text(testing ? "Testing…" : "Found and signed in").foregroundStyle(.secondary)
        case .working: Label("Found and working", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .limit(let resets): Text(resets.map { "Plan limit reached, resets \($0)" } ?? "Plan limit reached").foregroundStyle(.orange)
        case .outdated: Text("Needs an update").foregroundStyle(.orange)
        case .failed: Text("Did not answer").foregroundStyle(.orange)
        }
    }

    /// `granted` nil: macOS has no API to read the audio capture permission; the first recording asks.
    private func permissionRow(_ title: String, hint: String, granted: Bool?, pane: String) -> some View {
        LabeledContent {
            if granted == true {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
            } else {
                Button("Open System Settings") { CapturePermission.openSettings(pane) }
            }
        } label: {
            Text(title)
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// First launch: everything Mochi needs to work on this Mac alone. No account, no server:
/// the microphone, the owner's name for the summaries, and (optional) a Claude key. Sync with an
/// iPhone or other Macs is in Settings for whoever wants it.
struct WelcomeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mic = CapturePermission.microphoneGranted
    @State private var micDenied = CapturePermission.microphoneDenied
    @State private var name = MochiServer.ownerName.isEmpty ? NSFullUserName() : MochiServer.ownerName
    @State private var short = MochiServer.local("ownerShort") ?? ""
    @State private var key = ""
    @State private var hasKey = Summarizer.apiKey() != nil
    private let hasCLI = ClaudeCLI.binary() != nil
    /// Off until he turns it on: notes on his plan are his choice, never a default.
    @State private var useSubscription = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Mochi").font(.title.bold())
                    Text("Records both sides of your calls, transcribes them on this Mac and writes the notes. Audio never leaves this Mac.")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Form {
                SwiftUI.Section {
                    LabeledContent {
                        if mic {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if micDenied {
                            // Asked before and refused: macOS will not ask again, only Settings can allow it.
                            Button("Open Settings") { CapturePermission.openSettings("Privacy_Microphone") }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Allow") {
                                Task {
                                    mic = await CapturePermission.requestMicrophone()
                                    micDenied = CapturePermission.microphoneDenied
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } label: {
                        Text("Microphone")
                        Text(micDenied && !mic ? "Turn Mochi on under Microphone, then come back here." : "Your side of the call.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent {
                        Text("Asked on your first call").foregroundStyle(.secondary)
                    } label: {
                        Text("System Audio Recording")
                        Text("The other side, from the call app only.").font(.caption).foregroundStyle(.secondary)
                    }
                } header: { Text("1. Permissions") }
                SwiftUI.Section {
                    // One field per row, like System Settings: two in a row floated loose.
                    TextField("Your name", text: $name, prompt: Text("First and last name"))
                    TextField("What people call you", text: $short,
                              prompt: Text(name.split(separator: " ").first.map(String.init) ?? "Short name"))
                } header: {
                    Text("2. You")
                } footer: {
                    Text("In your notes you are \"Me\", and your next steps carry this name.").font(.caption).foregroundStyle(.secondary)
                }
                SwiftUI.Section {
                    if hasKey {
                        Label("Claude key saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        if hasCLI {
                            Toggle(isOn: $useSubscription) {
                                Text("Use my Claude subscription")
                                Text("Through Claude Code on this Mac. No key needed.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !useSubscription {
                        LabeledContent {
                            SecureField("Claude API key", text: $key, prompt: Text("sk-ant-…"))
                                .labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 260)
                        } label: {
                            Text("Claude API key")
                            Link("Get a key at console.anthropic.com", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                                .font(.caption)
                        }
                        }
                    }
                } header: {
                    Text("3. Notes after each call (optional)")
                } footer: {
                    Text(useSubscription && !hasKey
                         ? "Mochi sends the transcript text to Claude through Claude Code, on your plan. Skip it and you still get every recording and transcript."
                         : "Mochi sends the transcript text to Claude with your own key; Claude bills you per call, usually a few cents. Skip it and you still get every recording and transcript.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(false)
            HStack {
                Text("Mochi on your iPhone or other Macs: Settings, Account, Set Up.")
                    .font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Start Using Mochi") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!mic)
            }
        }
        .padding(24)
        .frame(width: 560, height: 600)
        // Open with nothing focused: the name field came up fully selected, which read as an error.
        .onAppear { DispatchQueue.main.async { NSApp.windows.first { $0.title == "Welcome to Mochi" }?.makeFirstResponder(nil) } }
        // Back from System Settings: pick up the permission without a relaunch.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            mic = CapturePermission.microphoneGranted
            micDenied = CapturePermission.microphoneDenied
        }
    }

    private func finish() {
        // the owner's devices keep his names unless he typed something else.
        if !(MochiServer.isLegacyOwner && name == MochiServer.legacy.name && short.isEmpty) {
            MochiServer.setProfile(name: name, short: short, about: MochiServer.local("ownerAbout") ?? "")
        }
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if useSubscription && !hasKey {
            Summarizer.source = .subscription
        } else if k.hasPrefix("sk-ant-") {
            Summarizer.source = .key
            Summarizer.saveKey(k)
            Task { await CloudSync.shared.saveClaudeKey(k) }
        }
        UserDefaults.standard.set(true, forKey: "didFinishWelcome")
        dismiss()
    }
}

/// How to set up sync, for someone who has never used Supabase: shown from the Set Up sheet, and
/// the same steps as a prompt for Claude (with browser access) to walk them through.
struct SyncSteps: View {
    static let steps = [
        "Go to supabase.com and sign up (free) with the email you want to sign in to Mochi with.",
        "New project: any name (\"mochi\"), any strong database password (Mochi never needs it), the region closest to you, Free plan. Wait about two minutes until it is ready.",
        "Your account menu (top right) > Access Tokens > Generate new token. Copy it.",
        "Back here: fill in your name and email, paste the token, Find Projects, pick the new project, Set Up.",
        "Open the email from Supabase on this Mac and click the link. You are signed in, and your Claude key is kept with your account.",
        "iPhone, if you have the Mochi Recorder app (a TestFlight invite for now): on this Mac Settings > Account > Copy Server Code, then on the iPhone Paste Server Code and sign in with the same email.",
        "Optional: delete the access token on supabase.com. Mochi did not keep it.",
    ]

    static let claudePrompt = """
    Please help me set up sync for Mochi, my meeting recorder app on this Mac. Mochi does the technical \
    part itself; I need your help in my browser to get a Supabase access token. Go step by step and wait \
    for me where I have to type or click something myself (sign-up, passwords, email confirmations).

    1. Open https://supabase.com/dashboard and help me sign up or sign in. Use the email I want to sign in \
    to Mochi with: Supabase only sends Mochi's sign-in email to the account owner.
    2. Create a new project on the Free plan: name "mochi", a strong generated database password (I do \
    not need to keep it), the region closest to me. Wait until the project is ready (status healthy).
    3. Open https://supabase.com/dashboard/account/tokens and generate a new access token named "Mochi \
    setup". Show it to me once so I can copy it. Do not save it anywhere else.
    4. Tell me to paste it in Mochi: Settings > Account > Sync > Set Up… > "Set up a new server", fill in \
    my name and that same email, Find Projects, pick "mochi", Set Up. Then I click the sign-in link in my email.
    5. Afterwards, remind me I can delete the token on the same Access Tokens page, and that for my iPhone \
    I copy the server code in Mochi's Settings > Account and paste it in the iPhone app.

    Do not create anything else in Supabase and do not change other projects.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Set up sync in about 10 minutes").font(.headline)
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
            Link("Open supabase.com", destination: URL(string: "https://supabase.com/dashboard")!).font(.callout)
        }
    }
}

/// Who the notes are written for: the owner's name, what people call them, a line on their work.
struct ProfileSection: View {
    @State private var name = MochiServer.ownerName
    @State private var short = MochiServer.local("ownerShort") ?? ""
    @State private var about = MochiServer.ownerAbout

    var body: some View {
        SwiftUI.Section {
            LabeledContent("Your name") {
                HStack {
                    TextField("Your name", text: $name).labelsHidden()
                    TextField("Called", text: $short, prompt: Text(name.split(separator: " ").first.map(String.init) ?? "Called"))
                        .labelsHidden().frame(width: 90)
                }
            }
            TextField("Your work", text: $about, prompt: Text("Optional, e.g. runs a design studio"))
        } header: {
            Text("You")
        } footer: {
            Text("Summaries are written for you: you are \"Me\" in transcripts, and your next steps carry this name.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: name) { save() }
        .onChange(of: short) { save() }
        .onChange(of: about) { save() }
    }

    private func save() { MochiServer.setProfile(name: name, short: short, about: about) }
}

/// Sign in with a link emailed to you. One account across your Macs and iPhone, on the owner's
/// own server (MochiServer). Before there is one, it offers to set one up or take a server code.
struct AccountSection: View {
    @Environment(AppModel.self) private var model
    @State private var email: String?
    @State private var typed = MochiServer.ownerEmail
    @State private var state: String?
    @State private var sending = false
    @State private var server = MochiServer.current
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SwiftUI.Section {
            if server == nil {
                LabeledContent {
                    Button("Set Up…") { openWindow(id: "sync-setup") }
                } label: {
                    Text("Sync")
                    Text("Off. Mochi records, transcribes and summarises on this Mac either way. Set up your own sync for your iPhone, your other Macs and the Claude connector.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let email {
                LabeledContent {
                    Button("Sign Out") {
                        Task {
                            await Account.shared.signOut()
                            await CloudSync.shared.refreshAccount()
                            self.email = nil
                        }
                    }
                } label: {
                    Text("Signed in as \(email)")
                    Text("Calls, transcripts, summaries and tasks sync with your other devices.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let server {
                    LabeledContent {
                        CopyButton(title: "Copy Server Code", prominent: false) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(MochiServer.code(for: server), forType: .string)
                        }
                    } label: {
                        Text("Your other devices")
                        Text("On a new Mac or your iPhone, paste this code when Mochi asks for a server, then sign in.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                LabeledContent {
                    HStack {
                        TextField("Email", text: $typed).frame(width: 200)
                        Button(sending ? "Sending…" : "Send Sign-in Link") {
                            sending = true
                            Task {
                                do {
                                    try await Account.shared.sendLink(to: typed)
                                    state = "Check your email and click the link on this Mac."
                                } catch {
                                    state = error.localizedDescription
                                }
                                sending = false
                            }
                        }
                        .disabled(sending || !typed.contains("@"))
                    }
                } label: {
                    Text("Sign in")
                    Text(state ?? "One account for your Macs and iPhone. No password: Mochi emails you a link.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let server {
                    LabeledContent {
                        Button("Remove") {
                            Task {
                                await model.useServer(nil)
                                self.server = nil; typed = ""; state = nil
                            }
                        }
                    } label: {
                        Text("Server")
                        Text(URL(string: server.url)?.host ?? server.url)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Account")
        }
        .task { email = await Account.shared.email() }
        .onReceive(NotificationCenter.default.publisher(for: .accountChanged)) { _ in
            Task {
                email = await Account.shared.email()
                let was = server
                server = MochiServer.current
                if was == nil, let server, email == nil {
                    typed = server.email
                    state = "Check your email and click the link on this Mac."
                }
            }
        }
    }
}

/// Setting up sync, in its own window (the Settings window is too short for it): either a server
/// code from the owner's other device, or a new server on an empty Supabase project of their own
/// (ServerSetup). Ends by emailing the sign-in link.
struct ServerSetupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable { case new = "Set up a new server", code = "I have a server code" }
    @State private var mode = Mode.new
    @State private var code = ""
    @State private var name = MochiServer.ownerName.isEmpty ? NSFullUserName() : MochiServer.ownerName
    @State private var short = MochiServer.local("ownerShort") ?? ""
    @State private var email = ""
    @State private var about = ""
    @State private var token = ""
    @State private var projects: [ServerSetup.Project]?
    @State private var picked: String?
    @State private var steps: [String] = []
    @State private var working = false
    @State private var problem: String?
    @State private var connected = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // The steps stay beside the form, so they can be read while typing.
            if mode == .new {
                VStack(alignment: .leading, spacing: 14) {
                    SyncSteps()
                    Spacer()
                    CopyButton(title: "Copy a Prompt for Claude", prominent: false) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(SyncSteps.claudePrompt, forType: .string)
                    }
                    .help("Paste it into Claude with Chrome: it walks you through Supabase in your browser.")
                    Text("Claude can do the Supabase part with you in your browser.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(width: 300)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(.quaternary.opacity(0.5))
            }
            form
        }
        .frame(width: mode == .new ? 880 : 560, height: mode == .new ? 520 : 250)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set Up Mochi Sync").font(.title2.bold())
            Text("Sync runs on a free Supabase project that is yours alone. Audio never leaves this Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(working)

            if mode == .code {
                TextField("mochi-server:…", text: $code)
                Text("Find it on your other Mac: Settings, Account, Copy Server Code.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Form {
                    // Name and short name share a row so the token stays in view in a short window.
                    LabeledContent("Your name") {
                        HStack {
                            TextField("Your name", text: $name).labelsHidden()
                            TextField("Called", text: $short, prompt: Text(name.split(separator: " ").first.map(String.init) ?? "Called"))
                                .labelsHidden().frame(width: 90)
                        }
                    }
                    TextField("Your email", text: $email, prompt: Text("The one you use for Supabase"))
                    TextField("Your work, in a few words", text: $about, prompt: Text("Optional, for the summaries"))
                    LabeledContent {
                        HStack {
                            SecureField("sbp_…", text: $token).frame(width: 180)
                            Button("Find Projects") { Task { await findProjects() } }
                                .disabled(token.isEmpty || working)
                        }
                    } label: {
                        Text("Supabase access token")
                        HStack(spacing: 4) {
                            Link("Make an empty project", destination: URL(string: "https://supabase.com/dashboard/new")!)
                            Text("then")
                            Link("create a token", destination: URL(string: "https://supabase.com/dashboard/account/tokens")!)
                        }
                        .font(.caption)
                    }
                    if let projects {
                        Picker("Project", selection: $picked) {
                            Text("Choose…").tag(String?.none)
                            ForEach(projects) { p in
                                Text(p.ready ? "\(p.name) (\(p.region))" : "\(p.name), still starting").tag(Optional(p.id))
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .disabled(working)
                .frame(maxHeight: .infinity)
            }

            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        Label(s, systemImage: i < steps.count - 1 || !working ? "checkmark.circle.fill" : "circle.dotted")
                            .foregroundStyle(i < steps.count - 1 || !working ? .green : .secondary)
                            .font(.callout)
                    }
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }

            HStack {
                if mode == .new { Text("The token is used once and not kept.").font(.caption).foregroundStyle(.tertiary) }
                Spacer()
                // Once a server is in use, closing keeps it: Close, not Cancel.
                Button(connected ? "Close" : "Cancel") { dismiss() }.disabled(working)
                Button(mode == .code ? "Connect" : (working ? "Setting Up…" : "Set Up")) { Task { await go() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || (mode == .code ? code.isEmpty
                        : (picked == nil || !email.contains("@") || name.trimmingCharacters(in: .whitespaces).isEmpty)))
            }
        }
        .padding(24)
        .frame(width: 560)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func findProjects() async {
        problem = nil
        working = true
        defer { working = false }
        do {
            let list = try await ServerSetup(token: token.trimmingCharacters(in: .whitespacesAndNewlines)).projects()
            projects = list
            if list.isEmpty { problem = "No projects in that account yet. Make an empty one first." }
            if list.count == 1, list[0].ready { picked = list[0].id }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func go() async {
        problem = nil
        if mode == .code {
            guard let setup = MochiServer.parse(code) else { problem = "That is not a server code. It starts with mochi-server:"; return }
            await finish(setup)
            return
        }
        guard let ref = picked else { return }
        working = true
        steps = []
        let owner = MochiServer.Setup(url: "", key: "", email: email.trimmingCharacters(in: .whitespaces).lowercased(),
                                      name: name.trimmingCharacters(in: .whitespaces),
                                      short: short.trimmingCharacters(in: .whitespaces), about: about.trimmingCharacters(in: .whitespaces))
        do {
            let setup = try await ServerSetup(token: token.trimmingCharacters(in: .whitespacesAndNewlines))
                .run(on: ref, owner: owner) { steps.append($0) }
            token = ""
            working = false
            MochiServer.setProfile(name: owner.name, short: owner.short, about: owner.about)
            await finish(setup)
        } catch {
            working = false
            problem = error.localizedDescription
        }
    }

    /// Uses the server and emails the sign-in link.
    private func finish(_ setup: MochiServer.Setup) async {
        await model.useServer(setup)
        connected = true
        do {
            try await Account.shared.sendLink(to: setup.email)
        } catch {
            let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            problem = "The server is ready, but the sign-in email did not go out (\(reason)). Close, then try Send Sign-in Link in Settings."
        }
        if problem == nil { dismiss() }
    }
}

/// The people Mochi knows by voice, with a way to forget one.
struct VoicesSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let voices = model.knownVoices().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        SwiftUI.Section {
            if voices.isEmpty {
                Text("None yet. Click a speaker's label in a transcript to name them.")
                    .foregroundStyle(.secondary)
            }
            ForEach(voices) { voice in
                LabeledContent {
                    Button("Forget", role: .destructive) { model.forgetVoice(voice.id) }
                        .buttonStyle(.borderless)
                } label: {
                    Text(voice.name)
                    Text(voice.prints.isEmpty ? "Name only" : (voice.prints.count == 1 ? "From 1 call" : "From \(voice.prints.count) calls"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Voices")
        } footer: {
            Text("Mochi recognises these people on later calls and labels their lines. Voiceprints stay on this Mac and are never synced; only the names in transcripts are.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
