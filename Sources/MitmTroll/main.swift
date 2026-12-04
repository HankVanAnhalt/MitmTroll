import SwiftUI

// Don't use @State or other SwiftUI macros: their plugin ships only with Xcode, and the
// Homebrew formula has to build with the Command Line Tools alone. Use @Observable models
// or @StateObject instead.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let proxy = ProxyService()
    let addons = AddonLibrary()
    let activity = TunnelActivity()
    let traffic = TunnelTraffic()
    let updater = Updater()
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
        activity.startWatching()
        updater.startCheckingDaily()
        Task { await addons.syncAll() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        proxy.stop(waitForExit: true)
    }
}

struct MitmTroll: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Info.plist sets LSUIElement for the bundle; this covers `swift run`.
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra("MitmTroll", systemImage: menuBarSymbol) {
            MenuView(proxy: delegate.proxy, addons: delegate.addons, activity: delegate.activity,
                     traffic: delegate.traffic, updater: delegate.updater)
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

    /// Shows at a glance whether a device is using the tunnel, also when that's unexpected.
    private var menuBarSymbol: String {
        guard delegate.proxy.isEnabled else { return "network.slash" }
        return delegate.activity.isActive ? "dot.radiowaves.left.and.right" : "network"
    }
}

struct MenuView: View {
    let proxy: ProxyService
    let addons: AddonLibrary
    let activity: TunnelActivity
    let traffic: TunnelTraffic
    let updater: Updater
    @StateObject private var menu = MenuState()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                heading
                statusLine
                    .frame(maxWidth: 220)
            }

            // Each icon has room for its round highlight above it, which reads as part of the
            // gap; pulled up by that much, the status line sits midway between title and icons.
            HStack(spacing: 16) {
                RoundButton(systemImage: proxy.isEnabled ? "pause.fill" : "play.fill") {
                    proxy.isEnabled ? proxy.stop() : proxy.start()
                }
                RoundButton(systemImage: "qrcode", isActive: menu.panel == .connect) { menu.toggle(.connect) }
                RoundButton(systemImage: "puzzlepiece.extension") { show(AddonsView.windowID) }
                // The update button is in the tools, so point out an update here too.
                RoundButton(systemImage: "ellipsis", isActive: menu.panel == .tools,
                            hasBadge: updater.available != nil && menu.panel != .tools) { menu.toggle(.tools) }
                RoundButton(systemImage: "power") { NSApplication.shared.terminate(nil) }
            }
            .padding(.top, -6)

            switch menu.panel {
            case .connect: ConnectView(proxy: proxy, activity: activity).transition(Self.panelTransition)
            case .tools: tools.transition(Self.panelTransition)
            case nil: EmptyView()
            }
        }
        // Hides a panel while it slides in from below.
        .clipped()
        // In the top right corner, across the whole menu. A row of its own wouldn't reach
        // the right edge: the menu sizes itself to its content, so it wouldn't stretch.
        .overlay(alignment: .topTrailing) {
            Text(updater.version)
                .font(.caption2.weight(.light))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help("MitmTroll \(updater.version)")
        }
        .padding(12)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { menu.size = $0 }
        // A status line makes every panel taller than measured before.
        .onChange(of: statusText) { menu.forgetSizes() }
        // Measured only while the menu is open and shows the rates; each reading starts
        // nettop once.
        .onChange(of: menu.isVisible && isInUse, initial: true) { _, shown in
            if shown {
                traffic.start { [proxy] in proxy.processID }
            } else {
                traffic.stop()
            }
        }
        .background(FitWindowToContent(size: menu.size, menu: menu))
        // When a panel closes, SwiftUI draws the smaller menu once more before the window has
        // shrunk. Centered, it would jump down for that moment; pinned to the top, it stays put.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// A panel slides up into place when it opens, from below the menu's bottom edge, which
    /// clips it on the way (see `body`). Not a fade: half-transparent, the text fields and
    /// the segmented control lose their translucent background and turn black. It closes at
    /// once: the window shrinks before the smaller menu is drawn (see MenuState.toggle), so
    /// there'd be nothing left to see.
    private static let panelTransition = AnyTransition.asymmetric(
        insertion: .move(edge: .bottom).animation(.easeOut(duration: 0.4)),
        removal: .identity)

    /// The name. The version is in the top right corner, see `body`.
    private var heading: some View {
        Text("\(Text("MitmTroll").font(.system(size: 19, weight: .bold))) by \(Text("HÆNK.").font(.title3))")
            .fixedSize()
            // Room for the version above.
            .padding(.top, 10)
    }

    /// One line, with a colored dot, for whatever matters most: an update, the proxy's state
    /// if it isn't running normally, or else whether a device is using the tunnel, and while
    /// one does, how fast.
    private var statusLine: some View {
        // Redraws now and then, so that "2 minutes ago" moves on while the menu is open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            Group {
                if isInUse {
                    inUseStatus
                } else {
                    let (color, text) = status
                    // The dot is part of the text, so that it stays at the start when a message wraps.
                    Text("\(Self.dot(color))  \(text)")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: isInUse)
        }
        .help(proxy.state == .running && updater.state == .idle
            ? "Green while a device sends traffic through the tunnel, with how fast, as the device sees it: ↓ what it receives, ↑ what it sends. If it lights up while all your devices have their tunnel off, someone else has the key: make new ones in the QR code panel."
            : "")
    }

    private static func dot(_ color: Color) -> Text {
        Text(Image(systemName: "circle.fill")).font(.system(size: 8)).foregroundStyle(color)
    }

    /// Whether a device uses the tunnel while the proxy runs as it should.
    private var isInUse: Bool { statusText == nil && activity.isActive }

    /// The green dot, then a sentence until the first rate is measured, then the rates. Both
    /// lie on top of each other, so the line is as wide as the wider of them throughout and
    /// the dot stays put when one fades into the other.
    private var inUseStatus: some View {
        let rates = traffic.rates
        return HStack(spacing: 6) {
            Self.dot(.green)
            ZStack(alignment: .leading) {
                Text("A device is using the tunnel")
                    .opacity(rates == nil ? 1 : 0)
                trafficRates(rates ?? .init(down: 0, up: 0))
                    .opacity(rates == nil ? 0 : 1)
            }
            .animation(.easeInOut(duration: 0.3), value: rates == nil)
        }
    }

    /// Both rates, arrows in the middle: "1.2 MB/s ↓ ↑ 80 kB/s". Each rate has the room of the
    /// widest one it can be, so the line keeps its width; the left one ends at the arrows,
    /// the right one starts there.
    private func trafficRates(_ rates: TunnelTraffic.Rates) -> some View {
        HStack(spacing: 4) {
            rate(rates.down, alignment: .trailing)
            HStack(spacing: 4) {
                Text("↓")
                Text("↑")
            }
            rate(rates.up, alignment: .leading)
        }
    }

    private func rate(_ bytesPerSecond: Double, alignment: Alignment) -> some View {
        let (number, unit) = TunnelTraffic.parts(bytesPerSecond)
        return ZStack(alignment: alignment) {
            Self.rateText("999.9", "MB/s").hidden()
            Self.rateText(number, unit)
                // Only the number rolls over to a new reading.
                .animation(.smooth(duration: 0.25), value: number)
        }
    }

    private static func rateText(_ number: String, _ unit: String) -> some View {
        HStack(spacing: 3) {
            Text(number)
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(unit)
        }
    }

    private var status: (Color, String) {
        if let statusText {
            let color: Color = switch proxy.state {
            case _ where updater.state == .updating: .blue
            case .stopped: .secondary.opacity(0.4)
            case .starting, .running: .yellow
            case .restarting, .failed: .red
            }
            return (color, statusText)
        }
        guard let lastSeen = activity.lastSeen else {
            return (.secondary.opacity(0.4), "No device has used the tunnel yet")
        }
        return (.secondary.opacity(0.4), "Last used \(lastSeen.relativeDescription)")
    }

    /// Tools for a closer look, kept in a panel so the menu stays compact.
    private var tools: some View {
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
            // Development builds aren't installed with Homebrew and can't update themselves.
            if updater.homebrew != nil {
                RoundButton(systemImage: updater.state == .idle ? "arrow.down.circle" : "hourglass",
                            hasBadge: updater.available != nil && updater.state == .idle) {
                    Task { await updater.checkForUpdate() }
                }
                .help(updater.state == .updating ? "Updating…"
                    : updater.available.map { "Update to \($0)…" } ?? "Check for updates…")
            }
            RoundButton(systemImage: "trash") {
                Uninstaller.confirmAndUninstall(proxy: proxy, addons: addons)
            }
            // Homebrew's lock would stop the uninstall, and the update would start it again.
            .disabled(updater.state == .updating)
            .help(updater.state == .updating ? "Uninstalling waits until the update is done" : "Uninstall MitmTroll…")
        }
    }

    private func show(_ windowID: String) {
        openWindow(id: windowID)
        // A menu bar app isn't active by default, so the window would open behind others.
        NSApplication.shared.activate()
    }

    /// nil while everything runs as it should; the status line shows the tunnel's use then.
    private var statusText: String? {
        // Short enough for one line, so that the menu keeps its height.
        if updater.state == .updating { return "Updating, then restarting…" }
        return switch proxy.state {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running where proxy.isInspecting && proxy.inspectorURL == nil: "Starting mitmweb…"
        case .running: nil
        case .restarting(let message), .failed(let message): message
        }
    }
}

