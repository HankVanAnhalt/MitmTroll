import SwiftUI

/// The folder an addon names in its `#!files` header, where it saves files.
///
/// The header also comes from addons nobody switched on or read, e.g. in a synced repository,
/// so only a plain name is accepted (AddonHeader.isFolderName), only a real folder is
/// touched, and links inside it are deleted as links. An addon that is running could still
/// swap the folder for a link between the check and the deletion, but such an addon can
/// delete anything itself anyway.
struct AddonFiles: Sendable {
    let folder: URL

    struct Summary: Equatable {
        var count = 0
        var bytes: Int64 = 0

        /// E.g. "312 files, 48 MB".
        var text: String {
            "\(count == 1 ? "1 file" : "\(count) files"), \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        }
    }

    struct NotAFolder: LocalizedError {
        var errorDescription: String? { "It's a link or a file, not a folder, so nothing was deleted." }
    }

    /// The files in the folder and its subfolders, or nil if there's no such folder.
    func summary() -> Summary? {
        guard isFolder else { return nil }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var summary = Summary()
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) ?? .init() {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            summary.count += 1
            summary.bytes += Int64(values.fileSize ?? 0)
        }
        return summary
    }

    /// Deletes what's in the folder, but not the folder, which the addon may still be writing to.
    func deleteContents() throws {
        // A link could lead anywhere; deleting through it would delete there.
        guard isFolder else { throw NotAFolder() }
        for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: item)
        }
    }

    /// A real folder, not a link to one.
    private var isFolder: Bool {
        let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink == false
    }
}

/// What's in an addon's `#!files` folder, with buttons to show or delete it. Part of the
/// options sheet, which addons with a folder have also while switched off.
struct AddonFilesSection: View {
    let addon: AddonFile
    let files: AddonFiles
    /// Other addons with the same folder, whose files deleting removes too.
    let sharedWith: [String]
    @StateObject private var model = Model()

    @MainActor
    final class Model: ObservableObject {
        @Published var summary: AddonFiles.Summary?
        @Published var isLoaded = false
        @Published var error: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved files").font(.callout.weight(.medium))
            Text((files.folder.path as NSString).abbreviatingWithTildeInPath)
                .font(.callout.monospaced())
                .textSelection(.enabled)
            Text(description).captionStyle()
            if !sharedWith.isEmpty {
                Text(sharedNote).font(.caption).foregroundStyle(.orange)
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([files.folder]) }
                    .disabled(model.summary == nil)
                Button("Delete…", action: delete)
                    .disabled((model.summary?.count ?? 0) == 0)
            }
        }
        .task { await load() }
    }

    private var sharedNote: String {
        "\(sharedWith.formatted(.list(type: .and))) \(sharedWith.count == 1 ? "uses" : "use") this folder too. Deleting removes \(sharedWith.count == 1 ? "its" : "their") files as well."
    }

    private var description: String {
        guard model.isLoaded else { return "Counting…" }
        guard let summary = model.summary else { return "Not there yet: \(addon.name) creates it when it saves something." }
        guard summary.count > 0 else { return "Empty." }
        let by = sharedWith.isEmpty ? addon.name : ([addon.name] + sharedWith).formatted(.list(type: .and))
        return "\(summary.text), saved by \(by)."
    }

    private func load() async {
        let files = files
        model.summary = await Task.detached { files.summary() }.value
        model.isLoaded = true
    }

    private func delete() {
        let alert = NSAlert()
        alert.messageText = "Delete what \(addon.name) saved?"
        alert.informativeText = "\(description) Everything in \((files.folder.path as NSString).abbreviatingWithTildeInPath) is deleted for good; the folder stays, for the addon to save into."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try files.deleteContents()
            model.error = nil
        } catch {
            model.error = "Couldn't delete everything: \(error.localizedDescription)"
        }
        Task { await load() }
    }
}
