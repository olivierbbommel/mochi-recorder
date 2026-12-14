import MochiKit
import SwiftUI

struct CallsView: View {
    @Environment(AppModel.self) private var model
    let project: Project?
    @State private var search = ""

    private var calls: [Call] {
        model.calls.filter { call in
            (project == nil || call.projectID == project?.id) &&
            (search.isEmpty || call.title.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            List(selection: $model.selectedCallID) {
                ForEach(groups, id: \.0) { group in
                    SwiftUI.Section(group.0) {
                        ForEach(group.1) { call in CallRow(call: call).tag(call.id) }
                    }
                }
            }
            .listStyle(.inset)
            .safeAreaInset(edge: .top, spacing: 0) {
                TextField("Search Calls", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .frame(width: 290)
            .overlay {
                if model.calls.isEmpty {
                    Text("No calls yet").foregroundStyle(.tertiary)
                }
            }
            Divider().ignoresSafeArea()
            Group {
            if let call = model.call(model.selectedCallID) {
                CallDetail(call: call).id(call.id)
            } else if model.calls.isEmpty {
                ContentUnavailableView("No calls yet", systemImage: "phone",
                    description: Text("Press Start Recording on Today, or accept the prompt when a call app starts using your mic."))
            } else {
                ContentUnavailableView("Select a call", systemImage: "phone")
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(project?.name ?? "Calls")
        .navigationSubtitle("\(calls.count) recorded")
    }

    private var groups: [(String, [Call])] {
        var out: [(String, [Call])] = []
        for call in calls {
            let key = call.startedAt.dayGroup
            if let i = out.firstIndex(where: { $0.0 == key }) { out[i].1.append(call) } else { out.append((key, [call])) }
        }
        return out
    }
}

struct CallRow: View {
    @Environment(AppModel.self) private var model
    let call: Call

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                ProjectDot(project: model.project(call.projectID))
                Text(call.title).font(.body.weight(.medium)).lineLimit(1)
                Spacer()
                // The group header already says the day; the row says the time.
                Text(call.startedAt.formatted(.dateTime.hour().minute()))
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(secondLine).font(.subheadline).foregroundStyle(.secondary).padding(.leading, 16).lineLimit(1)
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Rename") { model.selectedCallID = call.id; model.renamingCallID = call.id }
            Button("Copy Transcript") { model.copyTranscript(call.id) }
            Menu("Set Project") {
                ForEach(model.projects) { p in Button(p.name) { model.setProject(call.id, p) } }
                Divider()
                Button("None") { model.setProject(call.id, nil) }
            }
            Button("Show Recording in Finder") { model.showInFinder(call.id) }
            Divider()
            Button("Delete…", role: .destructive) { confirmDelete() }
        }
    }

    private var secondLine: String {
        switch call.status {
        case .recording: return "Recording…"
        case .transcribing: return "Transcribing…"
        case .failed: return "Transcript failed"
        case .ready:
            var parts = [TranscriptText.duration(call.duration)]
            if let app = call.appName { parts.append(app) }
            if call.micOnly { parts.append("Mic only") }
            return parts.joined(separator: " · ")
        }
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = "Delete this call?"
        alert.informativeText = "The recording, transcript and notes move to the Trash."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { model.delete(call.id) }
    }
}

struct CallDetail: View {
    @Environment(AppModel.self) private var model
    let call: Call
    /// 0 Transcript, 1 Quick Notes, 2 Full Notes (like Gemini's notes tabs).
    @State private var tab = CallDetail.startTab
    /// Set once the tab was picked for this call, so new summaries do not move him off the transcript.
    @State private var tabPicked = ProcessInfo.processInfo.environment["MOCHI_TAB"] != nil
    /// The transcript turn a timestamp in the Full Notes jumped to.
    @State private var highlight: UUID?
    @State private var scrollTarget: UUID?
    @State private var title = ""
    @State private var editingTitle = ProcessInfo.processInfo.environment["MOCHI_RENAME_CALL"] != nil
    @State private var hoveringTitle = false
    @FocusState private var titleFocused: Bool
    @State private var notes = ""
    /// The notes as they are on disk, so typing does not re-read the file on every key.
    @State private var savedNotes = ""
    /// Stamps the call (and queues its sync) once typing pauses, not on every key.
    @State private var touchLater: Task<Void, Never>?
    @FocusState private var notesFocused: Bool

    static var startTab: Int {
        switch ProcessInfo.processInfo.environment["MOCHI_TAB"] {
        case "summary", "quick": 1
        case "full": 2
        case "board": 3
        default: 0
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                // Click the title to rename it, like a Finder name: Return or clicking away
                // saves (and syncs), Esc cancels.
                if editingTitle {
                    TextField("Title", text: $title, axis: .vertical)
                        .font(.title.bold())
                        .textFieldStyle(.plain)
                        .lineLimit(1...3)
                        .focused($titleFocused)
                        .onSubmit { commitTitle() }
                        .onExitCommand { editingTitle = false }   // Esc cancels the rename
                        .onChange(of: titleFocused) { old, new in if old && !new && editingTitle { commitTitle() } }
                        .task {
                            // Focus once the field is on screen: setting it in the same tick is ignored.
                            if title.isEmpty { title = call.title }
                            try? await Task.sleep(for: .milliseconds(60))
                            titleFocused = true
                        }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(call.title).font(.title.bold())
                        Image(systemName: "pencil")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .opacity(hoveringTitle ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .onHover { hoveringTitle = $0 }
                    .onTapGesture { startRename() }
                    .help("Click to rename")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Renames the call")
                }
                HStack(spacing: 10) {
                    Text(call.startedAt.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()))
                        .lineLimit(1)
                    Text(TranscriptText.duration(call.duration))
                    if let app = call.appName { Text(app) }
                    if model.isRemote(call), let device = call.device {
                        Label("Recorded on \(device)", systemImage: "laptopcomputer").labelStyle(.titleAndIcon)
                    }
                    ProjectTag(project: model.project(call.projectID)) { model.setProject(call.id, $0) }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                Divider().padding(.vertical, 12)

                switch tab {
                case 1: quickNotesTab
                case 2: fullNotesTab
                case 3: boardTab
                default: transcriptTab
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: scrollTarget) { _, target in
            guard let target else { return }
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .center) }
            scrollTarget = nil
        }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: Binding(get: { tab }, set: { tab = $0; tabPicked = true })) {
                    Text("Quick Notes").tag(1)
                    Text("Full Notes").tag(2)
                    Text("Transcript").tag(0)
                    if savedBoard != nil || model.session?.board?.callID == call.id { Text("Board").tag(3) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if tab != 0, let summary = model.summary(call.id) {
                ToolbarItem(placement: .primaryAction) {
                    NotesExportMenu(summary: summary, call: call, full: tab == 2)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Rename") { startRename() }
                    Button("Show Recording in Finder") { model.showInFinder(call.id) }
                        .disabled(model.isRemote(call))
                    Button("Transcribe Again") { model.finishTranscript(call.id, offset: 0) }
                        .disabled(model.isRemote(call))
                } label: { Label("More Actions", systemImage: "ellipsis") }
            }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .primaryAction) {
                CopyButton(title: "Copy Transcript") { model.copyTranscript(call.id) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
        }
        .onAppear { loadNotes(); renameIfAsked(); pickTab(); loadBoard() }
        .onChange(of: model.boardVersion) { _, _ in loadBoard() }
        .onChange(of: call.id) { _, _ in loadBoard() }
        .onChange(of: model.renamingCallID) { _, _ in renameIfAsked() }
        .onDisappear {
            if touchLater != nil { touchLater?.cancel(); touchLater = nil; model.touch(call.id) }
        }
        // Notes edited on the other Mac arrive by sync: take them in unless you are typing here.
        .onChange(of: call.updatedAt) { _, _ in
            if !notesFocused && touchLater == nil { loadNotes() }
        }
    }

    /// Calls with notes open on the Quick Notes, like Gemini's; the rest on the transcript.
    private func pickTab() {
        guard !tabPicked else { return }
        tabPicked = true
        tab = model.summary(call.id) == nil ? 0 : 1
    }

    /// A timestamp in the notes: show that moment in the transcript.
    private func seek(_ seconds: Double) {
        let turns = TranscriptText.turns(model.transcript(call.id))
        guard let turn = turns.last(where: { $0.start <= seconds + 1 }) ?? turns.first else { return }
        tab = 0
        tabPicked = true
        highlight = turn.id
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            scrollTarget = turn.id
            try? await Task.sleep(for: .seconds(2.5))
            if highlight == turn.id { highlight = nil }
        }
    }

    /// "Rename" from the list's right-click menu.
    private func renameIfAsked() {
        guard model.renamingCallID == call.id else { return }
        model.renamingCallID = nil
        startRename()
    }

    private func startRename() {
        title = call.title
        editingTitle = true
    }

    private func commitTitle() {
        let t = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, t != call.title { model.rename(call.id, to: t) }
        editingTitle = false
    }

    private func loadNotes() {
        savedNotes = model.storage.notes(for: call.id)
        notes = savedNotes
    }

    /// The call's live board, if it had one: read-only, except making tasks from its actions.
    /// Live, the controller's; afterwards read from board.json once per change (boardVersion).
    private var savedBoard: LiveBoard? {
        if let live = model.boardController(call.id) { return live.board }
        return boardCache.version == model.boardVersion && boardCache.id == call.id ? boardCache.board : nil
    }
    @State private var boardCache: (id: String, version: Int, board: LiveBoard?) = ("", -1, nil)

    private func loadBoard() {
        let board = LiveBoard.load(from: model.storage.folder(for: call.id)).flatMap { $0.isEmpty ? nil : $0 }
        boardCache = (call.id, model.boardVersion, board)
    }

    @ViewBuilder private var boardTab: some View {
        if let board = savedBoard, !board.isEmpty {
            BoardContent(board: board, edit: nil) { model.makeTask(from: $0, callID: call.id) }
        } else {
            Text("Nothing on the board yet.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var transcriptTab: some View {
        let _ = model.transcriptVersion
        let segments = model.transcript(call.id)
        if model.refining.contains(call.id) && !segments.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Polishing the transcript. You can copy it already.").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.bottom, 4)
        } else if model.refining.contains(call.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Writing the transcript.").foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)
        }
        if call.status == .failed {
            Banner(text: "The transcript could not be finished: \(call.failure ?? "unknown error"). The recording is saved.",
                   actionTitle: "Try Again") { model.finishTranscript(call.id, offset: 0) }
        }
        if segments.isEmpty && call.status == .ready && !model.refining.contains(call.id) {
            Text("No speech was heard in this recording.").foregroundStyle(.secondary)
        }
        voicesRow(segments)
        // Voices told apart but none named yet: say that a label can be clicked.
        if !model.refining.contains(call.id), segments.contains(where: { $0.speaker == .them && $0.speakerID != nil && $0.name == nil }) {
            TipView(.nameVoice).padding(.bottom, 4)
        }
        TranscriptView(segments: segments, call: call, onRenameThem: { model.setThemName(call.id, $0) }, highlight: highlight)
    }

    /// Calls from before Mochi told voices apart: offer to do it now (needs the audio on this Mac).
    @ViewBuilder private func voicesRow(_ segments: [Segment]) -> some View {
        let _ = model.voicesVersion
        if model.findingSpeakers.contains(call.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Telling the voices apart.").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.bottom, 4)
        } else if TranscriptText.isInPerson(call) {
            RoomVoices(call: call, segments: segments)
        } else if call.status == .ready, !call.micOnly, !model.refining.contains(call.id),
                  model.speakers(call.id) == nil, segments.contains(where: { $0.speaker == .them }),
                  model.storage.track("them", of: call.id) != nil {
            Button {
                model.findSpeakers(call.id)
            } label: {
                Label("Tell the Voices Apart", systemImage: "person.2.wave.2")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Give each person on the other side their own label. Takes a few seconds.")
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder private var quickNotesTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            SummarySection(call: call, mode: .quick, seek: seek)
            Divider()
            notesEditor
        }
        .frame(maxWidth: 700, alignment: .leading)
    }

    @ViewBuilder private var fullNotesTab: some View {
        SummarySection(call: call, mode: .full, seek: seek)
            .frame(maxWidth: 700, alignment: .leading)
    }

    @ViewBuilder private var notesEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your Notes").font(.headline).foregroundStyle(.secondary)
            TextEditor(text: $notes)
                .focused($notesFocused)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 300)
                .onChange(of: notes) { _, text in
                    // Loading the notes on appear is not an edit: no save, no newer timestamp.
                    guard text != savedNotes else { return }
                    savedNotes = text
                    try? model.storage.saveNotes(text, for: call.id)
                    touchLater?.cancel()
                    let id = call.id
                    touchLater = Task {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }
                        touchLater = nil
                        model.touch(id)
                    }
                }
            Text("Notes sync to your other Mac with the call.").font(.caption2).foregroundStyle(.tertiary)
        }
    }
}


/// A call's notes in the shape of Gemini's: Quick Notes (the gist, topics, next steps) or Full Notes
/// (summary, decisions, next steps, details with times that open the transcript at that moment).
struct SummarySection: View {
    enum Mode { case quick, full }

    @Environment(AppModel.self) private var model
    let call: Call
    var mode: Mode = .quick
    var seek: (Double) -> Void = { _ in }

    var body: some View {
        let _ = model.summaryVersion
        VStack(alignment: .leading, spacing: 24) {
            if model.summarizing.contains(call.id), model.summary(call.id)?.looksBroken == true {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Writing the notes again…").foregroundStyle(.secondary)
                }
            } else if let summary = model.summary(call.id), summary.looksBroken {
                // Broken notes (empty overview, the model's JSON in the text) say so, not a blank page.
                Banner(text: model.summaryErrors[call.id].map { "The notes could not be written: \($0)" }
                           ?? "These notes came back incomplete from Claude.",
                       actionTitle: "Write Again") { model.summarize(call.id) }
            } else if let summary = model.summary(call.id) {
                switch mode {
                case .quick: quick(summary)
                case .full: full(summary)
                }
                footer(summary)
            } else if model.summarizing.contains(call.id) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Writing the notes…").foregroundStyle(.secondary)
                }
            } else if let error = model.summaryErrors[call.id] {
                Banner(text: "The notes could not be written: \(error)", actionTitle: "Try Again") { model.summarize(call.id) }
            } else if call.status == .transcribing {
                Text("The notes are written once the transcript is finished.").foregroundStyle(.secondary)
            } else if !model.summariesOn {
                Text("Summaries are off. Turn them on in Settings.").foregroundStyle(.secondary)
            } else if !Summarizer.canSummarize {
                // No key yet: say what notes need instead of a button that can only fail.
                VStack(alignment: .leading, spacing: 8) {
                    Text(Summarizer.source == .subscription
                         ? "Notes are set to use your Claude subscription, but Claude Code is not installed on this Mac. Install it and sign in once, or add a Claude API key under Summaries in Settings instead."
                         : "Mochi writes notes, decisions and next steps after each call with your Claude API key or your Claude subscription. Set it up under Summaries in Settings.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    SettingsLink { Text("Open Settings") }.buttonStyle(.bordered)
                }
            } else {
                Button { model.summarize(call.id) } label: { Label("Write Notes", systemImage: "sparkles") }
                    .buttonStyle(.bordered)
            }
        }
    }

