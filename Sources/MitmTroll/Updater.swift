import AppKit
import Observation

/// Updates a Homebrew install from the menu: asks GitHub whether there's something newer,
/// then has Homebrew build and install it, and restarts MitmTroll.
///
/// Homebrew replaces the running app's files and restarts its service, which ends
/// MitmTroll, so the update runs as a script in a session of its own. MitmTroll only
/// hears back from it if something went wrong: on success, it's restarted before then.
@MainActor @Observable
final class Updater {
    enum State: Equatable {
        case idle
        case checking
        case updating
    }

    private(set) var state = State.idle
    /// A newer version or commit that a check found, e.g. "0.6.0" or "HEAD-1a2b3c4".
    private(set) var available: String?
    /// nil for a development build, which can't update itself.
    let homebrew = HomebrewInstall.current
    @ObservationIgnored private var dailyCheck: Timer?
    /// "0.4.0" for a release, "HEAD-1a2b3c4" for a build of main, "dev" for `swift run`.
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    static let log = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-update.log")
    /// Longer than any update takes, building included.
    nonisolated static let timeout: TimeInterval = 30 * 60
    private static let repository = "HankVanAnhalt/MitmTroll"

    private var isHead: Bool { version.hasPrefix("HEAD-") }

    /// Checks for a newer version once a day, so that the menu can point it out. The first
    /// check waits a minute: a Mac that has just started or woken up may not be online yet.
    func startCheckingDaily() {
        guard homebrew != nil, dailyCheck == nil else { return }
        dailyCheck = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkQuietly() }
        }
        Task {
            try? await Task.sleep(for: .seconds(60))
            await checkQuietly()
        }
    }

    /// Without asking or reporting errors. A failed check keeps what the last one found.
    private func checkQuietly() async {
        guard state == .idle else { return }
        do {
            available = try await newerVersion()
        } catch {
            return
        }
    }

    /// Looks for a newer version and offers to install it.
    func checkForUpdate() async {
        guard let homebrew, state == .idle else { return }
        state = .checking
        let newer: String?
        do {
            newer = try await newerVersion()
        } catch {
            state = .idle
            Self.alert("Couldn't check for updates", error.localizedDescription)
            return
        }
        state = .idle
        available = newer
        guard let newer else {
            Self.alert("MitmTroll is up to date", "This is the latest version, \(version).")
            return
        }

        let alert = NSAlert()
        alert.messageText = isHead ? "Update to the latest commit on main?" : "Update to MitmTroll \(newer)?"
        alert.informativeText = "You have \(version), the latest is \(newer). Homebrew builds the new version, which takes a minute or two. Then MitmTroll restarts, and the tunnel is down for a few seconds."
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        install(with: homebrew)
    }

    /// The newer version or commit, or nil if this is the latest.
    private func newerVersion() async throws -> String? {
        if isHead {
            // GitHub answers with just the commit hash for this media type.
            let sha = try await fetch("https://api.github.com/repos/\(Self.repository)/commits/main",
                                      accept: "application/vnd.github.sha")
            return Self.isNewer(commit: sha, than: version) ? "HEAD-\(sha.prefix(7))" : nil
        }
        // The formula on main is what `brew upgrade` installs, so ask it rather than the tags.
        let formula = try await fetch("https://raw.githubusercontent.com/\(Self.repository)/main/Formula/mitmtroll.rb")
        guard let latest = Self.releaseVersion(inFormula: formula) else {
            throw Failure(errorDescription: "The formula on GitHub names no version.")
        }
        return Self.isNewer(latest, than: version) ? latest : nil
    }

    /// The version whose archive the formula installs, e.g. "0.4.0".
    nonisolated static func releaseVersion(inFormula formula: String) -> String? {
        formula.firstMatch(of: #/refs/tags/v(\d+\.\d+\.\d+)\.tar\.gz/#).map { String($0.1) }
    }

    /// Whether release `latest` is newer than `installed`, comparing each number, so that
    /// 0.10.0 comes after 0.9.0.
    nonisolated static func isNewer(_ latest: String, than installed: String) -> Bool {
        latest.compare(installed, options: .numeric) == .orderedDescending
    }

    /// Whether `sha`, the latest commit on main, isn't the one `installed` ("HEAD-1a2b3c4") was built from.
    nonisolated static func isNewer(commit sha: String, than installed: String) -> Bool {
        let built = installed.dropFirst("HEAD-".count)
        return built.isEmpty || !sha.lowercased().hasPrefix(built.lowercased())
    }

    private func fetch(_ address: String, accept: String? = nil) async throws -> String {
        var request = URLRequest(url: URL(string: address)!, cachePolicy: .reloadIgnoringLocalCacheData)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(errorDescription: "GitHub answered with status \(status).") }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func install(with homebrew: HomebrewInstall) {
        let brew = Command.shellQuote(homebrew.brew.path)
        let name = Command.shellQuote(homebrew.formula)
        // With the tap, so that a formula of the same name elsewhere can't get in the way.
        let formula = Command.shellQuote(homebrew.tap.map { "\($0)/\(homebrew.formula)" } ?? homebrew.formula)
        var lines = [
            "export PATH=/usr/bin:/bin:/usr/sbin:/sbin HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1",
            "set -e",
            // Homebrew refreshes taps only once a day by itself, and might not know the new version
            // yet. Another tap failing to update shouldn't stop this one.
            "\(brew) update || echo 'brew update failed, upgrading anyway'",
            "\(brew) upgrade \(isHead ? "--fetch-HEAD " : "")\(formula)",
        ]
        // launchd names the jobs of Homebrew services like this: older Homebrew versions
        // homebrew.mxcl.<formula>, newer ones sh.brew.<formula>.
        let job = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? ""
        if job.hasPrefix("homebrew.mxcl.") || job.hasPrefix("sh.brew.") {
            lines.append("\(brew) services restart \(name)")
        } else {
            let app = homebrew.prefix.appending(path: "opt/\(homebrew.formula)/MitmTroll.app").path
            lines += [
                "kill \(getpid())",
                "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done",
                "open \(Command.shellQuote(app))",
            ]
        }

        let pid: pid_t
        do {
            pid = try Command.spawnDetached(lines.joined(separator: "\n"), log: Self.log)
        } catch {
            Self.alert("Couldn't start the update", error.localizedDescription)
            return
        }
        state = .updating
        DispatchQueue.global().async {
            var status: Int32 = 0
            let deadline = Date.now.addingTimeInterval(Self.timeout)
            while waitpid(pid, &status, WNOHANG) == 0 {
                if Date.now > deadline {
                    // Homebrew can wait for its lock indefinitely, e.g. behind another brew
                    // that hangs. The script runs in a session of its own, so this stops brew too.
                    kill(-pid, SIGTERM)
                    Thread.sleep(forTimeInterval: 10)
                    kill(-pid, SIGKILL)
                    waitpid(pid, &status, 0)
                    break
                }
                Thread.sleep(forTimeInterval: 1)
            }
            Task { @MainActor in self.updateDidEnd(status: status) }
        }
    }

    /// Only reached if MitmTroll is still running, which on success it usually isn't.
    private func updateDidEnd(status: Int32) {
        state = .idle
        if status == 0 {
            Self.alert("MitmTroll was updated", "Quit and open MitmTroll to use the new version.")
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The update failed"
        alert.informativeText = "MitmTroll keeps running in its current version. Homebrew's output is in \((Self.log.path as NSString).abbreviatingWithTildeInPath)."
        alert.addButton(withTitle: "Show Output")
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Self.log)
        }
    }

    private static func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApplication.shared.activate()
        alert.runModal()
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }
}
