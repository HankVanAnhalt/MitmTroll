import AppKit

/// Removes MitmTroll and everything it created.
///
/// The app can't remove itself while it runs, and when it runs as a Homebrew service, launchd
/// kills every process MitmTroll started once it quits. So the work is done by a shell script
/// in a session of its own, which waits for MitmTroll to quit and then cleans up.
@MainActor
enum Uninstaller {
    static let repositoryURL = URL(string: "https://github.com/HankVanAnhalt/MitmTroll")!

    /// Asks for confirmation, then stops the proxy, starts the cleanup script and quits.
    static func confirmAndUninstall(proxy: ProxyService, addons: AddonLibrary) {
        let homebrew = HomebrewInstall.current
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Uninstall MitmTroll?"
        alert.informativeText = description(homebrew: homebrew, customAddonFolder: addons.settings.folder)
        let uninstallButton = alert.addButton(withTitle: "Uninstall")
        uninstallButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // In a custom addon folder, only the synced repositories go; the default folder goes
        // entirely, with the rest of Application Support/MitmTroll.
        let syncedRepos = addons.settings.folder == nil ? [] : addons.settings.repos.map(addons.directory(of:))
        uninstall(proxy: proxy, homebrew: homebrew, syncedRepos: syncedRepos)
    }

    static func uninstall(proxy: ProxyService, homebrew: HomebrewInstall?, syncedRepos: [URL]) {
        proxy.stop(waitForExit: true)
        do {
            try spawnDetached(script(homebrew: homebrew, syncedRepos: syncedRepos))
        } catch {
            let failure = NSAlert(error: error)
            failure.messageText = "MitmTroll couldn't start uninstalling."
            failure.runModal()
            return
        }
        NSApplication.shared.terminate(nil)
    }

    private static func description(homebrew: HomebrewInstall?, customAddonFolder: String?) -> String {
        var lines = [
            homebrew != nil
                ? "• MitmTroll itself, its Homebrew service and tap"
                : "• Not the app itself: this is a development build, not installed with Homebrew",
            "• The WireGuard keys and the mitmproxy certificate. Devices set up with them stop working.",
            "• The bundled mitmproxy, settings, synced GitHub repositories and logs",
            "• The GitHub token in your keychain",
        ]
        if let customAddonFolder {
            lines.append("• The synced repositories in your addon folder \((customAddonFolder as NSString).abbreviatingWithTildeInPath). Everything else in it is kept.")
        } else {
            lines.append("• The addon folder, including any addons you put there")
        }
        lines.append("\nRemove the WireGuard tunnel and the mitmproxy certificate on your iOS device yourself.")
        return lines.joined(separator: "\n")
    }

    private static func script(homebrew: HomebrewInstall?, syncedRepos: [URL]) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // Builds without a bundle (`swift run`) store caches and defaults under their name.
        let bundleID = Bundle.main.bundleIdentifier ?? "MitmTroll"
        var lines = [
            "export PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            // Wait until MitmTroll has quit.
            "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done",
        ]
        if let homebrew {
            let brew = quote(homebrew.brew.path)
            let formula = quote(homebrew.formula)
            lines += [
                "export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1",
                "\(brew) services stop \(formula)",
                "\(brew) uninstall --force \(formula)",
            ]
            if let tap = homebrew.tap, !tap.hasPrefix("homebrew/") {
                // Homebrew only loads formulae from other taps once they're trusted, either
                // the formula or the whole tap. Forget both, before the tap is gone.
                lines += [
                    "\(brew) untrust --formula \(quote("\(tap)/\(homebrew.formula)")) >/dev/null 2>&1",
                    "\(brew) untrust --tap \(quote(tap)) >/dev/null 2>&1",
                    "\(brew) untap \(quote(tap))",
                ]
            }
            // Downloads Homebrew keeps for reinstalls: the source and the mitmproxy release.
            lines += [
                "cache=$(\(brew) --cache)",
                #"rm -f "$cache"/downloads/*--mitmtroll* "$cache"/downloads/*--mitmproxy-*-macos-*.tar.gz"#,
                "rm -f \(quote(homebrew.prefix.appending(path: "var/log/mitmtroll.log").path))",
            ]
        }
        lines += [
            // These two complain when there's nothing to delete, which is fine.
            "/usr/bin/security delete-generic-password "
                + GitHubToken.securityToolArguments.map(quote).joined(separator: " ") + " >/dev/null 2>&1",
            "rm -rf " + (syncedRepos.map(\.path) + [
                Paths.support.path,
                Paths.logFile.deletingLastPathComponent().path,
                "\(home)/Library/Caches/\(bundleID)",
                "\(home)/Library/HTTPStorages/\(bundleID)",
                "\(home)/Library/Saved Application State/\(bundleID).savedState",
            ]).map(quote).joined(separator: " "),
            "defaults delete \(quote(bundleID)) >/dev/null 2>&1",
        ]
        // Every step runs even if one fails; there's nobody to report errors to anymore.
        return lines.joined(separator: "\n")
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacing("'", with: #"'\''"#) + "'"
    }

    /// Runs `script` with /bin/sh in a new session, so it outlives MitmTroll even when launchd
    /// cleans up after the service. Output goes to a log in the temporary folder.
    private static func spawnDetached(_ script: String) throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-uninstall.log").path
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        let arguments = ["/bin/sh", "-c", script].map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/bin/sh", &actions, &attributes, arguments, environ)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
    }
}

/// Where Homebrew installed the running app, if it did.
struct HomebrewInstall {
    let brew: URL
    let prefix: URL
    let formula: String
    /// The tap the formula came from, e.g. "hankvananhalt/mitmtroll".
    let tap: String?

    /// Homebrew runs the app through opt/mitmtroll, a link into Cellar/mitmtroll/<version>.
    static var current: HomebrewInstall? {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        guard let cellar = path.range(of: "/Cellar/") else { return nil }
        let prefix = URL(filePath: String(path[..<cellar.lowerBound]))
        let parts = path[cellar.upperBound...].split(separator: "/")
        guard parts.count >= 2 else { return nil }
        let brew = prefix.appending(path: "bin/brew")
        guard FileManager.default.isExecutableFile(atPath: brew.path) else { return nil }

        let keg = prefix.appending(path: "Cellar/\(parts[0])/\(parts[1])")
        let receipt = (try? Data(contentsOf: keg.appending(path: "INSTALL_RECEIPT.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let tap = (receipt?["source"] as? [String: Any])?["tap"] as? String
        return HomebrewInstall(brew: brew, prefix: prefix, formula: String(parts[0]), tap: tap)
    }
}
