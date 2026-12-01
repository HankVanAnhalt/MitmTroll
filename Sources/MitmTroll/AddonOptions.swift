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
    }

    var kind: Kind {
        if let choices { return .choice(choices) }
        switch type {
        case "bool": return .bool
        case "int", "optional int": return .int
        case "sequence of str": return .list
        default: return .text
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
        // `--set` can't make a list empty or an optional value None.
        if values.isEmpty { return .failure(Problem(message: "Can't be empty.")) }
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
        switch kind {
        case .bool: values == ["true"] || values == ["false"]
        case .int: values.count == 1 && Int(values[0]) != nil
        case .text: values.count == 1
        case .list: !values.isEmpty
        case .choice(let choices): values.count == 1 && choices.contains(values[0])
        }
    }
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

    /// The options of each addon file. Blocks for about a second, so call it off the main thread.
    static func read(_ scripts: [String]) -> [String: AddonOptionList] {
        guard !scripts.isEmpty else { return [:] }
        do {
            guard let mitmdump = try MitmproxyRuntime.executable(.mitmdump),
                  let script = Paths.supportFile("Internal/ListAddonOptions.py")
            else { return failure("mitmdump not found", for: scripts) }
            let output = try run(mitmdump, script: script, addons: scripts)
            return parse(output) ?? failure("mitmdump didn't list the options", for: scripts)
        } catch {
            return failure(error.localizedDescription, for: scripts)
        }
    }

    private static func run(_ mitmdump: URL, script: URL, addons: [String]) throws -> Data {
        let process = Process()
        process.executableURL = mitmdump
        // No proxy server, so it doesn't compete with the running mitmdump for a port.
        process.arguments = ["-q", "--set", "server=false", "--set", "confdir=\(Paths.confdir.path)", "-s", script.path]
        var environment = ProcessInfo.processInfo.environment
        environment["MITMTROLL_LIST_OPTIONS"] = String(decoding: try JSONEncoder().encode(addons), as: UTF8.self)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        // An addon that hangs while it loads would keep it from exiting.
        let pid = process.processIdentifier
        let timeout = DispatchWorkItem { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return output
    }

    private struct Entry: Decodable {
        let options: [AddonOption]?
        let error: String?
    }

    /// Reads the line that AddonOptions.py prints among mitmdump's other output.
    static func parse(_ output: Data) -> [String: AddonOptionList]? {
        guard let line = String(decoding: output, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .last(where: { $0.hasPrefix(marker) }),
            let entries = try? JSONDecoder().decode([String: Entry].self, from: Data(line.dropFirst(marker.count).utf8))
        else { return nil }
        return entries.mapValues { entry in
            entry.error.map(AddonOptionList.failed) ?? .options(entry.options ?? [])
        }
    }

    private static func failure(_ message: String, for scripts: [String]) -> [String: AddonOptionList] {
        Dictionary(scripts.map { ($0, .failed("Couldn't read the options: \(message)")) }, uniquingKeysWith: { first, _ in first })
    }
}
