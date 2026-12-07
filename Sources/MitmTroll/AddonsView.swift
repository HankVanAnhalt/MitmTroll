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
        Text("Only the hosts in the addons' #!hostname headers are decrypted; everything else passes through untouched. Changes to files apply automatically. The slider button sets an addon's options.")
            .captionStyle()
    }

    /// Open by default only while it's needed: with no addons or repositories of your own
    /// yet, or with a problem to look at. After that, what you chose.
    private var showsSources: Binding<Bool> {
        Binding(
            get: {
                form.showsSources ?? (hasNoSources || hasSourceProblems)
            },
            set: { form.showsSources = $0 })
    }

    private var hasNoSources: Bool {
        library.settings.repos.isEmpty && library.addons.allSatisfy { $0.source == "Built-in" }
    }

    private var hasSourceProblems: Bool {
        !library.folderWarnings.isEmpty || !library.errors.isEmpty
    }

    private var sourcesSummary: String {
        let folder = (library.folder.path as NSString).abbreviatingWithTildeInPath
        let count = library.settings.repos.count
        return "\(folder) · \(count == 0 ? "no" : String(count)) \(count == 1 ? "repository" : "repositories")"
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showsSources.wrappedValue.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(showsSources.wrappedValue ? 90 : 0))
                        .frame(width: 12)
                    Text("Sources").fontWeight(.medium)
                    Text(sourcesSummary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if hasSourceProblems {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("A repository couldn't sync, or the folder needs a look")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showsSources.wrappedValue {
                GroupBox { sourceSettings.padding(4) }
            }
        }
    }

    private var sourceSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Addons are Python code with your user's rights, and see everything MitmTroll decrypts. Only add sources you trust, and read their addons first.",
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
            Text("Loads the .py files here and one subfolder level deep, except in folders starting with “_”. Each repository syncs into a subfolder named owner-repo, which every sync overwrites.")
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
            Text("Repositories sync when MitmTroll starts. …/tree/<branch>/<folder> uses only that folder. Private ones need a fine-grained token with read-only “Contents”, kept in your keychain; after an update, macOS asks once for it: choose “Always Allow”.")
                .captionStyle()
            Label("New addons start switched off. Those from a repository that are on change with every sync, so prefer a link to a tag, e.g. …/tree/v1.0.",
                  systemImage: "checkmark.shield")
                .captionStyle()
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
                let hosts = addon.header.hosts.joined(separator: ", ")
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: hosts.isEmpty ? "lock" : "eye")
                    if hosts.isEmpty {
                        Text("Decrypts nothing itself")
                    } else {
                        HostLine(hosts: addon.header.hosts).monospaced()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(hosts.isEmpty
                      ? "No #!hostname: decrypts nothing itself. Sees DNS lookups and connections, with the split tunnel only those to decrypted hosts."
                      : "Decrypted: \(hosts)")
                if let invalid = addon.header.invalidFiles {
                    Text("#!files = \(invalid): needs one folder name, without / or a leading dot.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            if library.isEnabled(addon) && hasOptions || addon.header.files != nil {
                Button(action: showOptions) { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help(addon.header.files == nil ? "Options" : "Options and saved files")
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([addon.url]) } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help(addon.source == "Built-in"
                  ? "Show in Finder. Built-in addons are part of the app. To change one, copy it into the addon folder and switch the built-in off: mitmproxy loads only one of two classes with the same name."
                  : "Show in Finder")
        }
        .padding(.vertical, 3)
    }
}

/// As many hosts as fit on one line, and how many more there are.
private struct HostLine: View {
    let hosts: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...max(hosts.count, 1)).reversed(), id: \.self) { shown in
                let rest = hosts.count - shown
                Text(hosts.prefix(shown).joined(separator: ", ") + (rest > 0 ? " +\(rest)" : ""))
                    .lineLimit(1)
            }
        }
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
    /// Whether the sources show, once chosen; nil until then (see AddonsView.showsSources).
    @Published var showsSources: Bool?
}
