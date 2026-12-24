import SwiftUI

/// The most recent lines of mitmproxy's output, for the Live Log window.
@MainActor @Observable
final class LogStore {
    struct Line: Identifiable {
        let id: Int
        let text: String
    }

    private(set) var lines: [Line] = []
    @ObservationIgnored private var nextID = 0

    /// The file keeps everything; the window only needs recent output.
    private static let limit = 2000

    func append(_ texts: [String]) {
        lines += texts.map { text in
            defer { nextID += 1 }
            return Line(id: nextID, text: text)
        }
        if lines.count > Self.limit {
            lines.removeFirst(lines.count - Self.limit)
        }
    }

    func clear() {
        lines.removeAll()
    }
}

/// Live view of mitmproxy's output, including what addons log.
struct LogView: View {
    static let windowID = "log"
    /// What "Copy Last Lines" takes, enough for most questions about what just happened.
    static let copiedLines = 100

    let log: LogStore
    @StateObject private var follows = Flag(true)

    var body: some View {
        VStack(spacing: 0) {
            LogTextView(lines: log.lines, follows: follows.value)
                .overlay {
                    if log.lines.isEmpty {
                        Text("No output yet").foregroundStyle(.secondary)
                    }
                }

            Divider()

            HStack {
                Toggle("Follow", isOn: $follows.value)
                Spacer()
                Text((Paths.logFile.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Copy Last \(Self.copiedLines) Lines", action: copyLastLines)
                    .disabled(log.lines.isEmpty)
                    .help("Copies them to the clipboard. Read them before sharing: addons may log tokens or personal data.")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.logFile]) }
                Button("Clear") { log.clear() }
            }
            .padding(8)
        }
        .frame(minWidth: 560, minHeight: 300)
    }

    private func copyLastLines() {
        let text = log.lines.suffix(Self.copiedLines).map(\.text).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The lines as one text view, so that a selection can span lines, and ⌘A, ⌘C and ⌘F work
/// as anywhere on the Mac. Only the change is applied: new lines are appended, lines the
/// store dropped are removed from the top.
private struct LogTextView: NSViewRepresentable {
    let lines: [LogStore.Line]
    let follows: Bool

    final class Coordinator {
        /// IDs of the first and last line shown; LogStore numbers lines without gaps.
        var firstID: Int?
        var lastID: Int?
        /// Length of each shown line in UTF-16 units, newline included, oldest first.
        var lengths: [Int] = []
    }

    private static let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
        .foregroundColor: NSColor.textColor,
    ]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            textView.textContainerInset = NSSize(width: 6, height: 6)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, let storage = textView.textStorage else { return }
        let shown = context.coordinator
        guard let first = lines.first, let last = lines.last else {
            storage.setAttributedString(NSAttributedString())
            shown.firstID = nil
            shown.lastID = nil
            shown.lengths = []
            return
        }
        if let shownFirst = shown.firstID, let shownLast = shown.lastID, first.id <= shownLast + 1, last.id >= shownLast {
            // Lines the store has dropped since, at the top.
            let dropped = min(max(first.id - shownFirst, 0), shown.lengths.count)
            if dropped > 0 {
                let length = shown.lengths.prefix(dropped).reduce(0, +)
                // Without Follow, keep the lines in view where they are: scroll up by as much
                // as the dropped lines took.
                let height = follows ? 0 : Self.height(ofFirst: length, in: textView)
                storage.deleteCharacters(in: NSRange(location: 0, length: length))
                shown.lengths.removeFirst(dropped)
                if height > 0 {
                    let clip = scrollView.contentView
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(0, clip.bounds.origin.y - height)))
                    scrollView.reflectScrolledClipView(clip)
                }
            }
            append(lines.suffix(last.id - shownLast), to: storage, lengths: &shown.lengths)
        } else {
            // Nothing in common with what's shown, e.g. after clearing.
            storage.setAttributedString(NSAttributedString())
            shown.lengths = []
            append(lines[...], to: storage, lengths: &shown.lengths)
        }
        shown.firstID = first.id
        shown.lastID = last.id
        if follows { textView.scrollToEndOfDocument(nil) }
    }

    /// How tall the first `length` characters are laid out: where the text after them starts.
    private static func height(ofFirst length: Int, in textView: NSTextView) -> CGFloat {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let end = content.location(content.documentRange.location, offsetBy: length),
              let range = NSTextRange(location: content.documentRange.location, end: end)
        else { return 0 }
        layout.ensureLayout(for: range)
        return layout.textLayoutFragment(for: end)?.layoutFragmentFrame.minY ?? 0
    }

    private func append(_ new: ArraySlice<LogStore.Line>, to storage: NSTextStorage, lengths: inout [Int]) {
        guard !new.isEmpty else { return }
        let text = new.map { $0.text + "\n" }.joined()
        lengths += new.map { ($0.text as NSString).length + 1 }
        storage.append(NSAttributedString(string: text, attributes: Self.attributes))
    }
}