/// Settings and QR code for connecting an iPhone through the WireGuard app.
struct ConnectView: View {
    let proxy: ProxyService
    let activity: TunnelActivity
    @StateObject private var model = ConnectModel()

    var body: some View {
        VStack(spacing: 8) {
            labeled("Tunnel") {
                Picker("Tunnel", selection: $model.splitTunnel) {
                    Text("All traffic").tag(false)
                    Text("Decrypted hosts").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Which traffic the device sends through the tunnel")
            }
            // Both texts take up room, so that switching doesn't change the menu's height.
            ZStack(alignment: .top) {
                caption("Only DNS lookups and decrypted hosts go through the tunnel. Everything else goes straight to the internet.")
                    .opacity(model.splitTunnel ? 1 : 0)
                caption("All of the device's traffic goes through the tunnel.")
                    .opacity(model.splitTunnel ? 0 : 1)
            }

            labeled("Local network") {
                Picker("Local network", selection: Binding(
                    get: { proxy.blocksLocalNetwork }, set: { proxy.blocksLocalNetwork = $0 })) {
                    Text("Reachable").tag(false)
                    Text("Blocked").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Whether devices in the tunnel reach the router, a NAS and this Mac's services, or only the internet. Restarts mitmproxy; the QR code stays the same.")
            }

            labeled("Endpoint (leave empty for this Mac)") {
                TextField("Endpoint", text: $model.endpoint, prompt: Text("Public address, e.g. a VPS"))
                    .textFieldStyle(.roundedBorder)
                    .help("Address devices connect to. Leave empty for this Mac's address on the local network"
                        + (WireGuard.lanAddress().map { " (\($0))" } ?? "")
                        + ", or enter the public address of a relay or of your router.")
            }

            // The same size with or without the QR code, so that the menu doesn't jump when it
            // hides, e.g. on the first key typed into the endpoint.
            qrCodeArea
                .frame(width: 220, height: 220)
            caption("Scan with the WireGuard app. The first time, also open mitm.it on the iPhone, install the profile and enable full trust under Settings › General › About › Certificate Trust Settings.")
            Button("New Keys…", action: confirmNewKeys)
                .buttonStyle(.link)
                .font(.caption)
                .help("Replaces the tunnel's keys, so that only devices that scan the new QR code can connect")
        }
        .frame(width: 220)
    }

    private func confirmNewKeys() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Make new WireGuard keys?"
        alert.informativeText = "Do this if someone else may have seen the QR code, or if the tunnel is used while all your devices have it off.\n\nEvery device stops working until it scans the new QR code. The mitmproxy certificate stays, so there's no need to install it again."
        alert.addButton(withTitle: "Make New Keys").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.hideQRCode()
        proxy.makeNewKeys()
        activity.update()
    }

    @ViewBuilder private var qrCodeArea: some View {
        if proxy.state == .running, let qrCode = model.qrCode {
            Image(nsImage: qrCode)
                .interpolation(.none)
                .resizable()
        } else {
            VStack(spacing: 10) {
                Image(systemName: "qrcode")
                    .font(.system(size: 44))
                    .foregroundStyle(.tertiary)
                if proxy.state == .running {
                    Button(model.isGenerating ? "Waiting for mitmproxy…" : "Show QR Code") {
                        Task { await model.generateQRCode() }
                    }
                    .disabled(model.isGenerating)
                    caption(model.problem ?? "It holds the tunnel's key. Treat it like a password: anyone who has it can use the tunnel, and through it your network.")
                } else {
                    caption(waitingText)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        }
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
            Text(label).captionStyle()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .captionStyle()
            .multilineTextAlignment(.center)
    }
}

/// The connect panel's settings, kept across launches, and the QR code made from them.
@MainActor
final class ConnectModel: ObservableObject {
    private static let splitTunnelKey = "splitTunnel"
    private static let endpointKey = "endpoint"

    @Published var splitTunnel: Bool {
        didSet {
            UserDefaults.standard.set(splitTunnel, forKey: Self.splitTunnelKey)
            qrCode = nil
        }
    }
    /// As typed; empty means this Mac's LAN address.
    @Published var endpoint: String {
        didSet {
            UserDefaults.standard.set(endpoint, forKey: Self.endpointKey)
            qrCode = nil
        }
    }
    /// Only made on request, as it holds the tunnel's key, and dropped when a setting changes,
    /// so that it never shows outdated settings.
    @Published private(set) var qrCode: NSImage?
    @Published private(set) var isGenerating = false
    /// Why there's no QR code, after trying.
    @Published private(set) var problem: String?

    init() {
        splitTunnel = UserDefaults.standard.bool(forKey: Self.splitTunnelKey)
        endpoint = UserDefaults.standard.string(forKey: Self.endpointKey) ?? ""
    }

    /// E.g. once its keys are no longer valid.
    func hideQRCode() {
        qrCode = nil
    }

    func generateQRCode() async {
        isGenerating = true
        problem = nil
        defer { isGenerating = false }
        let port = ProxyService.wireGuardPort
        // mitmdump writes its keys shortly after it starts. Give it a few seconds.
        for _ in 0..<20 {
            if let config = WireGuard.clientConfig(
                port: port, splitTunnel: splitTunnel, endpoint: WireGuard.endpoint(endpoint, defaultPort: port)) {
                qrCode = WireGuard.qrCode(for: config)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        problem = "mitmproxy hasn't created its keys yet. See the Live Log, then try again."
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
    /// Whether the menu's window is on screen.
    @Published private(set) var isVisible = false
    /// The menu's size, measured for FitWindowToContent.
    @Published var size = CGSize.zero {
        didSet { sizes[panel] = size }
    }
    /// The menu's window, once FitWindowToContent has found it.
    weak var window: NSWindow? {
        didSet { if window !== oldValue { fitWhenShown() } }
    }
    /// The last measured size for each panel (nil: no panel).
    private var sizes: [MenuPanel?: CGSize] = [:]
    private var shownObserver: NSObjectProtocol?

    /// For when the content's height changed for every panel, e.g. by a status line: the
    /// sizes measured before would cut the menu off at the bottom.
    func forgetSizes() {
        sizes = [:]
    }

    /// The menu's window is kept while the menu is closed, and shows again with the frame it
    /// had. If the content changed in between, e.g. a status line appeared during an update,
    /// it would be cut off, so fit the window again whenever it shows.
    private func fitWhenShown() {
        if let shownObserver { NotificationCenter.default.removeObserver(shownObserver) }
        shownObserver = nil
        guard let window else { return }
        isVisible = window.occlusionState.contains(.visible)
        shownObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                let visible = window.occlusionState.contains(.visible)
                if visible != self.isVisible { self.isVisible = visible }
                guard visible, self.size != .zero else { return }
                FitWindowToContent.fit(window, to: self.size)
            }
        }
    }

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
    /// A dot in the corner, for something new, such as an update.
    var hasBadge = false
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
                .overlay(alignment: .topTrailing) {
                    if hasBadge {
                        Circle().fill(Color.red).frame(width: 9, height: 9).offset(x: -5, y: 5)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering.value = $0 }
    }
}

extension Date {
    /// E.g. "2 minutes ago". In English like the rest of the interface, whatever the Mac's language.
    var relativeDescription: String {
        formatted(.relative(presentation: .named).locale(Locale(identifier: "en")))
    }
}

extension View {
    /// Small, secondary text that wraps instead of being cut off.
    func captionStyle() -> some View {
        font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// View-local boolean, standing in for @State (see the note at the top).
final class Flag: ObservableObject {
    @Published var value: Bool

    init(_ value: Bool = false) {
        self.value = value
    }
}

/// One MitmTroll per user. A second one would stop the first one's mitmdump: both use the
/// same pid file, port and settings. The lock goes away with the process, also after a crash.
enum SingleInstance {
    nonisolated(unsafe) private static var descriptor: Int32 = -1

    static func claim() -> Bool {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        descriptor = open(Paths.support.appending(path: "MitmTroll.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) == 0
    }
}

if !SingleInstance.claim() {
    // Started by launchd as a Homebrew service, nobody would see an alert; a successful exit
    // keeps launchd from starting it again.
    let job = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? ""
    if !(job.hasPrefix("homebrew.mxcl.") || job.hasPrefix("sh.brew.")) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.messageText = "MitmTroll is already running"
        alert.informativeText = "Its icon is in the menu bar."
        NSApplication.shared.activate()
        alert.runModal()
    }
    exit(0)
}

MitmTroll.main()
