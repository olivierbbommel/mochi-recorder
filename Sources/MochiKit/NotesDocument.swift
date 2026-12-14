import Foundation
#if canImport(AppKit)
import AppKit
private typealias PFont = NSFont
private typealias PColor = NSColor
#elseif canImport(UIKit)
import UIKit
private typealias PFont = UIFont
private typealias PColor = UIColor
#endif

#if canImport(AppKit) || canImport(UIKit)
/// A call's notes laid out for print (a PDF to send to others), the same on Mac and iPhone:
/// always dark text on white, whatever the app's appearance.
public enum NotesDocument {
    /// "Call Oli, Memo, Katie (Quick Notes)", safe as a file name.
    public static func fileName(call: Call, full: Bool) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let title = call.title.replacingOccurrences(of: " / ", with: ", ")
            .components(separatedBy: bad).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "\(title.isEmpty ? "Call" : title) (\(full ? "Full Notes" : "Quick Notes"))"
    }

    public static func markdown(_ summary: Summary, call: Call, full: Bool) -> String {
        full ? summary.fullMarkdown(call: call) : summary.quickMarkdown(call: call)
    }

    public static func attributed(_ s: Summary, call: Call, full: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let ink = PColor(white: 0.1, alpha: 1)
        let grey = PColor(white: 0.42, alpha: 1)
        let accent = PColor(red: 0.10, green: 0.40, blue: 0.85, alpha: 1)

        func para(spacingBefore: CGFloat = 0, after: CGFloat = 4, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = spacingBefore
            p.paragraphSpacing = after
            p.lineHeightMultiple = 1.15
            p.headIndent = indent
            if indent > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent)] }
            return p
        }
        func add(_ text: String, size: CGFloat = 11, weight: PFont.Weight = .regular, color: PColor? = nil,
                 style: NSParagraphStyle? = nil, background: PColor? = nil) {
            var attrs: [NSAttributedString.Key: Any] = [.font: PFont.systemFont(ofSize: size, weight: weight),
                                                        .foregroundColor: color ?? ink]
            if let style { attrs[.paragraphStyle] = style }
            if let background { attrs[.backgroundColor] = background }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        func heading(_ text: String) { add(text + "\n", size: 14, weight: .semibold, style: para(spacingBefore: 14, after: 6)) }
        func bullet(_ bold: String?, _ text: String) {
            let style = para(after: 3, indent: 14)
            add("•\t", color: grey, style: style)
            if let bold, !bold.isEmpty { add(bold + (text.isEmpty ? "" : "  "), weight: .semibold, style: style) }
            add(text + "\n", style: style)
        }

        add(call.title + "\n", size: 20, weight: .bold, style: para(after: 4))
        add(TranscriptText.header(call) + "\n", size: 10, color: grey, style: para(after: 10))

        if full {
            heading("Summary")
            add(s.text + "\n", weight: .medium, style: para(after: 8))
            for t in s.topics where !t.lead.isEmpty {
                add(t.title + "\n", weight: .semibold, style: para(after: 1))
                add(t.lead + "\n", color: grey, style: para(after: 7))
            }
            if let decisions = s.decisions, !decisions.isEmpty {
                heading("Decisions")
                for (label, agreed) in [("Agreed", true), ("Needs further discussion", false)] {
                    let group = decisions.filter { $0.agreed == agreed }
                    guard !group.isEmpty else { continue }
                    add(label + "\n", size: 10.5, weight: .semibold, style: para(spacingBefore: 2, after: 4),
                        background: agreed ? PColor(red: 0.85, green: 0.95, blue: 0.86, alpha: 1)
                                           : PColor(red: 1, green: 0.95, blue: 0.75, alpha: 1))
                    for d in group { bullet(d.title, d.detail) }
                }
            }
        } else {
            add(s.text + "\n", size: 12, weight: .medium, style: para(after: 8))
            for t in s.topics {
                add(t.title + "\n", weight: .semibold, style: para(spacingBefore: 6, after: 3))
                for p in t.points { bullet(nil, p) }
            }
        }

        let steps = s.steps
        if !steps.isEmpty {
            heading("Next steps")
            for step in steps {
                let style = para(after: 4, indent: 16)
                add((step.done ? "☑" : "☐") + "\t", color: grey, style: style)
                if !step.owner.isEmpty { add("[\(step.owner)] ", weight: .semibold, style: style) }
                add(Summary.NextStep.line(step) + "\n", style: style)
            }
        }

        if full {
            if let details = s.details, !details.isEmpty {
                heading("Details")
                for d in details {
                    let style = para(after: 9)
                    add(d.title + ": ", weight: .semibold, style: style)
                    for line in d.lines {
                        add(line.text.trimmingCharacters(in: .whitespaces) + " ", style: style)
                        if let at = line.at {
                            add("(\(TranscriptText.stamp(at))) ", size: 9.5, color: accent, style: style)
                        }
                    }
                    add("\n", style: style)
                }
            } else if !s.topics.isEmpty {
                heading("Details")
                for t in s.topics {
                    add(t.title + "\n", weight: .semibold, style: para(spacingBefore: 4, after: 3))
                    for p in t.points { bullet(nil, p) }
                }
            }
        }

        add("\nNotes by Mochi, written by \(s.provider). Check them before you rely on them.\n", size: 8.5, color: grey,
            style: para(spacingBefore: 12))
        return out
    }
}
#endif
