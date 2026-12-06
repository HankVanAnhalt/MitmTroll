import Foundation

/// An option that an addon registers in load(), as Support/Internal/ListAddonOptions.py lists it.
struct AddonOption: Decodable, Equatable, Identifiable, Sendable {
    let name: String
    /// mitmproxy's name for the type, e.g. "bool", "optional int" or "sequence of str".
    let type: String
    /// As `--set name=value` takes it: one string per list item, none for None.
    let `default`: [String]
    let help: String
    let choices: [String]?

    var id: String { name }

    enum Kind: Equatable {
        case bool
        case int
        case text
        case list
        case choice([String])
        /// A type that `--set` doesn't take, such as float: config.yaml only.
        case unsupported
    }

    var kind: Kind {
        if let choices { return .choice(choices) }
        switch type {
        case "bool": return .bool
        case "int", "optional int": return .int
        case "str", "optional str": return .text
        case "sequence of str": return .list
        default: return .unsupported
        }
    }

    /// The values as the editor shows them: one line per list item.
    func text(for values: [String]) -> String {
        values.joined(separator: "\n")
    }

    struct Problem: Error, Equatable {
        let message: String
    }

    /// What to pass for the text in the editor: nil for the default.
    ///
    /// mitmproxy ignores an addon altogether if one of its options gets a value it can't
    /// convert, so values are checked here, before they are saved.
    func values(from text: String) -> Result<[String]?, Problem> {
        let values = kind == .list
            ? text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            : [text.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty || type == "str" }
        if values == self.default { return .success(nil) }
        // An empty list, or None for an optional value; anything else needs a value.
        if values.isEmpty, !canBeEmpty { return .failure(Problem(message: "Can't be empty.")) }
        guard accepts(values) else {
            let message = switch kind {
            case .int: "Not a whole number."
            case .choice: "Not one of the choices."
            default: "Not a valid value."
            }
            return .failure(Problem(message: message))
        }
        return .success(values)
    }

    /// Whether mitmproxy can take `values` for this option.
    func accepts(_ values: [String]) -> Bool {
        if values.isEmpty { return canBeEmpty }
        return switch kind {
        case .bool: values == ["true"] || values == ["false"]
        case .int: values.count == 1 && Int(values[0]) != nil
        case .text: values.count == 1
        case .list: true
        case .choice(let choices): values.count == 1 && choices.contains(values[0])
        case .unsupported: false
        }
    }

    /// mitmproxy sets an option named without a value to an empty list or None.
    private var canBeEmpty: Bool { kind == .list || type.hasPrefix("optional ") }
}

/// What reading an addon's options gave.
enum AddonOptionList: Equatable, Sendable {
    case options([AddonOption])
    case failed(String)

    var options: [AddonOption] {
        if case .options(let options) = self { options } else { [] }
    }
}

/// Runs Support/Internal/ListAddonOptions.py with the bundled mitmdump to list addons' options.
enum AddonOptionReader {
    static let marker = "MITMTROLL-OPTIONS "

    /// After this long, the addon that is loading counts as hanging.
    private static let timeout: TimeInterval = 20

    /// The options of each addon file. Blocks for about a second, or longer for an addon that
    /// hangs, so call it off the main thread.
    static func read(_ scripts: [String]) -> [String: AddonOptionList] {
        var lists: [String: AddonOptionList] = [:]
        var remaining = scripts
        while !remaining.isEmpty {
            let output: (data: Data, timedOut: Bool)
            let read: [String: AddonOptionList]
            do {
                output = try run(remaining)
                guard let parsed = parse(output.data) else { throw Failure("mitmdump didn't list the options") }
                read = parsed
            } catch {
                lists.merge(failure(error.localizedDescription, for: remaining)) { _, new in new }
                break
            }
            lists.merge(read) { _, new in new }
            remaining.removeAll { read[$0] != nil }
            // The addons are read in order, so the first one without a result stopped
            // mitmdump. Another run reads those after it.
            guard let stuck = remaining.first else { break }
            lists[stuck] = .failed(output.timedOut
                ? "Still loading after \(Int(timeout)) seconds."
                : "Ended mitmdump while loading.")
            remaining.removeFirst()
        }
        return lists
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func run(_ addons: [String]) throws -> (data: Data, timedOut: Bool) {
        guard let mitmdump = try MitmproxyRuntime.executable(.mitmdump),
              let script = Paths.supportFile("Internal/ListAddonOptions.py")
        else { throw Failure("mitmdump not found") }
        // A confdir of its own: on the first launch, the proxy's mitmdump creates the
        // certificate at the same time, and two of them could leave a different one on disk
        // than the proxy uses. Output goes to a file, as a process an addon starts could
        // keep a pipe open after mitmdump has exited.
        let work = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-options-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let outputFile = work.appending(path: "output")
        FileManager.default.createFile(atPath: outputFile.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputFile)
        defer { try? output.close() }

        let process = Process()
        process.executableURL = mitmdump
        // No proxy server, so it doesn't compete with the running mitmdump for a port.
        process.arguments = ["-q", "--set", "server=false", "--set", "confdir=\(work.path)", "-s", script.path]
        var environment = ProcessInfo.processInfo.environment
        environment["MITMTROLL_LIST_OPTIONS"] = String(decoding: try JSONEncoder().encode(addons), as: UTF8.self)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        // An addon that hangs while it loads would keep it from exiting, and one that blocks
        // the event loop also keeps mitmdump from handling SIGTERM.
        let pid = process.processIdentifier
        let terminate = DispatchWorkItem { kill(pid, SIGTERM) }
        let forceQuit = DispatchWorkItem { kill(pid, SIGKILL) }
        let deadline = Date.now + timeout
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: terminate)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 5, execute: forceQuit)
        process.waitUntilExit()
        terminate.cancel()
        forceQuit.cancel()
        return (try Data(contentsOf: outputFile), Date.now >= deadline)
    }

    private struct Entry: Decodable {
        let options: [AddonOption]?
        let error: String?
    }

    /// Reads the lines that ListAddonOptions.py prints among mitmdump's other output; nil if
    /// it didn't get to print any.
    static func parse(_ output: Data) -> [String: AddonOptionList]? {
        let entries = String(decoding: output, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix(marker) }
            .compactMap { try? JSONDecoder().decode([String: Entry].self, from: Data($0.dropFirst(marker.count).utf8)) }
        guard !entries.isEmpty else { return nil }
        return entries.reduce(into: [:]) { lists, entries in
            for (path, entry) in entries {
                lists[path] = entry.error.map(AddonOptionList.failed) ?? .options(entry.options ?? [])
            }
        }
    }

    private static func failure(_ message: String, for scripts: [String]) -> [String: AddonOptionList] {
        Dictionary(scripts.map { ($0, .failed("Couldn't read the options: \(message)")) }, uniquingKeysWith: { first, _ in first })
    }
}
