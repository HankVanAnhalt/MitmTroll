import AppKit
import Observation

/// An addon found in the addon folder or in a GitHub repository.
struct AddonFile: Identifiable, Equatable {
    /// Source and file name, e.g. "folder/Example.py" or "github:owner/repo/Example.py".
    let id: String
    let url: URL
    /// "Addon Folder" or "owner/repo".
    let source: String
    let header: AddonHeader
    let modified: Date

    var name: String { header.name ?? url.deletingPathExtension().lastPathComponent }
}

/// The header at the top of an addon file:
///
///     #!name = Example
///     #!desc = Rewrites the example API.
///     #!hostname = api.example.com, *.cdn.example.com
///     #!files = example
///
/// `#!hostname` lists the hosts the addon needs decrypted. `*` matches any characters.
/// `#!files` names the addon's folder in Paths.addonFiles, where it saves files. The addon
/// finds it with `addon_files(__file__)` from Support/Internal/mitmtroll.py.
struct AddonHeader: Equatable {
    var name: String?
    var description: String?
    var hosts: [String] = []
    /// The `#!files` folder's name, if it is a valid one.
    var files: String?
    /// What `#!files` says, if it isn't a single valid folder name.
    var invalidFiles: String?

    /// Reads `#!key = value` lines from the comments at the top of the file. The first line
    /// that isn't a comment (usually the docstring) ends the header. Several `#!hostname`
    /// lines add up.
    init(fileAt url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let data = try? handle.read(upToCount: 16_384)
        else { return }
        try? handle.close()
        // isNewline, as "\r\n" is a single Character that "\n" doesn't split; Python, which
        // runs the file, takes both, and a byte order mark too.
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var folders: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard line.hasPrefix("#") else { break }
            guard line.hasPrefix("#!"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[line.index(line.startIndex, offsetBy: 2)..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "name": name = value
            case "desc": description = value
            case "hostname":
                hosts += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "files": folders.append(value)
            default: break
            }
        }
        // One folder per addon; it can hold subfolders.
        if let folder = folders.first {
            if folders.allSatisfy({ $0 == folder }), Self.isFolderName(folder) {
                files = folder
            } else {
                invalidFiles = folders.joined(separator: ", ")
            }
        }
    }