    // MARK: Quick Notes

    @ViewBuilder private func quick(_ summary: Summary) -> some View {
        Text(summary.text)
            .font(.system(size: 15, weight: .medium))
            .lineSpacing(4)
            .textSelection(.enabled)
        if !summary.topics.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(summary.topics, id: \.self) { topic in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(topic.title).font(.headline)
                        ForEach(topic.points, id: \.self) { Bullet(text: $0) }
                    }
                }
            }
            .textSelection(.enabled)
        }
        nextSteps(summary)
        if let suggestions = summary.suggestions {
            SuggestedTasksCard(callID: call.id, suggestions: suggestions)
        }
    }

    // MARK: Full Notes

    @ViewBuilder private func full(_ summary: Summary) -> some View {
        NotesSection(title: "Summary") {
            Text(summary.text).font(.system(size: 14, weight: .medium)).lineSpacing(3)
            ForEach(summary.topics, id: \.self) { topic in
                VStack(alignment: .leading, spacing: 3) {
                    Text(topic.title).font(.system(size: 14, weight: .semibold))
                    Text(topic.lead).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3)
                }
            }
        }
        .textSelection(.enabled)
        if let decisions = summary.decisions, !decisions.isEmpty {
            NotesSection(title: "Decisions") {
                decisionGroup(decisions.filter(\.agreed), label: "Agreed", tint: .green)
                decisionGroup(decisions.filter { !$0.agreed }, label: "Needs Further Discussion", tint: .yellow)
            }
            .textSelection(.enabled)
        }
        nextSteps(summary)
        if let details = summary.details, !details.isEmpty {
            NotesSection(title: "Details") {
                ForEach(Array(details.enumerated()), id: \.offset) { i, topic in
                    if i > 0 { Divider() }
                    Text(detailText(topic))
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.openURL, OpenURLAction { url in
                            guard url.scheme == "mochi-seek", let t = Double(url.host() ?? "") else { return .systemAction }
                            seek(t)
                            return .handled
                        })
                }
            }
            .textSelection(.enabled)
        } else if !summary.hasFullNotes {
            Text("These notes were written before Mochi had decisions and timestamped details. Write Again adds them.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func decisionGroup(_ list: [Summary.Decision], label: String, tint: Color) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(tint.opacity(0.22), in: .rect(cornerRadius: 5))
                ForEach(list, id: \.self) { d in
                    Bullet(text: Text("\(Text(d.title).fontWeight(.semibold))  \(d.detail)"))
                }
            }
        }
    }

    /// "Title: sentence (00:02:23). Sentence (00:03:12)." with the times as links into the transcript.
    private func detailText(_ topic: Summary.DetailTopic) -> AttributedString {
        var out = AttributedString(topic.title + ":")
        out.inlinePresentationIntent = .stronglyEmphasized
        for line in topic.lines {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard let at = line.at else {
                out += AttributedString(" " + text)
                continue
            }
            // The time goes before the sentence's full stop, as in Gemini's notes.
            let sentence = String(text.reversed().drop { ".!?".contains($0) }.reversed())
            let stop = text.count > sentence.count ? String(text.suffix(text.count - sentence.count)) : "."
            var link = AttributedString(TranscriptText.stamp(at))
            link.link = URL(string: "mochi-seek://\(Int(at))")
            out += AttributedString(" " + sentence + " (") + link + AttributedString(")" + stop)
        }
        return out
    }

    // MARK: Shared

    @ViewBuilder private func nextSteps(_ summary: Summary) -> some View {
        let steps = summary.steps
        if !steps.isEmpty {
            NotesSection(title: "Next Steps") {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    NextStepRow(step: step) { model.toggleNextStep(call.id, i) }
                }
            }
        }
    }

    @ViewBuilder private func footer(_ summary: Summary) -> some View {
        HStack(spacing: 6) {
            Text("Written by \(summary.provider) at \(summary.writtenAt.formatted(.dateTime.hour().minute())). Check the notes before you send them.")
            Button("Write Again") { model.summarize(call.id) }
                .buttonStyle(.link)
                .disabled(model.summarizing.contains(call.id))
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
    }

    private struct NotesSection<Content: View>: View {
        let title: String
        @ViewBuilder let content: Content
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title3.weight(.semibold))
                content
            }
        }
    }
}

/// "•  text", wrapping under the text.
private struct Bullet: View {
    let text: Text
    init(text: String) { self.text = Text(text) }
    init(text: Text) { self.text = text }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(.tertiary)
            text.font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A next step: a checkbox, the owner as a chip (his own in the accent colour), the step.
struct NextStepRow: View {
    let step: Summary.NextStep
    let toggle: () -> Void

    var body: some View {
        let mine = Summary.ownNames.contains(step.owner)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: toggle) {
                Image(systemName: step.done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(step.done ? Color.accentColor : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(step.done ? "Mark as not done" : "Mark as done")
            .accessibilityLabel(step.done ? "Done" : "Not done")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !step.owner.isEmpty {
                        Text(step.owner)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(mine ? Color.accentColor : Color.primary.opacity(0.75))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background((mine ? Color.accentColor : Color.secondary).opacity(0.14), in: .capsule)
                    }
                    if !step.title.isEmpty {
                        Text(step.title).font(.system(size: 14, weight: .semibold))
                    }
                }
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.system(size: 14))
                        .foregroundStyle(step.title.isEmpty ? .primary : .secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .strikethrough(step.done, color: .secondary)
            .opacity(step.done ? 0.55 : 1)
            .textSelection(.enabled)
        }
    }
}
