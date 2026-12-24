import Foundation

/// Reads mitmproxy's output through a pseudo-terminal and appends it to the log file.
///
/// Python buffers output to pipes and files in large blocks, so log lines would show up
/// minutes late or only when mitmproxy exits. The usual fix, PYTHONUNBUFFERED, is ignored by
/// the bundled PyInstaller build. Output to a terminal, though, Python flushes line by line,
/// so mitmproxy writes to a pseudo-terminal that this class reads. mitmproxy then adds color
/// codes, which are stripped before writing.
///
/// The log is rotated whenever it grows past 5 MB, so it stays small on a Mac that runs for months.
final class MitmproxyOutput: @unchecked Sendable {
    /// Called with new lines of output, at most five times a second, on a background queue.
    /// The lines are complete, with nothing hidden; pass them through `redact` before showing them.
    private let onLines: @Sendable ([String]) -> Void
    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "MitmTroll.output")
    private var file: FileHandle?
    private var size = 0
    /// After a failed write, e.g. on a full disk, the log waits this long before it tries again.
    private var reopenAfter = Date.distantPast
    /// Incomplete lines per pseudo-terminal.
    private var pending: [Int32: Data] = [:]
    /// Lines not yet passed to `onLines`.
    private var batch: [String] = []

    private static let maxSize = 5_000_000

    init(onLines: @escaping @Sendable ([String]) -> Void) {
        self.onLines = onLines
    }

    /// Creates a pseudo-terminal and starts reading it. Pass the returned handle to the child
    /// as stdout and stderr, then close it once the child has started.
    func makeTerminal() throws -> FileHandle {
        var primary: Int32 = -1
        var secondary: Int32 = -1
        guard openpty(&primary, &secondary, nil, nil, nil) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // Keep line endings as they are; a terminal would turn "\n" into "\r\n".
        var attributes = termios()
        tcgetattr(secondary, &attributes)
        attributes.c_oflag &= ~tcflag_t(OPOST)
        tcsetattr(secondary, TCSANOW, &attributes)

        let source = DispatchSource.makeReadSource(fileDescriptor: primary, queue: queue)
        source.setEventHandler { [self] in
            var buffer = [UInt8](repeating: 0, count: 16_384)
            let count = read(primary, &buffer, buffer.count)
            // 0 or an error (EIO) once every process holding the terminal has exited.
            guard count > 0 else {
                source.cancel()
                return
            }
            receive(Data(buffer[..<count]), from: primary)
        }
        source.setCancelHandler { [self] in
            if let rest = pending.removeValue(forKey: primary), !rest.isEmpty {
                write(String(decoding: rest, as: UTF8.self))
            }
            close(primary)
        }
        source.resume()
        return FileHandle(fileDescriptor: secondary, closeOnDealloc: true)
    }

    private func receive(_ data: Data, from terminal: Int32) {
        let buffer = (pending[terminal] ?? Data()) + data
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            write(String(decoding: buffer[start..<newline], as: UTF8.self))
            start = buffer.index(after: newline)
        }
        // Output without line breaks, e.g. a progress bar redrawn with "\r", would otherwise
        // pile up and be searched again on every read.
        if buffer.endIndex - start > Self.maxLine {
            write(String(decoding: buffer[start...], as: UTF8.self))
            start = buffer.endIndex
        }
        pending[terminal] = Data(buffer[start...])
    }

    private static let maxLine = 65_536

    /// Hides secrets that mitmproxy prints, because logs get shared, e.g. in bug reports.
    static func redact(_ line: String) -> String {
        // The WireGuard client config, printed on startup. Its private key lets anyone use the
        // tunnel. The QR code in the menu has the complete config.
        if line.hasPrefix("PrivateKey = ") {
            return "PrivateKey = (hidden, see the QR code in the menu)"
        }
        // mitmweb's address with its login token. MitmTroll opens mitmweb with it.
        if line.contains("Web server listening at") {
            return line.replacing(#/token=[^&\s]+/#, with: "token=(hidden)")
        }
        // A webhook's address is its password, e.g. that of Home Assistant's app: whoever
        // has it can post to it. Also where mitmdump prints a path without the scheme.
        let line = line.replacing(#/(?i)(/webhooks?/)[^\s?#]+/#) { "\($0.output.1)(hidden)" }
        // Decrypted URLs, as mitmdump prints each flow: their queries and user info often
        // hold session tokens or keys.
        guard line.contains("://") else { return line }
        return line
            .replacing(#/(https?|wss?)://[^\s/@]+@/#) { "\($0.output.1)://(hidden)@" }
            .replacing(#/((?:https?|wss?)://[^\s?#]*)\?[^\s#]*/#) { "\($0.output.1)?(hidden)" }
    }

    private func write(_ rawLine: String) {
        let line = rawLine
            .replacing(#/\u{1B}\[[0-9;?]*[ -\/]*[@-~]/#, with: "")
            .replacing("\r", with: "")
        let data = Data((Self.redact(line) + "\n").utf8)
        if file != nil, size + data.count > Self.maxSize {
            openFile(rotating: true)
        } else if file == nil, Date.now >= reopenAfter {
            openFile(rotating: false)
        }
        do {
            // Not write(_:), which raises an exception on a full disk that ends MitmTroll.
            try file?.write(contentsOf: data)
            size += data.count
        } catch {
            try? file?.close()
            file = nil
            reopenAfter = .now + 10
        }

        // Busy proxies print many lines a second; hand them over in batches.
        batch.append(line)
        if batch.count == 1 {
            queue.asyncAfter(deadline: .now() + 0.2) { [self] in
                let lines = batch
                batch = []
                onLines(lines)
            }
        }
    }

    private func openFile(rotating: Bool) {
        let fm = FileManager.default
        let log = Paths.logFile
        try? file?.close()
        file = nil
        try? fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? fm.attributesOfItem(atPath: log.path)[.size] as? Int) ?? 0
        if rotating || existing > Self.maxSize {
            let previous = log.appendingPathExtension("1")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: log, to: previous)
        }
        if !fm.fileExists(atPath: log.path) {
            fm.createFile(atPath: log.path, contents: nil)
        }
        file = try? FileHandle(forWritingTo: log)
        if file == nil { reopenAfter = .now + 10 }
        size = Int((try? file?.seekToEnd()) ?? 0)
    }
}
