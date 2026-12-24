import Foundation

/// Finds mitmproxy's tools, unpacking the archive that scripts/bundle.sh embeds in the app if needed.
///
/// The archive is unpacked outside the app bundle so that nothing that rewrites the bundle
/// (such as Homebrew's install steps) can touch mitmproxy's notarized binaries.
enum MitmproxyRuntime {
    struct UnpackError: LocalizedError {
        let status: Int32
        var errorDescription: String? { "Unpacking mitmproxy failed (tar exited with \(status))" }
    }

    enum Tool: String {
        /// Runs without a user interface and keeps no flows in memory.
        case mitmdump
        /// Adds a web interface and keeps every flow in memory.
        case mitmweb
    }

    static let root = Paths.support.appending(path: "runtime")

    /// The proxy and the addon options reader ask at the same time on the first launch of a
    /// new release, and two unpacks would remove each other's files.
    private static let lock = NSLock()

    /// Blocks while unpacking (a second or two, once per mitmproxy release), so call it off
    /// the main thread.
    static func executable(_ tool: Tool) throws -> URL? {
        guard let directory = try lock.withLock({ try binDirectory() }) else { return nil }
        let url = directory.appending(path: tool.rawValue)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func binDirectory() throws -> URL? {
        if let archive = embeddedArchive() {
            return try unpack(archive).appending(path: "mitmproxy.app/Contents/MacOS")
        }
        // `swift run` has no bundle. Use the folder of MITMTROLL_MITMDUMP, or the release that
        // a bundled build (scripts/bundle.sh, Homebrew) has unpacked on an earlier launch.
        if let path = ProcessInfo.processInfo.environment["MITMTROLL_MITMDUMP"] {
            return URL(filePath: path).deletingLastPathComponent()
        }
        let releases = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return releases
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .map { $0.appending(path: "mitmproxy.app/Contents/MacOS") }
            .first { FileManager.default.isExecutableFile(atPath: $0.appending(path: "mitmdump").path) }
    }

    private static func embeddedArchive() -> URL? {
        guard let resources = Bundle.main.resourceURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: resources.path)
        else { return nil }
        return names
            .first { $0.hasPrefix("mitmproxy-") && $0.hasSuffix(".tar.gz") }
            .map { resources.appending(path: $0) }
    }

    /// Unpacks into runtime/<archive name>/ unless that's already done, and removes other releases.
    private static func unpack(_ archive: URL) throws -> URL {
        let fm = FileManager.default
        let release = root.appending(path: String(archive.lastPathComponent.dropLast(".tar.gz".count)))
        let mitmdump = release.appending(path: "mitmproxy.app/Contents/MacOS/mitmdump")
        if fm.isExecutableFile(atPath: mitmdump.path) { return release }

        // Unpack next to the target and rename, so an interrupted unpack is never picked up.
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appending(path: ".unpacking-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let status = try Command.run("/usr/bin/tar", ["-xzf", archive.path, "-C", staging.path]).status
        guard status == 0 else { throw UnpackError(status: status) }

        try? fm.removeItem(at: release)
        try fm.moveItem(at: staging, to: release)

        // Older releases and leftovers of interrupted unpacks.
        for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent != release.lastPathComponent {
            try? fm.removeItem(at: old)
        }
        return release
    }
}
