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
        // What addons saved goes too, with the rest of Application Support/MitmTroll. Named
        // with its size, and shown on request, so that whoever wants to keep some copies it first.
        let saved = AddonFiles(folder: Paths.addonFiles).summary().flatMap { $0.count > 0 ? $0 : nil }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Uninstall MitmTroll?"
        alert.informativeText = description(homebrew: homebrew, customAddonFolder: addons.settings.folder, saved: saved)
        let uninstallButton = alert.addButton(withTitle: "Uninstall")
        uninstallButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if saved != nil {
            alert.addButton(withTitle: "Show Files…")
        }
        NSApplication.shared.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: break
        case .alertThirdButtonReturn:
            NSWorkspace.shared.open(Paths.addonFiles)
            return
        default: return
        }
        // In a custom addon folder, only the synced repositories go; the default folder goes
        // entirely, with the rest of Application Support/MitmTroll.
        let syncedRepos = addons.settings.folder == nil ? [] : addons.settings.repos.map(addons.directory(of:))
        uninstall(proxy: proxy, homebrew: homebrew, syncedRepos: syncedRepos)
    }

    static func uninstall(proxy: ProxyService, homebrew: HomebrewInstall?, syncedRepos: [URL]) {
        proxy.stop(waitForExit: true)
        do {
            _ = try Command.spawnDetached(
                script(homebrew: homebrew, syncedRepos: syncedRepos),
                log: FileManager.default.temporaryDirectory.appending(path: "mitmtroll-uninstall.log"))
        } catch {
            let failure = NSAlert(error: error)
            failure.messageText = "MitmTroll couldn't start uninstalling."
            failure.runModal()
            return
        }
        NSApplication.shared.terminate(nil)
    }

    private static func description(homebrew: HomebrewInstall?, customAddonFolder: String?, saved: AddonFiles.Summary?) -> String {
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
        if let saved {
            lines.append("• Files that addons saved: \(saved.text)")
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
            let brew = Command.shellQuote(homebrew.brew.path)
            let formula = Command.shellQuote(homebrew.formula)
            lines += [
                "export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1",
                "\(brew) services stop \(formula)",
                "\(brew) uninstall --force \(formula)",
            ]
            if let tap = homebrew.tap, !tap.hasPrefix("homebrew/") {
                // Homebrew only loads formulae from other taps once they're trusted, either
                // the formula or the whole tap. Forget both, before the tap is gone.
                lines += [
                    "\(brew) untrust --formula \(Command.shellQuote("\(tap)/\(homebrew.formula)")) >/dev/null 2>&1",
                    "\(brew) untrust --tap \(Command.shellQuote(tap)) >/dev/null 2>&1",
                    "\(brew) untap \(Command.shellQuote(tap))",
                ]
            }
            // Downloads Homebrew keeps for reinstalls: the source and the mitmproxy release.
            lines += [
                "cache=$(\(brew) --cache)",
                #"rm -f "$cache"/downloads/*--mitmtroll* "$cache"/downloads/*--mitmproxy-*-macos-*.tar.gz"#,
                "rm -f \(Command.shellQuote(homebrew.prefix.appending(path: "var/log/mitmtroll.log").path))",
            ]
        }
        // Built up in steps: older compilers give up on this as a single expression.
        let token = GitHubToken.securityToolArguments.map(Command.shellQuote).joined(separator: " ")
        let paths: [String] = syncedRepos.map(\.path) + [
            Paths.support.path,
            Paths.logFile.deletingLastPathComponent().path,
            "\(home)/Library/Caches/\(bundleID)",
            "\(home)/Library/HTTPStorages/\(bundleID)",
            "\(home)/Library/Saved Application State/\(bundleID).savedState",
        ]
        let quotedPaths = paths.map(Command.shellQuote).joined(separator: " ")
        // These two complain when there's nothing to delete, which is fine.
        lines.append("/usr/bin/security delete-generic-password \(token) >/dev/null 2>&1")
        lines.append("rm -rf \(quotedPaths)")
        lines.append("defaults delete \(Command.shellQuote(bundleID)) >/dev/null 2>&1")
        // Every step runs even if one fails; there's nobody to report errors to anymore.
        return lines.joined(separator: "\n")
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
