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

    let log: LogStore
    @StateObject private var follows = Flag(true)

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(log.lines) { line in
                            Text(line.text)
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .padding(8)
                    .textSelection(.enabled)
                }
                .onChange(of: log.lines.last?.id) { _, id in
                    if follows.value, let id { scroller.scrollTo(id, anchor: .bottom) }
                }
                .onAppear {
                    if let id = log.lines.last?.id { scroller.scrollTo(id, anchor: .bottom) }
                }
            }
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
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.logFile]) }
                Button("Clear") { log.clear() }
            }
            .padding(8)
        }
        .frame(minWidth: 560, minHeight: 300)
    }
}
