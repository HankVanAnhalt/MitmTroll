import SwiftUI

// Don't use @State or other SwiftUI macros: their plugin ships only with Xcode, and the
// Homebrew formula has to build with the Command Line Tools alone. Use @Observable models
// or @StateObject instead.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let proxy = ProxyService()
    let addons = AddonLibrary()
    private var sigtermSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `brew services stop` sends SIGTERM, which would otherwise exit without stopping mitmdump.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
        }
        source.resume()
        sigtermSource = source

        proxy.configuration = addons.proxyConfiguration
        addons.onChange = { [unowned self] in proxy.configuration = addons.proxyConfiguration }
        proxy.start()
        addons.startWatching()
        Task { await addons.syncAll() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        proxy.stop()
    }
}

struct MitmTroll: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Info.plist sets LSUIElement for the bundle; this covers `swift run`.
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra("MitmTroll", systemImage: delegate.proxy.isEnabled ? "network" : "network.slash") {
            MenuView(proxy: delegate.proxy, addons: delegate.addons)
        }
        .menuBarExtraStyle(.window)

        Window("Addons", id: AddonsView.windowID) {
            AddonsView(library: delegate.addons)
        }
        .windowResizability(.contentSize)

        Window("Live Log", id: LogView.windowID) {
            LogView(log: delegate.proxy.log)
        }
        .defaultSize(width: 760, height: 420)
    }
}

struct MenuView: View {
    let proxy: ProxyService
    let addons: AddonLibrary
    @StateObject private var menu = MenuState()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            Text(statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 220)

            HStack(spacing: 16) {
                RoundButton(systemImage: proxy.isEnabled ? "pause.fill" : "play.fill") {
                    proxy.isEnabled ? proxy.stop() : proxy.start()
                }
                RoundButton(systemImage: "qrcode", isActive: menu.panel == .connect) { menu.toggle(.connect) }
                RoundButton(systemImage: "puzzlepiece.extension") { show(AddonsView.windowID) }
                RoundButton(systemImage: "ellipsis", isActive: menu.panel == .tools) { menu.toggle(.tools) }
                RoundButton(systemImage: "power") { NSApplication.shared.terminate(nil) }
            }

