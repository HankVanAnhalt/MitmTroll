import Foundation
import Observation

/// When a device last sent something through the tunnel, as recorded by
/// Support/Internal/Activity.py.
///
/// WireGuard has no connected state, so traffic is all there is to go by: an idle device
/// looks the same as a disconnected one. Traffic while all of the user's own devices have
/// their tunnel off means that someone else has the key.
@MainActor @Observable
final class TunnelActivity {
    /// Traffic this recent counts as an active device. Phones in use look up names every
    /// few seconds, so this mostly bridges pauses.
    static let activeWindow: TimeInterval = 120

    private(set) var lastSeen: Date?
    private(set) var isActive = false
    @ObservationIgnored private var timer: Timer?

    func startWatching() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// Checks the file now, e.g. after it was removed along with the keys.
    func update() {
        let date = (try? FileManager.default.attributesOfItem(atPath: Paths.activityFile.path))?[.modificationDate] as? Date
        if date != lastSeen { lastSeen = date }
        let active = date.map { Date.now.timeIntervalSince($0) < Self.activeWindow } ?? false
        if active != isActive { isActive = active }
    }
}
