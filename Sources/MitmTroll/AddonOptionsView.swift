import SwiftUI

/// The options an addon registers, as a sheet of the addons window.
struct AddonOptionsView: View {
    let addon: AddonFile
    let library: AddonLibrary
    @StateObject private var draft: OptionsDraft
    @Environment(\.dismiss) private var dismiss

    init(addon: AddonFile, library: AddonLibrary) {
        self.addon = addon
        self.library = library
        let options = library.options[addon.id]?.options ?? []
        let saved = library.settings.options ?? [:]
        _draft = StateObject(wrappedValue: OptionsDraft(
            texts: Dictionary(options.map { ($0.name, $0.text(for: saved[$0.name] ?? $0.default)) },
                              uniquingKeysWith: { first, _ in first })))
    }

    private var list: AddonOptionList? { library.options[addon.id] }

    /// Other addons that name the same `#!files` folder, switched on or not.
    private var sharingFolder: [String] {
        library.addons.filter { $0.id != addon.id && $0.header.files == addon.header.files }.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(addon.name) Options").font(.headline)
            switch list {
            case .failed(let message):
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            case .options(let options) where !options.isEmpty:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(options) { option in
                            OptionEditor(option: option, text: draft.binding(for: option.name))
                        }
                    }
                    .padding(.trailing, 12)
                }
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
                Text("Applying restarts mitmproxy, which drops open connections for a moment.")
                    .captionStyle()
            default:
                Text(library.isEnabled(addon)
                     ? "This addon has no options."
                     : "Its options show while it's switched on: MitmTroll reads them from the running addon.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let folder = addon.header.filesFolder {
                Divider()
                AddonFilesSection(addon: addon, files: AddonFiles(folder: folder), sharedWith: sharingFolder)
            }

            HStack {
                if !(list?.options.isEmpty ?? true) {
                    Button("Defaults") {
                        for option in list?.options ?? [] { draft.texts[option.name] = option.text(for: option.default) }
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !(list?.options.isEmpty ?? true) {
                    Button("Apply", action: apply)
                        .keyboardShortcut(.defaultAction)
                        .disabled(changes == nil)
                }
            }
        }
        .padding(16)
        .frame(width: 480)
        // The options are read again when the addon changes, possibly while this is open.
        .onChange(of: list?.options ?? []) { _, options in
            let saved = library.settings.options ?? [:]
            for option in options where draft.texts[option.name] == nil {
                draft.texts[option.name] = option.text(for: saved[option.name] ?? option.default)
            }
        }
    }

    /// The values to save, or nil while one of them isn't valid.
    private var changes: [String: [String]?]? {
        var changes: [String: [String]?] = [:]
        for option in list?.options ?? [] {
            guard case .success(let values) = option.values(from: draft.texts[option.name] ?? "") else { return nil }
            changes[option.name] = .some(values)
        }
        return changes
    }

    private func apply() {
        guard let changes else { return }
        library.setOptions(changes)
        dismiss()
    }
}

private struct OptionEditor: View {
    let option: AddonOption
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch option.kind {
            case .bool:
                Toggle(isOn: Binding(get: { text == "true" }, set: { text = $0 ? "true" : "false" })) {
                    Text(option.name).font(.callout.monospaced())
                }
            case .choice(let choices):
                Picker(selection: $text) {
                    ForEach(choices, id: \.self) { Text($0).tag($0) }
                } label: {
                    Text(option.name).font(.callout.monospaced())
                }
            case .list:
                Text(option.name).font(.callout.monospaced())
                TextEditor(text: $text)
                    .font(.callout.monospaced())
                    .frame(height: 72)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
            case .int, .text:
                Text(option.name).font(.callout.monospaced())
                TextField(option.name, text: $text, prompt: Text(option.default.first ?? "None"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            case .unsupported:
                Text(option.name).font(.callout.monospaced())
                Text("\(option.default.joined(separator: ", ")) (\(option.type), only in mitmproxy's config.yaml)")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            if !option.help.isEmpty {
                Text(option.help + (option.kind == .list ? " One per line." : "")).captionStyle()
            }
            if case .failure(let problem) = option.values(from: text) {
                Text(problem.message).font(.caption).foregroundStyle(.red)
            }
        }
    }
}

/// The texts being edited, standing in for @State (see the note in main.swift).
@MainActor
private final class OptionsDraft: ObservableObject {
    @Published var texts: [String: String]

    init(texts: [String: String]) {
        self.texts = texts
    }

    func binding(for name: String) -> Binding<String> {
        Binding(get: { self.texts[name] ?? "" }, set: { self.texts[name] = $0 })
    }
}
