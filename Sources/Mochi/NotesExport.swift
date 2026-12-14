import AppKit
import MochiKit
import SwiftUI
import UniformTypeIdentifiers

/// Sends a call's notes to other people: copied or saved as Markdown, or as a PDF (A4, always light).
/// Quick Notes or Full Notes, whichever tab is showing.
@MainActor
enum NotesExport {
    static func fileName(call: Call, full: Bool) -> String { NotesDocument.fileName(call: call, full: full) }

    static func markdown(_ summary: Summary, call: Call, full: Bool) -> String {
        NotesDocument.markdown(summary, call: call, full: full)
    }

    static func copyMarkdown(_ summary: Summary, call: Call, full: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown(summary, call: call, full: full), forType: .string)
    }

    /// Puts the PDF on the clipboard as a file, so pasting into Mail, Messages or Slack attaches it.
    @discardableResult
    static func copyPDF(_ summary: Summary, call: Call, full: Bool) -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Mochi Notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName(call: call, full: full) + ".pdf")
        guard let data = pdf(summary, call: call, full: full), (try? data.write(to: url)) != nil else { return false }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(data, forType: .pdf)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([item])
    }

    static func save(_ summary: Summary, call: Call, full: Bool, asPDF: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName(call: call, full: full) + (asPDF ? ".pdf" : ".md")
        panel.allowedContentTypes = [asPDF ? .pdf : UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if asPDF {
            if let data = pdf(summary, call: call, full: full) { try? data.write(to: url) }
        } else {
            try? markdown(summary, call: call, full: full).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: PDF

    /// The notes as a paginated A4 PDF.
    static func pdf(_ summary: Summary, call: Call, full: Bool) -> Data? {
        let text = attributed(summary, call: call, full: full)
        let paper = NSSize(width: 595, height: 842)
        let margin: CGFloat = 56
        let width = paper.width - 2 * margin

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.drawsBackground = false
        view.textStorage?.setAttributedString(text)
        guard let layout = view.layoutManager, let container = view.textContainer else { return nil }
        layout.ensureLayout(for: container)
        view.frame.size.height = ceil(layout.usedRect(for: container).height) + 8

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let info = NSPrintInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        info.paperSize = paper
        info.topMargin = margin
        info.bottomMargin = margin
        info.leftMargin = margin
        info.rightMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.jobTitle = fileName(call: call, full: full)
        guard op.run() else { return nil }
        return try? Data(contentsOf: url)
    }

    static func attributed(_ s: Summary, call: Call, full: Bool) -> NSAttributedString {
        NotesDocument.attributed(s, call: call, full: full)
    }
}

/// The toolbar's Share menu on a call's notes.
struct NotesExportMenu: View {
    let summary: Summary
    let call: Call
    let full: Bool
    @State private var done: String?

    var body: some View {
        Menu {
            SwiftUI.Section(full ? "Full Notes" : "Quick Notes") {
                Button("Copy as Markdown") { NotesExport.copyMarkdown(summary, call: call, full: full); flash("Copied") }
                Button("Copy as PDF") { if NotesExport.copyPDF(summary, call: call, full: full) { flash("Copied") } }
            }
            Divider()
            Button("Save as PDF…") { NotesExport.save(summary, call: call, full: full, asPDF: true) }
            Button("Save as Markdown…") { NotesExport.save(summary, call: call, full: full, asPDF: false) }
        } label: {
            Label(done ?? "Share Notes", systemImage: done == nil ? "square.and.arrow.up" : "checkmark")
                .labelStyle(.iconOnly)
                .contentTransition(.symbolEffect(.replace))
        }
        .help("Copy or save these notes as Markdown or PDF, to send to others")
    }

    private func flash(_ text: String) {
        done = text
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            done = nil
        }
    }
}