            switch menu.panel {
            case .connect: ConnectView(proxy: proxy)
            case .tools: tools
            case nil: EmptyView()
            }
        }
        .padding(12)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { menu.size = $0 }
        .background(FitWindowToContent(size: menu.size, menu: menu))
        // When a panel closes, SwiftUI draws the smaller menu once more before the window has
        // shrunk. Centered, it would jump down for that moment; pinned to the top, it stays put.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// "0.1.0" for a release, "HEAD-1a2b3c4" for a build of main, "dev" for `swift run`.
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    /// Tools for a closer look, kept in a panel so the menu stays compact.
    private var tools: some View {
        VStack(spacing: 10) {
            toolButtons
            Text("MitmTroll \(Self.version)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var toolButtons: some View {
        HStack(spacing: 16) {
            // No running indicator: MitmTroll switches back to mitmdump by itself.
            RoundButton(systemImage: "rectangle.and.text.magnifyingglass") { proxy.openInspector() }
                .help("mitmweb")
            RoundButton(systemImage: "text.alignleft") { show(LogView.windowID) }
                .help("Live Log")
            RoundButton(systemImage: "chevron.left.forwardslash.chevron.right") {
                NSWorkspace.shared.open(Uninstaller.repositoryURL)
            }
            .help("MitmTroll on GitHub")
            RoundButton(systemImage: "trash") {
                Uninstaller.confirmAndUninstall(proxy: proxy, addons: addons)
            }
            .help("Uninstall MitmTroll…")
        }
    }

    private func show(_ windowID: String) {
        openWindow(id: windowID)
        // A menu bar app isn't active by default, so the window would open behind others.
        NSApplication.shared.activate()
    }

    private var statusText: String {
        switch proxy.state {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running where proxy.isInspecting && proxy.inspectorURL == nil: "Starting mitmweb…"
        case .running: "WireGuard on port \(ProxyService.wireGuardPort)"
        case .restarting(let message), .failed(let message): message
        }
    }
}

/// QR code and instructions for connecting an iPhone through the WireGuard app.
struct ConnectView: View {
    let proxy: ProxyService
    @StateObject private var settings = ConnectSettings()

    private static let port = ProxyService.wireGuardPort

    var body: some View {
        VStack(spacing: 8) {
            labeled("Tunnel") {
                Picker("Tunnel", selection: $settings.splitTunnel) {
                    Text("All traffic").tag(false)
                    Text("Decrypted hosts").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Which traffic the device sends through the tunnel")
            }

            labeled("Endpoint (leave empty for this Mac)") {
                TextField("Endpoint", text: $settings.endpoint, prompt: Text("Public address, e.g. a VPS"))
                    .textFieldStyle(.roundedBorder)
                    .help("Address devices connect to. Leave empty for this Mac's address on the local network"
                        + (WireGuard.lanAddress().map { " (\($0))" } ?? "")
                        + ", or enter the public address of a relay or of your router.")
            }

            if proxy.state == .running, let config, let qrCode = WireGuard.qrCode(for: config) {
                Image(nsImage: qrCode)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                caption(settings.splitTunnel
                    ? "Only DNS lookups and decrypted hosts go through the tunnel. Everything else goes straight to the internet."
                    : "All of the device's traffic goes through the tunnel.")
                caption("Scan with the WireGuard app, again after changing the settings above. The first time, also open mitm.it on the iPhone, install the profile and enable full trust under Settings › General › About › Certificate Trust Settings.")
            } else {
                caption(waitingText)
            }
        }
        .frame(width: 220)
        .task(id: proxy.state) {
            // mitmdump writes its keys shortly after it starts, and nothing else announces that.
            while proxy.state == .running, config == nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                settings.objectWillChange.send()
            }
        }
    }

    /// nil until mitmdump has written its keys.
    private var config: String? {
        WireGuard.clientConfig(
            port: Self.port, splitTunnel: settings.splitTunnel,
            endpoint: WireGuard.endpoint(settings.endpoint, defaultPort: Self.port))
    }

    private var waitingText: String {
        switch proxy.state {
        case .stopped: "The proxy is paused."
        case .starting, .running: "Waiting for mitmproxy…"
        case .restarting(let message), .failed(let message): "mitmproxy isn't running: \(message)"
        }
    }

    private func labeled(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What goes into the QR code besides the keys, kept across launches.
@MainActor
final class ConnectSettings: ObservableObject {
    private static let splitTunnelKey = "splitTunnel"
    private static let endpointKey = "endpoint"

    @Published var splitTunnel: Bool {
        didSet { UserDefaults.standard.set(splitTunnel, forKey: Self.splitTunnelKey) }
    }
    /// As typed; empty means this Mac's LAN address.
    @Published var endpoint: String {
        didSet { UserDefaults.standard.set(endpoint, forKey: Self.endpointKey) }
    }

    init() {
        splitTunnel = UserDefaults.standard.bool(forKey: Self.splitTunnelKey)
        endpoint = UserDefaults.standard.string(forKey: Self.endpointKey) ?? ""
    }
}

/// Which panel the menu shows below its buttons. Only one at a time, to keep it compact.
enum MenuPanel {
    case connect
    case tools
}

/// State of MenuView, standing in for @State (see the note at the top).
@MainActor
final class MenuState: ObservableObject {
    @Published var panel: MenuPanel?
    /// The menu's size, measured for FitWindowToContent.
    @Published var size = CGSize.zero {
        didSet { sizes[panel] = size }
    }
    /// The menu's window, once FitWindowToContent has found it.
    weak var window: NSWindow?
    /// The last measured size for each panel (nil: no panel).
    private var sizes: [MenuPanel?: CGSize] = [:]

    func toggle(_ panel: MenuPanel) {
        let next = self.panel == panel ? nil : panel
        self.panel = next
        // Resize right away instead of waiting for FitWindowToContent. That one only runs
        // after SwiftUI has drawn the smaller menu once in the large window, which shows as a
        // flash of empty space. Laying out now applies the change to the window's content
        // immediately, so the content and the window change together, before anything is drawn.
        // (Shrinking before the change doesn't work: the window grows back to fit the content.)
        if let window, let target = sizes[next] {
            window.contentView?.layoutSubtreeIfNeeded()
            FitWindowToContent.fit(window, to: target)
        }
    }
}

/// Resizes the menu's window to its content.
///
/// The window of a MenuBarExtra grows with its content but doesn't shrink back, so closing
/// a panel would leave empty space. The top edge stays put, under the menu bar.
struct FitWindowToContent: NSViewRepresentable {
    let size: CGSize
    let menu: MenuState

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let size = size
        let menu = menu
        // The window is only reachable once the view is in it, after this update.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            menu.window = window
            if size != .zero { Self.fit(window, to: size) }
        }
    }

    static func fit(_ window: NSWindow, to size: CGSize) {
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.height - size.height) > 0.5 || abs(content.width - size.width) > 0.5 else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
        frame.origin.y = window.frame.maxY - frame.height
        window.setFrame(frame, display: true)
    }
}

/// Icon button with a round highlight on hover, and a tint while `isActive`.
struct RoundButton: View {
    let systemImage: String
    var isActive = false
    let action: () -> Void
    @StateObject private var hovering = Flag()

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(isActive ? Color.accentColor : .primary)
                .frame(width: 44, height: 44)
                .background(Circle().fill(isActive
                    ? Color.accentColor.opacity(hovering.value ? 0.25 : 0.15)
                    : Color.primary.opacity(hovering.value ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering.value = $0 }
    }
}

/// View-local boolean, standing in for @State (see the note at the top).
final class Flag: ObservableObject {
    @Published var value: Bool

    init(_ value: Bool = false) {
        self.value = value
    }
}

MitmTroll.main()
