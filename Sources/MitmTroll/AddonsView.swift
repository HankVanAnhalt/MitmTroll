import SwiftUI

/// The Addons window: every addon in the addon folder and the GitHub repositories.
struct AddonsView: View {
    static let windowID = "addons"

    let library: AddonLibrary
    @StateObject private var form = AddonForm()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            addonList
            sources
            if let message = library.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 600)
    }

    @ViewBuilder private var addonList: some View {
        if library.addons.isEmpty {
            Text("No addons found. Put mitmproxy addons (.py) into the addon folder, or add a GitHub repository.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            List(library.addons) { addon in
                AddonRow(addon: addon, library: library) { form.optionsAddon = addon }
            }
            .listStyle(.inset)
            .frame(minHeight: 200)
            .sheet(item: $form.optionsAddon) { addon in
                AddonOptionsView(addon: addon, library: library)
            }
        }
        Text("Only the hosts in the addons' #!hostname headers are decrypted; everything else passes through untouched. Changes to files apply automatically. The slider button sets an addon's options. Output goes to ~/Library/Logs/MitmTroll/mitmdump.log.")
            .captionStyle()
    }

    private var sources: some View {
        GroupBox("Sources") {
            VStack(alignment: .leading, spacing: 10) {
                Label("Addons are Python code that runs with your user's rights and sees everything MitmTroll decrypts. Only add addons from sources you trust, and read them before you do.",
                      systemImage: "exclamationmark.shield")
                    .captionStyle()
                HStack {
                    Image(systemName: "folder")
                    Text((library.folder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Show") { NSWorkspace.shared.open(library.folder) }
                    Button("Change…", action: chooseFolder)
                    if library.settings.folder != nil {
                        Button("Default") { changeFolder(to: nil) }
                    }
                }
                Text("MitmTroll loads the .py files in this folder and in its subfolders, one level deep; subfolders starting with “_” are skipped. Each repository below is synced into its own subfolder, named owner-repo, which is overwritten on every sync. Everything else in the folder is left alone.")
                    .captionStyle()
                ForEach(library.folderWarnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(library.settings.repos) { repo in
                    RepoRow(repo: repo, library: library)
                }

                HStack {
                    TextField("https://github.com/owner/repo", text: $form.repoURL)
                        .onSubmit(addRepo)
                    Button("Add Repository", action: addRepo)
                        .disabled(form.repoURL.isEmpty || form.isAdding)
                }
                HStack {
                    SecureField(
                        library.hasToken ? "Token saved. Enter a new one to replace it." : "Token for private repositories",
                        text: $form.token)
                        .onSubmit(saveToken)
                    Button("Save Token", action: saveToken)
                        .disabled(form.token.isEmpty)
                    if library.hasToken {
                        Button("Remove") { Task { await library.saveToken("") } }
                    }
                }
                Text("Repositories sync when MitmTroll starts. For private ones, create a fine-grained token on GitHub with read-only access to “Contents”. A link to …/tree/<branch>/<folder> uses only that folder.")
                    .captionStyle()
                Label("New addons from a repository start switched off: read them, then switch them on. Changes to addons that are on take effect with every sync, so prefer a link to a tag, e.g. …/tree/v1.0, and change it when you've read the new version.",
                      systemImage: "checkmark.shield")
                    .captionStyle()
                Text("The token is kept in your keychain. After MitmTroll has been updated, macOS asks once whether it may use the token; choose “Always Allow”.")
                    .captionStyle()
            }
            .padding(4)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = library.folder
        panel.message = "Choose the folder MitmTroll loads addons from"
        if panel.runModal() == .OK, let url = panel.url {
            changeFolder(to: url)
        }
    }

    /// Asks whether to move the addons along, unless the current folder is empty.
    private func changeFolder(to url: URL?) {
        let change = library.folderChange(to: url)
        guard change.changesFolder else { return }
        guard !change.items.isEmpty else {
            library.changeFolder(to: url, moveAddons: true)
            return
        }

        let alert = NSAlert()
        alert.messageText = "Move your addons to the new folder?"
        let from = (change.from.path as NSString).abbreviatingWithTildeInPath
        let to = (change.to.path as NSString).abbreviatingWithTildeInPath
        var text = "\(from) contains \(change.items.count == 1 ? "1 item" : "\(change.items.count) items"): \(change.items.joined(separator: ", ")).\n\n"
        if change.canMove {
            text += "Move: everything goes to \(to) and keeps working.\n"
        } else {
            text += "One folder is inside the other, so nothing can be moved.\n"
        }
        text += "Don't Move: MitmTroll stops using these addons, but nothing is deleted; everything stays in \(from). Synced repositories are no longer updated; add them again to use them in the new folder."
        if change.canMove, !change.conflicts.isEmpty {
            text += "\n\nAlready in the new folder, so they'd stay where they are: \(change.conflicts.joined(separator: ", "))."
        }
        alert.informativeText = text
        if change.canMove { alert.addButton(withTitle: "Move") }
        alert.addButton(withTitle: "Don't Move")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        let buttons = change.canMove ? ["Move", "Don't Move", "Cancel"] : ["Don't Move", "Cancel"]
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard buttons.indices.contains(index), buttons[index] != "Cancel" else { return }

        let notMoved = library.changeFolder(to: url, moveAddons: buttons[index] == "Move")
        if !notMoved.isEmpty {
            library.message = "Couldn't move: \(notMoved.joined(separator: ", ")). They're still in \(from)."
        }
    }

    private func addRepo() {
        guard !form.repoURL.isEmpty, !form.isAdding else { return }
        form.isAdding = true
        Task {
            if await library.addRepo(form.repoURL) {
                form.repoURL = ""
            }
            form.isAdding = false
        }
    }

    private func saveToken() {
        guard !form.token.isEmpty else { return }
        let token = form.token
        form.token = ""
        Task { await library.saveToken(token) }
    }
}

private struct AddonRow: View {
    let addon: AddonFile
    let library: AddonLibrary
    let showOptions: () -> Void

    /// Only enabled addons' options are known: reading them runs the addon.
    private var hasOptions: Bool {
        switch library.options[addon.id] {
        case .options(let options): !options.isEmpty
        case .failed: true
        case nil: false
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { library.isEnabled(addon) }, set: { library.setEnabled(addon, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(addon.name).fontWeight(.medium)
                    Text(addon.source)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.quaternary))
                }
                if let description = addon.header.description {
                    Text(description).captionStyle()
                }
                if addon.header.hosts.isEmpty {
                    Text("No #!hostname: decrypts nothing itself. Sees DNS lookups and connections, with the split tunnel only those to decrypted hosts.")
                        .captionStyle()
                } else {
                    Text(addon.header.hosts.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            if library.isEnabled(addon), hasOptions {
                Button(action: showOptions) { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help("Options")
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([addon.url]) } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help(addon.source == "Built-in"
                  ? "Show in Finder. Built-in addons are part of the app; copy one into the addon folder to change it."
                  : "Show in Finder")
        }
        .padding(.vertical, 3)
    }
}

private struct RepoRow: View {
    let repo: GitHubRepo
    let library: AddonLibrary

    var body: some View {
        HStack {
            Image(systemName: "shippingbox")
            VStack(alignment: .leading, spacing: 1) {
                Text(repo.label)
                if let error = library.errors[repo.id] {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if let updatedAt = repo.updatedAt {
                    Text("Synced \(updatedAt.relativeDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if library.syncing.contains(repo.id) {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await library.sync(repo.id) } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Sync now")
            }
            Button { NSWorkspace.shared.open(library.directory(of: repo)) } label: { Image(systemName: "folder") }
                .help("Show in Finder")
            Button { library.removeRepo(repo.id) } label: { Image(systemName: "trash") }
                .help("Remove repository")
        }
        .buttonStyle(.borderless)
    }
}

/// Text field state, standing in for @State (see the note in main.swift).
private final class AddonForm: ObservableObject {
    @Published var repoURL = ""
    @Published var token = ""
    @Published var isAdding = false
    /// The addon whose options sheet is open.
    @Published var optionsAddon: AddonFile?
}
