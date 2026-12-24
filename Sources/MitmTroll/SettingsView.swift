import SwiftUI

/// Settings of the proxy on this Mac, mitmweb, and MitmTroll itself: updating, quitting and
/// uninstalling. Unlike the settings next to the QR code, these aren't part of the tunnel
/// configuration, so devices don't need to scan it again.
struct SettingsView: View {
    static let windowID = "settings"

    let proxy: ProxyService
    let addons: AddonLibrary
    let updater: Updater

    var body: some View {
        Form {
            Section {
                Picker("Local network", selection: Binding(
                    get: { proxy.blocksLocalNetwork }, set: { proxy.blocksLocalNetwork = $0 })) {
                    Text("Reachable").tag(false)
                    Text("Blocked").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Whether devices in the tunnel reach your router, a NAS and this Mac's services, or only the internet, as in a guest network. Services on 127.0.0.1 are never reachable. Changing this restarts mitmproxy; devices keep their tunnel.")
                    .captionStyle()
            }

            Section {
                Picker("Status page", selection: Binding(
                    get: { proxy.statusPage }, set: { proxy.statusPage = $0 })) {
                    Text("Off").tag(ProxyService.StatusPage.off)
                    Text("Figures").tag(ProxyService.StatusPage.figures)
                    Text("Details").tag(ProxyService.StatusPage.details)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Devices in the tunnel open it at http://mitmtroll.internal. Figures: how long the proxy has been running, the round trip and how fast DNS answers. Details add the addons, their sections and the end of the log, with the names all devices looked up. Anyone with the tunnel's key can open it. Changing this restarts mitmproxy.")
                    .captionStyle()
            }

            Section {
                // No running indicator: MitmTroll switches back to mitmdump by itself.
                LabeledContent("mitmweb") {
                    Button("Open in Browser") { proxy.openInspector() }
                }
            } footer: {
                Text("Shows every flow in mitmproxy's web interface, on 127.0.0.1:8081 with a token. Opening it restarts mitmproxy; it switches back once no tab has had it open for five minutes.")
                    .captionStyle()
            }

            Section {
                LabeledContent("Version") {
                    HStack {
                        Text(updater.version)
                            .textSelection(.enabled)
                        // Development builds aren't installed with Homebrew and can't update themselves.
                        if updater.homebrew != nil {
                            updateButton
                        }
                    }
                }
                LabeledContent("Source code") {
                    Link("MitmTroll on GitHub", destination: Uninstaller.repositoryURL)
                }
            } footer: {
                if updater.homebrew != nil {
                    Text("MitmTroll checks for updates daily, which tells GitHub your IP address, and marks the gear in the menu when there's one.")
                        .captionStyle()
                }
            }

            Section {
                LabeledContent("Quit MitmTroll") {
                    Button("Quit") { NSApplication.shared.terminate(nil) }
                }
                LabeledContent("Uninstall MitmTroll") {
                    Button("Uninstall…") {
                        Uninstaller.confirmAndUninstall(proxy: proxy, addons: addons)
                    }
                    // Homebrew's lock would stop the uninstall, and the update would start it again.
                    .disabled(updater.state == .updating)
                }
            } footer: {
                Text("After quitting, devices have no tunnel until MitmTroll runs again: `brew services restart mitmtroll`. Uninstalling removes everything except a custom addon folder; remove the tunnel and certificate on your devices yourself.")
                    .captionStyle()
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize()
    }

    private var updateButton: some View {
        Button {
            Task { await updater.checkForUpdate() }
        } label: {
            switch updater.state {
            case .idle: Text(updater.available.map { "Update to \($0)…" } ?? "Check for Updates…")
            case .checking: Text("Checking…")
            case .updating: Text("Updating…")
            }
        }
        .disabled(updater.state != .idle)
    }
}
