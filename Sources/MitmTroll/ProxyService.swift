import AppKit
import Observation

/// Runs mitmproxy in WireGuard mode as a child process and keeps it alive.
///
/// Normally that's mitmdump. While the inspector is open, it's mitmweb instead, with the
/// same addons, hosts and keys, plus a web interface showing every flow.
@MainActor @Observable
final class ProxyService {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case restarting(String)
        case failed(String)
    }

    static let wireGuardPort = 51820

    private(set) var state: State = .stopped
    /// What the user asked for. Unexpected exits are only retried while this is true.
    private(set) var isEnabled = false
    /// The running mitmdump or mitmweb, for TunnelTraffic.
    var processID: Int32? { process?.processIdentifier }

    struct Configuration: Equatable {
        /// Addon files, passed to mitmdump as `-s`.
        var scripts: [String] = []
        /// Patterns for mitmproxy's `allow_hosts`: only these hosts are decrypted.
        var allowHosts: [String] = []
        /// The same hosts without ports, for SplitTunnel.py.
        var splitTunnelHosts: [String] = []
        /// Addon options set in the addons window, for AddonOptions.py: the strings
        /// `--set name=value` would take, one per list item.
        var options: [String: [String]] = [:]
    }

    /// mitmproxy reloads an addon when its file changes, but anything else here takes a restart.
    @ObservationIgnored var configuration = Configuration() {
        didSet {
            if configuration != oldValue { restartSoon() }
        }
    }

    private static let blocksLocalNetworkKey = "blocksLocalNetwork"
    /// Whether devices reach only the internet through the tunnel, not the local network.
    /// See BlockLocal.py. Kept across launches; on until switched off.
    var blocksLocalNetwork = UserDefaults.standard.object(forKey: ProxyService.blocksLocalNetworkKey) as? Bool ?? true {
        didSet {
            guard blocksLocalNetwork != oldValue else { return }
            UserDefaults.standard.set(blocksLocalNetwork, forKey: Self.blocksLocalNetworkKey)
            restartSoon()
        }
    }

    /// How much the status page at http://mitmtroll.internal shows. See StatusPage.py.
    enum StatusPage: String, CaseIterable {
        case off, figures, details
    }

    private static let statusPageKey = "statusPage"
    /// Kept across launches; off until switched on, as anyone with the tunnel's key can open it.
    var statusPage = UserDefaults.standard.string(forKey: ProxyService.statusPageKey)
        .flatMap(StatusPage.init(rawValue:)) ?? .off {
        didSet {
            guard statusPage != oldValue else { return }
            UserDefaults.standard.set(statusPage.rawValue, forKey: Self.statusPageKey)
            restartSoon()
        }
    }

    /// Whether mitmweb runs instead of mitmdump. Not kept across launches on purpose: mitmweb
    /// holds every flow in memory, which would add up on a Mac that runs for months.
    private(set) var isInspecting = false
    /// mitmweb's address including its login token, once it's up.
    private(set) var inspectorURL: URL?

    /// Recent output, for the Live Log window.
    let log = LogStore()

    /// mitmweb switches back to mitmdump after this long without a browser tab open.
    static let inspectorIdleTimeout: Duration = .seconds(300)

    @ObservationIgnored private var opensInspectorWhenReady = false
    @ObservationIgnored private var inspectorWatch: Task<Void, Never>?
    @ObservationIgnored private var tool = MitmproxyRuntime.Tool.mitmdump
    @ObservationIgnored private lazy var output = MitmproxyOutput { [weak self] lines in
        // mitmweb announces its address, including a fresh login token, on startup.
        let inspectorURL = lines.lazy
            .filter { $0.contains("Web server listening at") }
            .compactMap { $0.firstMatch(of: #/https?://\S+/#).flatMap { URL(string: String($0.output)) } }
            // An addon can print that line too; mitmweb's own address is local.
            .first { url in Self.localHosts.contains(url.host() ?? "") }
        Task { @MainActor in
            self?.log.append(lines.map(MitmproxyOutput.redact))
            if let inspectorURL { self?.inspectorDidStart(at: inspectorURL) }
        }
    }
    private nonisolated static let localHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var isLaunching = false
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var settingsRestart: Task<Void, Never>?
    /// Previous mitmdumps shutting down. The next one waits for them, as it needs their port.
    @ObservationIgnored private var exiting: Task<Void, Never>?
    /// Their pids, so that quitting can wait for them too: the tasks watching them end with
    /// MitmTroll, and one that ignored SIGTERM would keep the port busy.
    @ObservationIgnored private var exitingPIDs: Set<Int32> = []
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?

    func start() {
        isEnabled = true
        // Keep the Mac awake while the tunnel is up; the display may still sleep.
        if sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiated, reason: "MitmTroll keeps the WireGuard tunnel available")
        }
        launch()
    }

    /// With `waitForExit`, returns only once mitmdump has exited, for when MitmTroll quits.
    func stop(waitForExit: Bool = false) {
        isEnabled = false
        isInspecting = false
        inspectorURL = nil
        opensInspectorWhenReady = false
        inspectorWatch?.cancel()
        restartTask?.cancel()
        restartTask = nil
        terminateChild(wait: waitForExit)
        state = .stopped
        if let sleepActivity {
            ProcessInfo.processInfo.endActivity(sleepActivity)
            self.sleepActivity = nil
        }
    }

    /// Makes mitmproxy create new WireGuard keys when it starts again, so that only devices
    /// that scan the new QR code can connect. Restarts the proxy if it's on.
    func makeNewKeys() {
        let wasEnabled = isEnabled
        // mitmproxy reads the keys only when it starts, and must not write the old ones back.
        stop(waitForExit: true)
        try? FileManager.default.removeItem(at: Paths.wireGuardKeys)
        // Activity from here on comes from the new keys.
        try? FileManager.default.removeItem(at: Paths.activityFile)
        if wasEnabled { start() }
    }

    /// Switches to mitmweb if needed and opens it in the browser.
    func openInspector() {
        if isInspecting, process != nil || isLaunching {
            // Still starting: it opens once it has said where.
            if let inspectorURL { NSWorkspace.shared.open(inspectorURL) } else { opensInspectorWhenReady = true }
            return
        }
        isInspecting = true
        opensInspectorWhenReady = true
        if isEnabled { restart() } else { start() }
    }

    /// Switches back to mitmdump.
    private func closeInspector() {
        guard isInspecting else { return }
        isInspecting = false
        inspectorURL = nil
        opensInspectorWhenReady = false
        inspectorWatch?.cancel()
        if isEnabled { restart() }
    }

    private func inspectorDidStart(at url: URL) {
        guard isInspecting, tool == .mitmweb, inspectorURL == nil else { return }
        inspectorURL = url
        if opensInspectorWhenReady {
            opensInspectorWhenReady = false
            NSWorkspace.shared.open(url)
        }
        watchInspector(port: url.port ?? 8081)
    }

    /// mitmweb holds every flow in memory, so it shouldn't run for weeks unnoticed. Its web
    /// interface keeps a connection open while a browser tab shows it; once there has been
    /// none for `inspectorIdleTimeout`, switch back to mitmdump.
    private func watchInspector(port: Int) {
        inspectorWatch?.cancel()
        inspectorWatch = Task { [weak self] in
            var lastSeen = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.isInspecting, !Task.isCancelled else { return }
                // Time without a running mitmweb counts as idle too.
                var connected = false
                if let pid = self.process?.processIdentifier {
                    connected = await Self.hasConnections(pid: pid, port: port)
                }
                if connected {
                    lastSeen = .now
                } else if ContinuousClock.now - lastSeen > Self.inspectorIdleTimeout {
                    self.closeInspector()
                    return
                }
            }
        }
    }

    /// Whether `pid` has an established TCP connection on `port`.
    private nonisolated static func hasConnections(pid: Int32, port: Int) async -> Bool {
        await Task.detached {
            let arguments = ["-a", "-p", "\(pid)", "-iTCP:\(port)", "-sTCP:ESTABLISHED", "-t"]
            // If lsof can't run, assume a browser is connected rather than closing on a guess.
            guard let lsof = try? Command.run("/usr/sbin/lsof", arguments, quiet: true) else { return true }
            return !lsof.output.isEmpty
        }.value
    }

    /// For changed settings: several in a row, e.g. switching on a few addons, restart once.
    private func restartSoon() {
        settingsRestart?.cancel()
        settingsRestart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.isEnabled else { return }
            self.restart()
        }
    }

    private func restart() {
        settingsRestart?.cancel()
        restartTask?.cancel()
        restartTask = nil
        terminateChild()
        failures = 0
        launch()
    }

    private func launch() {
        guard process == nil, !isLaunching else { return }
        isLaunching = true
        if state == .stopped { state = .starting }
        let tool: MitmproxyRuntime.Tool = isInspecting ? .mitmweb : .mitmdump
        Task {
            // The previous mitmdump has to free the port first.
            await exiting?.value
            // Off the main thread: a crashed MitmTroll's mitmdump may take a moment to quit,
            // and the first launch after an install or upgrade unpacks mitmproxy.
            let located = await Task.detached {
                Self.killStaleChild()
                return Result { try MitmproxyRuntime.executable(tool) }
            }.value
            isLaunching = false
            guard isEnabled, process == nil else { return }
            // mitmweb was opened or closed in the meantime: start the other tool instead.
            guard tool == (isInspecting ? .mitmweb : .mitmdump) else { return launch() }
            switch located {
            case .success(let executable?): spawn(executable, as: tool)
            case .success(nil): scheduleRestart(reason: "\(tool.rawValue) not found")
            case .failure(let error): scheduleRestart(reason: error.localizedDescription)
            }
        }
    }

    private func spawn(_ executable: URL, as tool: MitmproxyRuntime.Tool) {
        // This one gets the current settings.
        settingsRestart?.cancel()
        do {
            try Paths.createDirectories()

            let child = Process()
            child.executableURL = executable
            var arguments = [
                "--mode", "wireguard@\(Self.wireGuardPort)",
                "--set", "confdir=\(Paths.confdir.path)",
            ]
            arguments += configuration.allowHosts.flatMap { ["--allow-hosts", $0] }
            // Before the addons, so that they can import MitmTroll's API.
            if let api = Paths.supportFile("Internal/LoadAPI.py") {
                arguments += ["-s", api.path]
            }
            arguments += configuration.scripts.flatMap { ["-s", $0] }
            if !configuration.options.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let json = String(decoding: try encoder.encode(configuration.options), as: UTF8.self)
                arguments += ["--set", "mitmtroll_addon_options=\(json)"]
            }
            // MitmTroll's own addons come last, so that an addon answering a DNS lookup itself,
            // e.g. to block a host, wins over the split tunnel.
            arguments += configuration.splitTunnelHosts.flatMap { ["--set", "split_tunnel_hosts=\($0)"] }
            if blocksLocalNetwork {
                arguments += ["--set", "block_local_network=true"]
            }
            if statusPage != .off {
                // mitmproxy must read the page's requests to answer them.
                arguments += ["--allow-hosts", "^mitmtroll\\.internal:\\d+$", "--set", "status_page=\(statusPage.rawValue)"]
            }
            arguments += Self.internalAddons.flatMap { ["-s", $0.path] }
            if tool == .mitmweb {
                // MitmTroll opens the browser itself, with the address read from the output.
                arguments += ["--set", "web_open_browser=false"]
            }
            child.arguments = arguments
            child.environment = Paths.addonEnvironment

            let terminal = try output.makeTerminal()
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = terminal
            child.standardError = terminal
            child.terminationHandler = { [weak self] child in
                let pid = child.processIdentifier
                let status = child.terminationStatus
                let signaled = child.terminationReason == .uncaughtSignal
                Task { @MainActor in self?.childDidExit(pid: pid, status: status, signaled: signaled) }
            }
            defer {
                // The child has its own copy. Closing ours lets the reader notice when it exits.
                try? terminal.close()
            }
            try child.run()

            process = child
            self.tool = tool
            inspectorURL = nil
            startedAt = .now
            state = .running
            // Also if mitmweb never announces its address; inspectorDidStart corrects the port.
            if tool == .mitmweb { watchInspector(port: 8081) }
            try? String(child.processIdentifier).write(to: Paths.pidFile, atomically: true, encoding: .utf8)
        } catch {
            scheduleRestart(reason: error.localizedDescription)
        }
    }

    private func childDidExit(pid: Int32, status: Int32, signaled: Bool) {
        // Ignore exits we caused ourselves (terminateChild clears `process` first).
        guard let process, process.processIdentifier == pid else { return }
        self.process = nil
        try? FileManager.default.removeItem(at: Paths.pidFile)
        guard isEnabled else { return }
        // E.g. SIGKILL when memory runs out, or a crash.
        let reason = signaled
            ? "\(tool.rawValue) was ended by signal \(status) (\(String(cString: strsignal(status))))"
            : "\(tool.rawValue) exited with status \(status)"
        // E.g. when another program has its port: mitmdump has the tunnel up again at once.
        if tool == .mitmweb, inspectorURL == nil {
            inspectorDidFail(reason)
            return
        }
        // A run that lasted a while counts as healthy, so start backing off from scratch.
        // Only here: failing to start at all, e.g. a full disk while unpacking, keeps
        // backing off.
        if Date.now.timeIntervalSince(startedAt) > 60 { failures = 0 }
        scheduleRestart(reason: reason)
    }

    private func inspectorDidFail(_ reason: String) {
        let wasOpening = opensInspectorWhenReady
        closeInspector()  // starts mitmdump
        guard wasOpening else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "mitmweb couldn't start"
        alert.informativeText = "\(reason). The Live Log says why, e.g. that another program uses port 8081. MitmTroll is back to mitmdump."
        NSApplication.shared.activate()
        alert.runModal()
    }

    private func scheduleRestart(reason: String) {
        failures += 1
        let delay = min(30, 1 << min(failures, 5))
        state = .restarting("\(reason), retrying in \(delay)s")
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isEnabled else { return }
            self.launch()
        }
    }

    /// mitmproxy can take a few seconds to shut down. Unless `wait`, that happens off the main
    /// thread, and the next launch waits for it.
    private func terminateChild(wait: Bool = false) {
        guard let child = process else {
            if wait { waitForEarlierChildren() }
            return
        }
        process = nil
        child.terminate()
        let pid = child.processIdentifier
        guard !wait else {
            Self.waitForExit(of: pid)
            waitForEarlierChildren()
            try? FileManager.default.removeItem(at: Paths.pidFile)
            return
        }
        // Watch this one right away: a late SIGKILL could hit another process that got its pid.
        exitingPIDs.insert(pid)
        let waiting = Task.detached {
            Self.waitForExit(of: pid)
            try? FileManager.default.removeItem(at: Paths.pidFile)
        }
        let previous = exiting
        exiting = Task {
            await previous?.value
            await waiting.value
            exitingPIDs.remove(pid)
        }
    }

    private func waitForEarlierChildren() {
        for pid in exitingPIDs { Self.waitForExit(of: pid) }
        exitingPIDs.removeAll()
    }

    /// MitmTroll's own addons, which the addons window doesn't list. See Support/Internal.
    /// SystemDNS.py comes after SplitTunnel.py, which answers some lookups itself, and
    /// StatusPage.py before both, to see each lookup as the device sent it and to take the
    /// connections to its address before SplitTunnel.py refuses them as unknown.
    private static let internalAddons = [
        "Activity.py", "BlockLocal.py", "StatusPage.py", "SplitTunnel.py", "SystemDNS.py", "AddonOptions.py",
    ]
        .compactMap { Paths.supportFile("Internal/\($0)") }

    /// A child left behind by a crashed MitmTroll would keep the WireGuard port busy.
    private nonisolated static func killStaleChild() {
        guard let text = try? String(contentsOf: Paths.pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              let name = processName(of: pid), ["mitmdump", "mitmweb"].contains(name)
        else { return }
        kill(pid, SIGTERM)
        waitForExit(of: pid)
    }

    /// Waits up to three seconds for `pid` to exit, then kills it.
    private nonisolated static func waitForExit(of pid: Int32) {
        let deadline = Date.now.addingTimeInterval(3)
        while kill(pid, 0) == 0, Date.now < deadline {
            usleep(50_000)
        }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    private nonisolated static func processName(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

enum Paths {
    static let support = URL.applicationSupportDirectory.appending(path: "MitmTroll")
    static let confdir = support.appending(path: "mitmproxy")
    static let pidFile = support.appending(path: "mitmdump.pid")
    /// mitmproxy's WireGuard keys, which it creates on startup if missing.
    static let wireGuardKeys = confdir.appending(path: "wireguard.conf")
    /// Touched by Support/Internal/Activity.py whenever a device uses the tunnel.
    static let activityFile = confdir.appending(path: "activity")
    static let logFile = URL.libraryDirectory.appending(path: "Logs/MitmTroll/mitmdump.log")
    /// Where addons keep files, one folder each, named by `#!files`. Apart from the confdir,
    /// which holds the certificate's and the tunnel's private keys and MitmTroll's own files.
    static let addonFiles = support.appending(path: "addon-files")

    /// The environment for mitmproxy and the addons it loads: MITMTROLL_FILES tells
    /// Support/Internal/mitmtroll.py where the `#!files` folders are.
    static var addonEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["MITMTROLL_FILES"] = addonFiles.path
        return environment
    }

    /// A file from Support/ that scripts/bundle.sh copies into the app's Resources, such as
    /// the Addons folder. `swift run` has no bundle and uses the source tree.
    static func supportFile(_ name: String) -> URL? {
        let candidates = [
            Bundle.main.resourceURL?.appending(path: name),
            URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "../../Support").appending(path: name).standardizedFileURL,
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func createDirectories() throws {
        try FileManager.default.createDirectory(at: confdir, withIntermediateDirectories: true)
        // The folders hold the certificate's and the tunnel's private keys. ~/Library is closed
        // to other users already; this keeps them closed when copied elsewhere, e.g. by a backup.
        for folder in [support, confdir] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        protectWireGuardKeys()
    }

    /// mitmproxy writes wireguard.conf readable by everyone, unlike its CA key.
    static func protectWireGuardKeys() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: wireGuardKeys.path)
    }
}