    /// The `#!files` folder.
    var filesFolder: URL? {
        files.map { Paths.addonFiles.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// A name for a folder directly in Paths.addonFiles. MitmTroll deletes what's in that
    /// folder when asked to, so nothing may lead out of it.
    static func isFolderName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
    }

    /// Hosts as patterns for mitmproxy's `allow_hosts`, which searches "host:port".
    /// A host without a port matches any port.
    var allowHostPatterns: [String] {
        hosts.map { host in
            let hasPort = host.range(of: #":\d+$"#, options: .regularExpression) != nil
            return "^\(Self.pattern(for: host))" + (hasPort ? "$" : #":\d+$"#)
        }
    }

    /// Hosts as patterns for SplitTunnel.py, which matches host names from DNS lookups.
    /// A host with a port gets routed through the tunnel on every port.
    var splitTunnelPatterns: [String] {
        hosts.map { host in
            let name = host.replacingOccurrences(of: #":\d+$"#, with: "", options: .regularExpression)
            return "^\(Self.pattern(for: name))$"
        }
    }

    private static func pattern(for host: String) -> String {
        NSRegularExpression.escapedPattern(for: host.lowercased())
            .replacingOccurrences(of: "\\*", with: "[^:]*")
            .replacingOccurrences(of: "\\?", with: "[^:]")
    }
}

/// A GitHub repository whose files are synced into Application Support.
struct GitHubRepo: Codable, Identifiable, Equatable, Sendable {
    var owner: String
    var repo: String
    /// Branch or tag; nil means the default branch.
    var ref: String?
    /// Folder within the repository that holds the addons; "" for the top level.
    var subdirectory = ""
    var updatedAt: Date?

    var id: String { "\(owner)/\(repo)" }

    /// Accepts "owner/repo", github.com/<owner>/<repo> and github.com/<owner>/<repo>/tree/<ref>[/<folder>].
    /// Refs containing "/" aren't supported.
    init?(url text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String]
        if let url = URL(string: text), let host = url.host()?.lowercased() {
            guard host == "github.com" || host == "www.github.com" else { return nil }
            parts = url.pathComponents.filter { $0 != "/" }
        } else {
            parts = text.split(separator: "/").map(String.init)
            guard parts.count == 2 else { return nil }
        }
        guard parts.count >= 2 else { return nil }
        owner = parts[0]
        repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        if parts.count >= 4, parts[2] == "tree" {
            ref = parts[3]
            subdirectory = parts[4...].joined(separator: "/")
        } else if parts.count > 2 {
            return nil
        }
        guard isValid else { return nil }
    }

    /// Whether every name is one GitHub allows, without "." or "..". They become paths in the
    /// addon folder and the download URL, and URL decoding can turn "%2F" into a "/" inside a
    /// name, so nothing else may get through.
    var isValid: Bool {
        guard Self.isSafeName(owner), Self.isSafeName(repo) else { return false }
        if let ref, !Self.isSafeName(ref) { return false }
        guard !subdirectory.isEmpty else { return true }
        for part in subdirectory.split(separator: "/", omittingEmptySubsequences: false) {
            if !Self.isSafeName(String(part)) { return false }
        }
        return true
    }

    private static let allowedInNames = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    private static func isSafeName(_ name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." { return false }
        return name.unicodeScalars.allSatisfy { allowedInNames.contains($0) }
    }

    var tarballURL: URL? {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/tarball" + (ref.map { "/\($0)" } ?? ""))
    }

    var label: String {
        id + (ref.map { " @ \($0)" } ?? "") + (subdirectory.isEmpty ? "" : " / \(subdirectory)")
    }

    /// The subfolder of the addon folder that MitmTroll syncs this repository into.
    var folderName: String { "\(owner)-\(repo)" }
}

/// Addon folder, GitHub repositories and the addons found in them.
@MainActor @Observable
final class AddonLibrary {
    struct Settings: Codable, Equatable {
        /// nil means the default folder in Application Support.
        var folder: String?
        var repos: [GitHubRepo] = []
        /// Addons switched off. Built-in addons start switched on, all others switched off.
        var disabled: Set<String> = []
        /// Addons from repositories that MitmTroll has come across. Any other one is new and
        /// starts switched off. nil in settings saved before this existed.
        var seen: Set<String>?
        /// The same for the addon folder. nil in settings saved before this existed.
        var seenInFolder: Set<String>?
        /// Addon options set in the addons window, by option name. Kept while their addon is
        /// off or gone, so that they apply again when it's back. nil in settings saved before
        /// this existed.
        var options: [String: [String]]?

        /// Switches off addons from repositories and the addon folder that weren't there
        /// before, so that code that arrives with a sync or a new file neither runs nor gets
        /// hosts decrypted before the user has switched it on. Returns whether anything changed.
        mutating func switchOffNewAddons(among ids: [String]) -> Bool {
            let fromRepositories = Self.switchOffNew(ids.filter { $0.hasPrefix("github:") },
                                                     seen: &seen, disabled: &disabled)
            let fromFolder = Self.switchOffNew(ids.filter { $0.hasPrefix("folder") },
                                               seen: &seenInFolder, disabled: &disabled)
            return fromRepositories || fromFolder
        }

        private static func switchOffNew(_ ids: [String], seen: inout Set<String>?, disabled: inout Set<String>) -> Bool {
            guard let known = seen else {
                // The first scan with settings from before: keep the switches as they are.
                seen = Set(ids)
                return true
            }
            let new = ids.filter { !known.contains($0) }
            guard !new.isEmpty else { return false }
            disabled.formUnion(new)
            seen = known.union(new)
            return true
        }
    }

    private(set) var settings = Settings()
    private(set) var addons: [AddonFile] = []
    private(set) var hasToken = false
    private(set) var syncing: Set<String> = []
    /// Last sync error per repository.
    private(set) var errors: [String: String] = [:]
    /// Errors not tied to one repository.
    var message: String?
    /// The options of each enabled addon, by addon ID, once read. See AddonOptionReader.
    private(set) var options: [String: AddonOptionList] = [:]

    /// Called when what mitmdump has to load changes.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var fingerprint: [String: Date] = [:]
    @ObservationIgnored private var timer: Timer?
    /// Moves an old token file into the keychain and checks for a token, once at launch.
    @ObservationIgnored private var tokenSetup: Task<Void, Never>?
    /// The token, read from the keychain at most once per launch: reading may make macOS ask
    /// for permission, and repositories syncing at the same time should share that one question.
    @ObservationIgnored private var tokenRead: Task<String?, Error>?
    /// The enabled addons whose options were last read, with their modification dates.
    @ObservationIgnored private var optionsFingerprint: [String: Date]?
    @ObservationIgnored private var optionsRead: Task<Void, Never>?
    /// Subfolders of repositories that aren't in `settings.repos` (yet or any more): one being
    /// added, or one removed while its sync still runs. Kept out of the scan, so that their
    /// files don't load as the addon folder's own, which may be switched on.
    @ObservationIgnored private var reserved: Set<String> = []
    /// Set when the settings couldn't be read: the first scan switches every addon off.
    @ObservationIgnored private var switchAllOff = false
    @ObservationIgnored private var watchScan: Task<Void, Never>?
    /// Counts updates, so that a background scan that started before one is dropped.
    @ObservationIgnored private var scanGeneration = 0

    static let defaultFolder = Paths.support.appending(path: "Addons")
    private static let settingsFile = Paths.support.appending(path: "addons.json")
    /// Where earlier versions synced repositories. They now go into the addon folder.
    private static let legacyReposFolder = Paths.support.appending(path: "github")
    /// Where earlier versions kept the token. It now lives in the keychain (see GitHubToken).
    private static let legacyTokenFile = Paths.support.appending(path: "github-token")

    init() {
        if let data = try? Data(contentsOf: Self.settingsFile) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            do {
                settings = try decoder.decode(Settings.self, from: data)
            } catch {
                // Without the list of repositories, their folders would load as the addon
                // folder's own, switched on. Keep the file for a look and start with all off.
                let kept = Self.settingsFile.appendingPathExtension("broken")
                try? FileManager.default.removeItem(at: kept)
                try? FileManager.default.moveItem(at: Self.settingsFile, to: kept)
                switchAllOff = true
                message = "Couldn't read the addon settings, so all addons are switched off. The file is kept as \(kept.lastPathComponent)."
            }
            let invalid = settings.repos.filter { !$0.isValid }
            if !invalid.isEmpty {
                settings.repos.removeAll { !$0.isValid }
                message = "Removed repositories with invalid names: \(invalid.map(\.id).joined(separator: ", "))"
            }
        }
        try? FileManager.default.createDirectory(at: Self.defaultFolder, withIntermediateDirectories: true)
        // Synced again into the addon folder at launch.
        try? FileManager.default.removeItem(at: Self.legacyReposFolder)
        rescan()
        tokenSetup = Task {
            let file = Self.legacyTokenFile
            hasToken = await Task.detached {
                try? GitHubToken.migrate(from: file)
                return GitHubToken.exists()
            }.value
        }
    }

    var folder: URL { settings.folder.map { URL(filePath: $0) } ?? Self.defaultFolder }

    /// The managed subfolder of the addon folder that holds a synced repository.
    func directory(of repo: GitHubRepo) -> URL {
        folder.appending(path: repo.folderName)
    }

    /// Things to know about the chosen addon folder, for the addons window.
    var folderWarnings: [String] {
        var warnings: [String] = []
        if hasRepos, Self.isInGitRepository(folder) {
            warnings.append("This folder is inside a Git repository. The synced repositories show up there as untracked folders; add them to .gitignore.")
        }
        let path = folder.path
        if path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/") || path.contains("/Dropbox/") {
            warnings.append("This folder syncs through a cloud service. Changes reach every Mac that uses it, and mitmproxy reloads them there too. Editing on two Macs at once can create conflict copies, which load as extra addons.")
        }
        return warnings
    }

    private static func isInGitRepository(_ url: URL) -> Bool {
        var directory = url.standardizedFileURL
        while directory.path != "/" {
            if FileManager.default.fileExists(atPath: directory.appending(path: ".git").path) { return true }
            directory = directory.deletingLastPathComponent()
        }
        return false
    }

    /// What mitmdump needs: the enabled addons and the hosts they may see decrypted.
    var proxyConfiguration: ProxyService.Configuration {
        let enabled = addons.filter(isEnabled)
        // mitm.it serves the certificate for installation and must always be decrypted.
        let hosts = ["^mitm\\.it:\\d+$"] + enabled.flatMap(\.header.allowHostPatterns)
        let splitTunnelHosts = ["^mitm\\.it$"] + enabled.flatMap(\.header.splitTunnelPatterns)
        // A value that no longer fits its option, e.g. after the addon changed its type, can
        // make mitmproxy ignore the whole addon. Values of options no enabled addon has are
        // passed on: mitmproxy ignores them.
        let known = Dictionary(enabled.flatMap { options[$0.id]?.options ?? [] }.map { ($0.name, $0) },
                               uniquingKeysWith: { first, _ in first })
        let values = (settings.options ?? [:]).filter { name, values in known[name]?.accepts(values) ?? true }
        return ProxyService.Configuration(
            scripts: enabled.map(\.url.path),
            allowHosts: Self.unique(hosts),
            splitTunnelHosts: Self.unique(splitTunnelHosts),
            options: values)
    }

    /// Sets addon options; nil goes back to the default.
    func setOptions(_ values: [String: [String]?]) {
        var options = settings.options ?? [:]
        for (name, value) in values { options[name] = value }
        guard options != (settings.options ?? [:]) else { return }
        settings.options = options
        save()
    }

    /// Reads the options of the enabled addons again if any of them was added, removed or
    /// changed. Only enabled addons: reading runs an addon's code, and new addons start
    /// switched off so that nothing runs before the user has switched it on.
    private func readOptionsIfChanged() {
        let enabled = addons.filter(isEnabled)
        let fingerprint = Dictionary(enabled.map { ($0.url.path, $0.modified) }, uniquingKeysWith: { first, _ in first })
        guard fingerprint != optionsFingerprint else { return }
        optionsFingerprint = fingerprint
        optionsRead?.cancel()
        let scripts = enabled.map(\.url.path)
        optionsRead = Task {
            let read = await Task.detached { AddonOptionReader.read(scripts) }.value
            guard !Task.isCancelled, fingerprint == optionsFingerprint else { return }
            let found = Dictionary(enabled.compactMap { addon in read[addon.url.path].map { (addon.id, $0) } },
                                   uniquingKeysWith: { first, _ in first })
            guard found != options else { return }
            options = found
            onChange?()  // values that don't fit their option are left out
        }
    }

    private static func unique(_ patterns: [String]) -> [String] {
        var seen = Set<String>()
        return patterns.filter { seen.insert($0).inserted }
    }

    func isEnabled(_ addon: AddonFile) -> Bool { !settings.disabled.contains(addon.id) }

    func setEnabled(_ addon: AddonFile, _ isEnabled: Bool) {
        if isEnabled { settings.disabled.remove(addon.id) } else { settings.disabled.insert(addon.id) }
        save()
        readOptionsIfChanged()
    }

    /// What switching to another addon folder involves, for asking the user first.
    struct FolderChange {
        let from: URL
        let to: URL
        /// Everything in the current folder, including the synced repositories.
        let items: [String]
        /// Items whose name the new folder already has; they'd stay where they are.
        let conflicts: [String]
        /// False if one folder is inside the other, so moving would move a folder into itself.
        let canMove: Bool

        var changesFolder: Bool { from.standardizedFileURL != to.standardizedFileURL }
    }

    func folderChange(to url: URL?) -> FolderChange {
        let from = folder.standardizedFileURL
        let to = (url ?? Self.defaultFolder).standardizedFileURL
        let fm = FileManager.default
        let items = ((try? fm.contentsOfDirectory(atPath: from.path)) ?? [])
            .filter { $0 != ".DS_Store" }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let conflicts = items.filter { fm.fileExists(atPath: to.appending(path: $0).path) }
        let nested = to.path.hasPrefix(from.path + "/") || from.path.hasPrefix(to.path + "/")
        return FolderChange(from: from, to: to, items: items, conflicts: conflicts, canMove: !nested)
    }

    /// Switches to another addon folder (nil: the default one).
    ///
    /// With `moveAddons`, everything in the current folder moves along, except items whose
    /// name the new folder already has. Without, MitmTroll stops using the current folder and
    /// its synced repositories, but deletes nothing: everything stays there, and the
    /// repositories can be added again.
    /// Returns the names that couldn't be moved.
    @discardableResult
    func changeFolder(to url: URL?, moveAddons: Bool) -> [String] {
        let change = folderChange(to: url)
        guard change.changesFolder else { return [] }
        let fm = FileManager.default
        var notMoved: [String] = []
        if moveAddons, change.canMove {
            try? fm.createDirectory(at: change.to, withIntermediateDirectories: true)
            for item in change.items {
                do {
                    try fm.moveItem(at: change.from.appending(path: item), to: change.to.appending(path: item))
                } catch {
                    notMoved.append(item)
                }
            }
        } else {
            settings.repos = []
            errors = [:]
            // Switches belong to addons that are no longer there; keep only the built-in ones'.
            settings.disabled = settings.disabled.filter { $0.hasPrefix("builtin/") }
            settings.seen?.removeAll()
            settings.seenInFolder?.removeAll()
        }
        settings.folder = url?.path
        save()
        rescan()
        return notMoved
    }

    /// Checks for added, removed and changed files every two seconds. mitmproxy reloads a
    /// changed file by itself; MitmTroll only restarts it when the list of files or their
    /// hosts change.
    func startWatching() {
        timer = Timer.repeating(every: 2) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescanIfChanged() }
        }
    }

    /// What a scan looks at; equal inputs scan the same folders.
    private struct ScanInputs: Equatable, Sendable {
        let builtIn: URL?
        let folder: URL
        let repos: [GitHubRepo]
        /// Subfolders that hold repositories, which aren't the addon folder's own.
        let managed: Set<String>
    }

    private var scanInputs: ScanInputs {
        ScanInputs(builtIn: Paths.supportFile("Addons"), folder: folder, repos: settings.repos,
                   managed: Set(settings.repos.map(\.folderName)).union(reserved))
    }

    /// Where addons come from, in the order they're listed and loaded:
    /// - built-in example addons shipped with the app (Support/Addons in the source tree)
    /// - the .py files directly in the addon folder
    /// - each subfolder of the addon folder, one level deep; names starting with "_" or "."
    ///   are skipped, so they can hold helper modules
    /// - each synced repository, in its managed subfolder (see `directory(of:)`)
    private nonisolated static func sources(_ inputs: ScanInputs) -> [Source] {
        let builtIn = inputs.builtIn.map { [Source(key: "builtin", label: "Built-in", directory: $0)] } ?? []
        let subfolders = ((try? FileManager.default.contentsOfDirectory(
            at: inputs.folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { url in
                let name = url.lastPathComponent
                return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                    && !name.hasPrefix("_") && !name.hasPrefix(".") && !inputs.managed.contains(name)
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return builtIn
            + [Source(key: "folder", label: "Addon Folder", directory: inputs.folder)]
            + subfolders.map { Source(key: "folder:\($0.lastPathComponent)", label: $0.lastPathComponent, directory: $0) }
            + inputs.repos.map { repo in
                Source(key: "github:\(repo.id)", label: repo.id,
                       directory: inputs.folder.appending(path: repo.folderName).appending(path: repo.subdirectory))
            }
    }

    private struct Source: Sendable {
        /// Prefix of the addon IDs, which keep an addon's switch.
        let key: String
        /// Shown next to the addon's name.
        let label: String
        let directory: URL
    }

    private struct ScannedFile: Sendable {
        let source: Source
        let url: URL
        let modified: Date
    }

    func rescan() {
        update(from: Self.scan(scanInputs))
    }

    /// Off the main thread: a folder in iCloud Drive or on a network volume can take a while
    /// to list, and the menu would hang meanwhile.
    private func rescanIfChanged() {
        guard watchScan == nil else { return }
        let inputs = scanInputs
        let generation = scanGeneration
        watchScan = Task {
            let files = await Task.detached { Self.scan(inputs) }.value
            watchScan = nil
            // Settings changed or a rescan ran meanwhile: this result may be out of date, and
            // the next tick looks again.
            guard inputs == scanInputs, generation == scanGeneration else { return }
            if Self.fingerprint(of: files) != fingerprint { update(from: files) }
        }
    }

    private nonisolated static func scan(_ inputs: ScanInputs) -> [ScannedFile] {
        sources(inputs).flatMap { source in
            addonFiles(in: source.directory).map { url in
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return ScannedFile(source: source, url: url, modified: modified ?? .distantPast)
            }
        }
    }

    private func update(from files: [ScannedFile]) {
        scanGeneration += 1
        fingerprint = Self.fingerprint(of: files)
        let found = files.map { file in
            AddonFile(id: "\(file.source.key)/\(file.url.lastPathComponent)", url: file.url,
                      source: file.source.label, header: AddonHeader(fileAt: file.url), modified: file.modified)
        }
        if switchAllOff {
            switchAllOff = false
            settings.disabled.formUnion(found.map(\.id))
            save()
        }
        let changed = found != addons
        if changed { addons = found }
        if settings.switchOffNewAddons(among: found.map(\.id)) {
            save()  // tells mitmdump too
        } else if changed {
            onChange?()
        }
        readOptionsIfChanged()
    }

    private static func fingerprint(of files: [ScannedFile]) -> [String: Date] {
        Dictionary(files.map { ($0.url.path, $0.modified) }, uniquingKeysWith: { first, _ in first })
    }

    /// Top-level .py files. Names starting with "_" or "." are skipped, so a folder can hold
    /// helper modules that addons import.
    private nonisolated static func addonFiles(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasSuffix(".py") && !$0.hasPrefix("_") && !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { directory.appending(path: $0) }
    }

    // MARK: GitHub

    var hasRepos: Bool { !settings.repos.isEmpty }

    /// Returns false if the URL isn't usable or the download failed (see `message`).
    func addRepo(_ text: String) async -> Bool {
        message = nil
        guard var repo = GitHubRepo(url: text) else {
            message = "Paste a repository link like https://github.com/owner/repo or https://github.com/owner/repo/tree/main/addons"
            return false
        }
        guard !settings.repos.contains(where: { $0.id == repo.id }) else {
            message = "\(repo.id) is already in the list."
            return false
        }
        // A sync makes the folder match the repository and deletes everything else in it.
        guard !FileManager.default.fileExists(atPath: directory(of: repo).path) else {
            message = "The addon folder already has a folder named “\(repo.folderName)”. Rename or remove it, then add the repository again."
            return false
        }
        let directory = directory(of: repo)
        reserved.insert(repo.folderName)
        defer { reserved.remove(repo.folderName) }
        do {
            try await download(repo, into: directory)
        } catch {
            // A sync that failed halfway can leave files; the folder didn't exist before.
            try? FileManager.default.removeItem(at: directory)
            message = error.localizedDescription
            return false
        }
        repo.updatedAt = .now
        settings.repos.append(repo)
        save()
        rescan()
        return true
    }

    func sync(_ id: String) async {
        guard let repo = settings.repos.first(where: { $0.id == id }), !syncing.contains(id) else { return }
        syncing.insert(id)
        defer { syncing.remove(id) }
        let directory = directory(of: repo)
        var failure: Error?
        do {
            try await download(repo, into: directory)
        } catch {
            failure = error
        }
        guard let index = settings.repos.firstIndex(where: { $0.id == id }) else {
            // Removed while syncing, which may have put the folder back.
            try? FileManager.default.removeItem(at: directory)
            reserved.remove(repo.folderName)
            rescan()
            return
        }
        if let failure {
            errors[id] = failure.localizedDescription
            return
        }
        errors[id] = nil
        settings.repos[index].updatedAt = .now
        save()
        rescan()
    }

    func syncAll() async {
        await withTaskGroup(of: Void.self) { group in
            for repo in settings.repos {
                group.addTask { await self.sync(repo.id) }
            }
        }
    }

    func removeRepo(_ id: String) {
        if let repo = settings.repos.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: directory(of: repo))
            // A running sync would put the folder back; it removes it again when it ends.
            if syncing.contains(id) { reserved.insert(repo.folderName) }
        }
        settings.repos.removeAll { $0.id == id }
        settings.disabled = settings.disabled.filter { !$0.hasPrefix("github:\(id)/") }
        // Added again later, its addons are new again and start switched off.
        settings.seen = settings.seen?.filter { !$0.hasPrefix("github:\(id)/") }
        errors[id] = nil
        save()
        rescan()
    }

    /// Saves the token for private repositories in the keychain; an empty string removes it.
    func saveToken(_ token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        message = nil
        await tokenSetup?.value
        do {
            // Replacing an item an older build created makes macOS ask, so stay off the main thread.
            try await Task.detached {
                if token.isEmpty { try GitHubToken.delete() } else { try GitHubToken.save(token) }
            }.value
            tokenRead = Task { token.isEmpty ? nil : token }
        } catch {
            message = "Couldn't save the token: \(error.localizedDescription)"
        }
        hasToken = await Task.detached { GitHubToken.exists() }.value
    }

    /// Syncs with the token if the keychain gives it. Public repositories don't need it, so
    /// a keychain that refuses only matters when the sync fails.
    private func download(_ repo: GitHubRepo, into directory: URL) async throws {
        var token: String?
        var tokenError: Error?
        do { token = try await self.token() } catch { tokenError = error }
        do {
            try await GitHub.sync(repo, into: directory, token: token)
        } catch {
            throw tokenError ?? error
        }
    }

    private func token() async throws -> String? {
        await tokenSetup?.value
        let read = tokenRead ?? Task.detached { try GitHubToken.read() }
        tokenRead = read
        do {
            return try await read.value
        } catch {
            tokenRead = nil  // e.g. access denied: ask again on the next sync
            throw error
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(settings).write(to: Self.settingsFile, options: .atomic)
        } catch {
            message = "Couldn't save the addon settings: \(error.localizedDescription)"
        }
        onChange?()
    }
}

enum GitHub {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Downloads the repository and mirrors it into `destination`.
    ///
    /// Files are replaced one by one, and only when they changed: mitmproxy reloads a changed
    /// addon by itself, but drops an addon for good if its file is missing even briefly, so
    /// swapping the whole folder isn't an option.
    static func sync(_ repo: GitHubRepo, into destination: URL, token: String?) async throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "mitmtroll-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let tarball = staging.appending(path: "repo.tar.gz")
        try await downloadTarball(repo, token: token, to: tarball)

        guard try Command.run("/usr/bin/tar", ["-xzf", tarball.path, "-C", staging.path]).status == 0 else {
            throw Failure(errorDescription: "Couldn't unpack the repository.")
        }
        try fm.removeItem(at: tarball)

        // GitHub's archive holds a single folder named "<owner>-<repo>-<commit>".
        guard let root = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil).first else {
            throw Failure(errorDescription: "The repository archive is empty.")
        }
        if !repo.subdirectory.isEmpty,
           !fm.fileExists(atPath: root.appending(path: repo.subdirectory).path) {
            throw Failure(errorDescription: "The folder “\(repo.subdirectory)” doesn't exist in \(repo.id).")
        }
        try mirror(root, to: destination)
    }

    /// Addon repositories are small; this keeps a wrong link from filling the disk.
    private static let maxArchiveSize = 100_000_000

    /// No cache: GitHub allows caching, and a sync would then get an old archive, even for a
    /// different token. Not URLSession's default of a week for a download either.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }()

    private static func downloadTarball(_ repo: GitHubRepo, token: String?, to destination: URL) async throws {
        guard let url = repo.tarballURL else { throw Failure(errorDescription: "Invalid repository.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (file, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            guard size <= maxArchiveSize else {
                throw Failure(errorDescription: "\(repo.id) is larger than 100 MB, too large for addons.")
            }
            try FileManager.default.moveItem(at: file, to: destination)
        case 401:
            throw Failure(errorDescription: "GitHub rejected the token.")
        case 403, 429:
            throw Failure(errorDescription: "GitHub refused the request (\(status)). Without a token, GitHub allows 60 requests per hour.")
        case 404:
            throw Failure(errorDescription: token == nil
                ? "\(repo.id) not found. For a private repository, save a token first."
                : "\(repo.id) not found. Check the link and that the token can read this repository.")
        default:
            throw Failure(errorDescription: "GitHub answered with status \(status).")
        }
    }

    /// Makes `destination` match `source`, writing only files that changed, each atomically.
    private static func mirror(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let wanted = Set(relativeFiles(in: source))
        for path in wanted {
            let data = try Data(contentsOf: source.appending(path: path))
            let target = destination.appending(path: path)
            if (try? Data(contentsOf: target)) == data { continue }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        }
        for path in relativeFiles(in: destination) where !wanted.contains(path) {
            try? fm.removeItem(at: destination.appending(path: path))
        }
    }

    private static func relativeFiles(in directory: URL) -> [String] {
        let base = directory.standardizedFileURL.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        else { return [] }
        return enumerator.compactMap { item in
            guard let url = item as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { return nil }
            return String(url.standardizedFileURL.path.dropFirst(base.count))
        }
    }
}
