import AppKit
import MochiKit
import SwiftUI

/// The board itself, shared by the live window and the call's Board tab. All text is plain text
/// (never Markdown or links: it comes from the call). `edit`: nil makes it read-only.
struct BoardContent: View {
    let board: LiveBoard
    var edit: BoardEdits?
    let onTask: (LiveBoard.Action) -> Void

    struct BoardEdits {
        var toggleDone: (String) -> Void
        var dismiss: (String) -> Void
        var togglePin: (String) -> Void
        var toggleBrief: () -> Void = {}
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let brief = board.brief, !brief.isEmpty { briefSection(brief) }
            if !board.now.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Right Now").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(verbatim: board.now).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !board.questions.isEmpty { questions }
            if !board.actions.isEmpty { actionsList }
            if !board.topics.isEmpty { topics }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.headline)
    }

    private var questions: some View {
        VStack(alignment: .leading, spacing: 6) {
            header("Ask Next")
            ForEach(board.questions) { q in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "questionmark.bubble").foregroundStyle(.tint)
                    Text(verbatim: q.text).font(.body).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let edit {
                        Button { edit.togglePin(q.id) } label: {
                            Image(systemName: q.pinned ? "pin.fill" : "pin").foregroundStyle(q.pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                        .buttonStyle(.borderless)
                        .help(q.pinned ? "Unpin: Claude may replace it" : "Pin: Claude keeps it as it is")
                        .accessibilityLabel(q.pinned ? "Unpin question" : "Pin question")
                        dismissButton(q.id, edit)
                    }
                }
                .padding(10)
                .background(.quinary, in: .rect(cornerRadius: 10))
            }
        }
    }

    /// His own first, then the others; past 8 open ones of others, the older fold under More
    /// (never deleted).
    @State private var showAll = false
    private var actionsList: some View {
        let mine = board.actions.filter(\.mine)
        let others = board.actions.filter { !$0.mine }
        let open = others.filter { !$0.done && $0.taskID == nil }
        let folded = Set(open.count > 8 ? open.prefix(open.count - 8).map(\.id) : [])
        let shown = mine + others.filter { showAll || !folded.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            header("Actions")
            ForEach(shown) { a in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let edit {
                        Button { edit.toggleDone(a.id) } label: {
                            Image(systemName: a.done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(a.done ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(a.done ? "Mark as not done" : "Mark as done")
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: a.text).strikethrough(a.done, color: .secondary)
                            .foregroundStyle(a.done ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !a.owner.isEmpty {
                            Text(verbatim: a.mine ? "You" : a.owner).font(.caption)
                                .foregroundStyle(a.mine ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                    }
                    Spacer(minLength: 4)
                    if a.taskID != nil {
                        Image(systemName: "checklist").foregroundStyle(.secondary).help("Added to Tasks")
                    } else {
                        Button { onTask(a) } label: { Image(systemName: "plus.circle") }
                            .buttonStyle(.borderless)
                            .help("Add to Tasks")
                            .accessibilityLabel("Add to Tasks")
                    }
                    if let edit { dismissButton(a.id, edit) }
                }
                .padding(.vertical, 4)
            }
            if !folded.isEmpty {
                Button(showAll ? "Show Fewer" : "\(folded.count) More") { withAnimation(.snappy) { showAll.toggle() } }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var topics: some View {
        VStack(alignment: .leading, spacing: 10) {
            header("Topics So Far")
            ForEach(board.topics) { t in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: t.title).font(.body.weight(.semibold))
                        if t.decision {
                            Label("Decided", systemImage: "checkmark.seal.fill").labelStyle(.titleAndIcon)
                                .font(.caption).foregroundStyle(.green)
                        }
                        Spacer(minLength: 4)
                        if let edit { dismissButton(t.id, edit) }
                    }
                    ForEach(Array(t.points.enumerated()), id: \.offset) { _, p in
                        Text(verbatim: p).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    /// "Before this call": at the top, there before anyone speaks; folds away. Read-only on the
    /// call's page (folding there is for that view only).
    @State private var briefFolded: Bool?
    private func briefSection(_ brief: LiveBoard.Brief) -> some View {
        let folded = edit != nil ? brief.collapsed : (briefFolded ?? false)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) { if let edit { edit.toggleBrief() } else { briefFolded = !folded } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(folded ? 0 : 90)).foregroundStyle(.secondary)
                    Text("Before This Call").font(.headline)
                    Spacer()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(folded ? "Show the brief before this call" : "Hide the brief before this call")
            if !folded {
                briefPart("On the Call", brief.who, symbol: "person")
                briefPart("Last Time", brief.lastTime, symbol: "clock.arrow.circlepath")
                briefPart("Still Open", brief.open, symbol: "circle.dashed")
                briefPart("Worth Asking", brief.ask, symbol: "questionmark.bubble")
            }
        }
        .padding(12)
        .background(.quinary, in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private func briefPart(_ title: String, _ lines: [LiveBoard.Brief.Line], symbol: String) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(lines) { l in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol).font(.caption).foregroundStyle(.secondary).frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: l.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                            if !l.owner.isEmpty {
                                let mine = Summary.ownNames.contains(l.owner)
                                Text(verbatim: mine ? "You" : l.owner).font(.caption)
                                    .foregroundStyle(mine ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            }
                        }
                        Spacer(minLength: 4)
                        if let edit { dismissButton(l.id, edit) }
                    }
                }
            }
        }
    }

    private func dismissButton(_ id: String, _ edit: BoardEdits) -> some View {
        Button { withAnimation(.snappy) { edit.dismiss(id) } } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .help("Dismiss: Claude will not bring it back")
            .accessibilityLabel("Dismiss")
    }
}

/// The live board window during a call.
struct BoardWindowView: View {
    @Environment(AppModel.self) private var model
    let controller: LiveBoardController

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    if controller.board.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "rectangle.3.group").font(.largeTitle).foregroundStyle(.tertiary)
                            Text(controller.briefing ? "Reading the invite and earlier calls…" : "The board fills in as the call goes on.")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        BoardContent(board: controller.board,
                                     edit: .init(toggleDone: { controller.toggleDone($0) },
                                                 dismiss: { controller.dismiss($0) },
                                                 togglePin: { controller.togglePin($0) },
                                                 toggleBrief: { controller.toggleBrief() }),
                                     onTask: { model.makeTask(from: $0, callID: controller.callID) })
                    }
                }
                .padding(18)
            }
            Divider()
            TimelineView(.periodic(from: .now, by: 5)) { context in
                Text(verbatim: statusLine(at: context.date))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .frame(minWidth: 320, idealWidth: 400, minHeight: 360, idealHeight: 620)
    }

    private func statusLine(at now: Date) -> String {
        if controller.stopped { return "The call has ended. The board is on the call's page." }
        switch controller.status {
        case .waiting: return "Waiting for more of the call"
        case .updating: return "Updating…"
        case .paused(let why): return why
        case .updated(let at):
            let s = max(0, Int(now.timeIntervalSince(at)))
            return s < 60 ? "Updated \(s) s ago" : "Updated \(s / 60) min ago"
        }
    }
}

