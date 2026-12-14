import MochiKit
import SwiftUI
import UIKit

/// A call's notes like Gemini's, as on the Mac: Quick Notes (the gist, topics, next steps) or Full
/// Notes (summary, decisions, next steps, details whose times open the transcript at that moment).
struct PhoneNotesView: View {
    enum Mode { case quick, full }

    @Environment(PhoneModel.self) private var model
    let call: Call
    let mode: Mode
    var seek: (Double) -> Void = { _ in }

    var body: some View {
        if let s = model.summary(call.id) {
            VStack(alignment: .leading, spacing: 22) {
                switch mode {
                case .quick: quick(s)
                case .full: full(s)
                }
                Text("Written by \(s.provider). Check the notes before you send them.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        } else {
            Text(model.processing.contains(call.id) ? "The notes are written once the transcript is ready."
                 : "No notes yet. Your Mac writes them after the call.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func quick(_ s: Summary) -> some View {
        Text(s.text).font(.body.weight(.medium)).textSelection(.enabled)
        ForEach(s.topics, id: \.self) { t in
            VStack(alignment: .leading, spacing: 6) {
                Text(t.title).font(.headline)
                ForEach(t.points, id: \.self) { PhoneBullet(text: Text($0)) }
            }
            .textSelection(.enabled)
        }
        nextSteps(s)
        if let suggestions = s.suggestions {
            PhoneSuggestedTasks(callID: call.id, suggestions: suggestions)
        }
    }

    @ViewBuilder private func full(_ s: Summary) -> some View {
        section("Summary") {
            Text(s.text).font(.body.weight(.medium))
            ForEach(s.topics, id: \.self) { t in
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.subheadline.weight(.semibold))
                    Text(t.lead).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .textSelection(.enabled)
        if let decisions = s.decisions, !decisions.isEmpty {
            section("Decisions") {
                decisionGroup(decisions.filter(\.agreed), label: "Agreed", tint: .green)
                decisionGroup(decisions.filter { !$0.agreed }, label: "Needs Further Discussion", tint: .yellow)
            }
            .textSelection(.enabled)
        }
        nextSteps(s)
        if let details = s.details, !details.isEmpty {
            section("Details") {
                ForEach(Array(details.enumerated()), id: \.offset) { i, topic in
                    if i > 0 { Divider() }
                    Text(detailText(topic))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.openURL, OpenURLAction { url in
                            guard url.scheme == "mochi-seek", let t = Double(url.host() ?? "") else { return .systemAction }
                            seek(t)
                            return .handled
                        })
                }
            }
        } else if !s.hasFullNotes {
            Text("These notes were written before Mochi had decisions and timestamped details. Write them again on your Mac to add them.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func nextSteps(_ s: Summary) -> some View {
        let steps = s.steps
        if !steps.isEmpty {
            section("Next Steps") {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    PhoneNextStepRow(step: step) { model.toggleNextStep(call.id, i) }
                }
            }
        }
    }

    @ViewBuilder private func decisionGroup(_ list: [Summary.Decision], label: String, tint: Color) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(tint.opacity(0.22), in: .rect(cornerRadius: 5))
                ForEach(list, id: \.self) { d in
                    PhoneBullet(text: Text("\(Text(d.title).fontWeight(.semibold))  \(d.detail)"))
                }
            }
        }
    }

    /// "Title: sentence (00:02:23)." with the times as links into the transcript.
    private func detailText(_ topic: Summary.DetailTopic) -> AttributedString {
        var out = AttributedString(topic.title + ":")
        out.inlinePresentationIntent = .stronglyEmphasized
        for line in topic.lines {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard let at = line.at else {
                out += AttributedString(" " + text)
                continue
            }
            let sentence = String(text.reversed().drop { ".!?".contains($0) }.reversed())
            let stop = text.count > sentence.count ? String(text.suffix(text.count - sentence.count)) : "."
            var link = AttributedString(TranscriptText.stamp(at))
            link.link = URL(string: "mochi-seek://\(Int(at))")
            out += AttributedString(" " + sentence + " (") + link + AttributedString(")" + stop)
        }
        return out
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            content()
        }
    }
}

private struct PhoneBullet: View {
    let text: Text
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(.tertiary)
            text.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A next step: a checkbox, the owner as a chip (his own in the accent colour), the step.
struct PhoneNextStepRow: View {
    let step: Summary.NextStep
    let toggle: () -> Void

    var body: some View {
        let mine = Summary.ownNames.contains(step.owner)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: toggle) {
                Image(systemName: step.done ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(step.done ? Color.accentColor : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(step.done ? "Done" : "Not done")
            VStack(alignment: .leading, spacing: 3) {
                if !step.owner.isEmpty {
                    Text(step.owner)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(mine ? Color.accentColor : Color.primary.opacity(0.75))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background((mine ? Color.accentColor : Color.secondary).opacity(0.14), in: .capsule)
                }
                if !step.title.isEmpty { Text(step.title).font(.subheadline.weight(.semibold)) }
                if !step.detail.isEmpty {
                    Text(step.detail).font(.subheadline)
                        .foregroundStyle(step.title.isEmpty ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .strikethrough(step.done, color: .secondary)
            .opacity(step.done ? 0.55 : 1)
        }
    }
}

/// The notes as an A4 PDF file in the temporary folder, for the share sheet.
enum PhoneNotesPDF {
    @MainActor
    static func file(_ summary: Summary, call: Call, full: Bool) -> URL? {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let formatter = UISimpleTextPrintFormatter(attributedText: NotesDocument.attributed(summary, call: call, full: full))
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.setValue(page, forKey: "paperRect")
        renderer.setValue(page.insetBy(dx: 48, dy: 48), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for i in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Mochi Notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(NotesDocument.fileName(call: call, full: full) + ".pdf")
        do { try (data as Data).write(to: url) } catch { return nil }
        return url
    }
}
