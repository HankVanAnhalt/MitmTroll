import Foundation
import Observation

/// How fast data goes through the tunnel, for the menu.
///
/// macOS's nettop counts the bytes of every socket, without special rights. The counters of
/// mitmdump's WireGuard socket are the devices' traffic as it travels, encrypted. Only
/// measured while the menu is open: each reading starts nettop once.
@MainActor @Observable
final class TunnelTraffic {
    /// Bytes per second, as the device sees it: down is what it receives.
    struct Rates: Equatable {
        var down: Double
        var up: Double
    }

    struct Counters: Equatable {
        var bytesIn: Int
        var bytesOut: Int
    }

    /// nil until two readings make a rate, and while mitmdump isn't running.
    private(set) var rates: Rates?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var last: (date: Date, counters: Counters, pid: Int32)?

    static let interval: Duration = .seconds(2)

    /// Reads every `interval` until `stop()`. `pid` gives the running mitmdump's process ID.
    func start(pid: @escaping @MainActor () -> Int32?) {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.read(pid: pid())
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        last = nil
        rates = nil
    }

    private func read(pid: Int32?) async {
        guard let pid else {
            last = nil
            rates = nil
            return
        }
        let port = ProxyService.wireGuardPort
        let counters = await Task.detached { Self.counters(pid: pid, port: port) }.value
        guard let counters, !Task.isCancelled else { return }
        let now = Date.now
        // A new mitmdump starts counting from zero; its first reading only sets the base.
        if let last, last.pid == pid, counters.bytesIn >= last.counters.bytesIn,
           counters.bytesOut >= last.counters.bytesOut {
            let seconds = max(now.timeIntervalSince(last.date), 0.001)
            rates = Rates(down: Double(counters.bytesOut - last.counters.bytesOut) / seconds,
                          up: Double(counters.bytesIn - last.counters.bytesIn) / seconds)
        }
        last = (now, counters, pid)
    }

    private nonisolated static func counters(pid: Int32, port: Int) -> Counters? {
        let arguments = ["-p", "\(pid)", "-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"]
        guard let result = try? Command.run("/usr/bin/nettop", arguments, quiet: true), result.status == 0 else {
            return nil
        }
        return parse(String(decoding: result.output, as: UTF8.self), port: port)
    }

    /// The counters of the UDP sockets on `port` in nettop's CSV output, which lists the
    /// process and then each socket:
    ///
    ///     ,bytes_in,bytes_out,
    ///     mitmdump.42279,444,0,
    ///     udp6 *.51820<->*.*,0,0,
    ///     udp4 *:51820<->*:*,444,0,
    nonisolated static func parse(_ output: String, port: Int) -> Counters? {
        var total: Counters?
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3,
                  fields[0].hasPrefix("udp4 *:\(port)<") || fields[0].hasPrefix("udp6 *.\(port)<"),
                  let bytesIn = Int(fields[1]), let bytesOut = Int(fields[2])
            else { continue }
            total = Counters(bytesIn: (total?.bytesIn ?? 0) + bytesIn, bytesOut: (total?.bytesOut ?? 0) + bytesOut)
        }
        return total
    }

    /// E.g. "1.2 MB/s" or "512 B/s", in English like the rest of the interface. "bytes" is
    /// shortened to "B", so that the line stays clear of the title below it.
    nonisolated static func format(_ bytesPerSecond: Double) -> String {
        let (number, unit) = parts(bytesPerSecond)
        return "\(number) \(unit)"
    }

    /// The number and the unit apart, e.g. ("1.2", "MB/s"), so that only the number animates.
    nonisolated static func parts(_ bytesPerSecond: Double) -> (number: String, unit: String) {
        let style = ByteCountFormatStyle(style: .file, allowedUnits: .all, spellsOutZero: false,
                                         includesActualByteCount: false, locale: Locale(identifier: "en"))
        let text = Int64(bytesPerSecond.rounded()).formatted(style)
        guard let space = text.lastIndex(of: " ") else { return (text, "B/s") }
        let unit = String(text[text.index(after: space)...])
        return (String(text[..<space]), (unit.hasPrefix("byte") ? "B" : unit) + "/s")
    }
}