/// Opens the live board as a normal window (resizable, movable to another screen) without
/// taking focus from the call.
@MainActor
final class BoardWindowController {
    static let shared = BoardWindowController()
    private var window: NSPanel?
    private var showing: String?
    /// The board shown, also after its call ended (edits and tasks keep going through it).
    private(set) var current: LiveBoardController?

    /// A new call started: an open board window shows its board.
    func follow(_ controller: LiveBoardController, model: AppModel) {
        guard let window, window.isVisible else { return }
        show(controller, model: model)
    }

    func show(_ controller: LiveBoardController, model: AppModel) {
        if let window, showing == controller.callID {
            window.orderFrontRegardless()
            return
        }
        let host = NSHostingController(rootView: BoardWindowView(controller: controller).environment(model))
        // A panel that never activates Mochi: ticking or pinning keeps the call app in front.
        let w = window ?? NSPanel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 620),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        w.contentViewController = host
        w.title = "Live Board"
        w.isFloatingPanel = false
        w.hidesOnDeactivate = false
        w.becomesKeyOnlyIfNeeded = true
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("LiveBoard")
        if window == nil { w.setContentSize(NSSize(width: 400, height: 620)); w.center() }
        // Asked of the window server; whether screen sharing honours it is not something Mochi promises.
        w.sharingType = .none
        window = w
        showing = controller.callID
        current = controller
        // In front, but the call app keeps focus: no activate, no key window.
        w.orderFrontRegardless()
    }
}
