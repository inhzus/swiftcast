import AppKit
import SwiftCastPluginKit
import SwiftUI

/// UI state for the plugin pages. An observable object rather than `@State`, which is a macro
/// whose plugin ships only with Xcode, not the Command Line Tools this project builds with.
@MainActor
@Observable
final class PluginSettingsState {
    /// Bumped after every call into a plugin, so the page asks it for its sections again.
    var revision = 0
    /// The button row whose confirmation is showing.
    var confirming: String?
    /// Redraws the pages when plugins' settings change outside the app.
    @ObservationIgnored private var observer: DefaultsObserver?
    /// Asks the user for folders to add, with this prompt; an open panel in the app.
    @ObservationIgnored let pickFolders: @MainActor (String) -> [URL]

    init(pluginIDs: [String] = [],
         pickFolders: @escaping @MainActor (String) -> [URL] = { PluginSettingsState.runOpenPanel(prompt: $0) }) {
        self.pickFolders = pickFolders
        guard !pluginIDs.isEmpty else { return }
        observer = DefaultsObserver(.standard, keys: pluginIDs) { [weak self] in self?.revision += 1 }
    }

    /// The plugin's sections, asked again after every change.
    func sections(of plugin: any LauncherPlugin) -> [SettingsSection] {
        _ = revision
        return plugin.settingsSections()
    }

    func set(_ plugin: any LauncherPlugin, _ id: String, _ value: SettingsValue) {
        plugin.setSetting(id, to: value)
        revision += 1
    }

    /// Sets a number row, kept within its range.
    func setNumber(_ plugin: any LauncherPlugin, _ id: String, _ value: Int, in range: ClosedRange<Int>) {
        set(plugin, id, .int(min(max(value, range.lowerBound), range.upperBound)))
    }

    /// A button row was pressed: runs it, or first asks to confirm when it has a confirmation.
    func press(_ plugin: any LauncherPlugin, _ row: SettingsRow) {
        guard case .button(_, let enabled, let confirmation) = row.control, enabled else { return }
        if confirmation == nil { perform(plugin, row.id) } else { confirming = row.id }
    }

    /// The confirmation's action button was pressed.
    func confirm(_ plugin: any LauncherPlugin, _ id: String) {
        confirming = nil
        perform(plugin, id)
    }

    func perform(_ plugin: any LauncherPlugin, _ id: String) {
        plugin.performSettingsAction(id)
        revision += 1
    }

    func removeFolder(_ plugin: any LauncherPlugin, _ id: String, _ folder: URL, from editable: [URL]) {
        set(plugin, id, .folders(editable.filter { $0 != folder }))
    }

    func addFolders(_ plugin: any LauncherPlugin, _ id: String, to editable: [URL], prompt: String) {
        let picked = pickFolders(prompt)
        if !picked.isEmpty { set(plugin, id, .folders(editable + picked)) }
    }

    static func runOpenPanel(prompt: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = prompt
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// A plugin's `settingsSections()`, drawn as `Section`s of the page's `Form`.
struct PluginSettingsSections: View {
    let plugin: any LauncherPlugin
    @Bindable var state: PluginSettingsState

    var body: some View {
        ForEach(Array(state.sections(of: plugin).enumerated()), id: \.offset) { _, section in
            Section {
                ForEach(section.rows, id: \.id) { row in
                    rowView(row)
                }
            } header: {
                if let title = section.title { Text(title) }
            } footer: {
                if let footer = section.footer {
                    Text(footer).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    func choicePicker(id: String) -> SettingsPickerControl<String>? {
        row(id: id).flatMap { choicePicker(for: $0) }
    }

    func addFolderButton(id: String) -> SettingsButtonControl? {
        row(id: id).flatMap { addFolderButton(for: $0) }
    }

    func actionButton(id: String) -> SettingsButtonControl? {
        row(id: id).flatMap { actionButton(for: $0) }
    }

    private func row(id: String) -> SettingsRow? {
        state.sections(of: plugin).lazy.flatMap(\.rows).first { $0.id == id }
    }

    private func choicePicker(for row: SettingsRow) -> SettingsPickerControl<String>? {
        guard case .choice(let selected, let options) = row.control else { return nil }
        return SettingsPickerControl(
            selection: Binding(get: { selected }, set: { state.set(plugin, row.id, .choice($0)) }),
            options: options.map { SettingsPickerOption(selection: $0.id, label: $0.label) }
        )
    }

    private func addFolderButton(for row: SettingsRow) -> SettingsButtonControl? {
        guard case .folders(_, let editable, let addPrompt) = row.control else { return nil }
        return SettingsButtonControl(title: "Add Folder…") {
            state.addFolders(plugin, row.id, to: editable, prompt: addPrompt)
        }
    }

    private func actionButton(for row: SettingsRow) -> SettingsButtonControl? {
        guard case .button(let title, let enabled, _) = row.control else { return nil }
        return SettingsButtonControl(title: title, isEnabled: enabled) {
            state.press(plugin, row)
        }
    }

    @ViewBuilder
    private func rowView(_ row: SettingsRow) -> some View {
        switch row.control {
        case .toggle(let isOn):
            Toggle(isOn: Binding(get: { isOn }, set: { state.set(plugin, row.id, .bool($0)) })) {
                label(row)
            }
        case .choice:
            if let picker = choicePicker(for: row) {
                Picker(selection: picker.selection) {
                    ForEach(picker.options, id: \.selection) { option in
                        Text(option.label).tag(option.selection)
                    }
                } label: {
                    label(row)
                }
            }
        case .folders(let fixed, let editable, _):
            ForEach(fixed, id: \.self) { folder in
                HStack {
                    folderLabel(folder).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .help("Always searched")
                }
            }
            ForEach(editable, id: \.self) { folder in
                HStack {
                    folderLabel(folder)
                    Spacer()
                    Button {
                        state.removeFolder(plugin, row.id, folder, from: editable)
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this folder")
                }
            }
            if let addButton = addFolderButton(for: row) {
                addButton.view
            }
        case .button(_, _, let confirmation):
            LabeledContent {
                if let button = actionButton(for: row) {
                    button.view
                }
            } label: {
                label(row)
            }
            .alert(confirmation?.title ?? "", isPresented: Binding(
                get: { state.confirming == row.id },
                set: { if !$0 { state.confirming = nil } }
            )) {
                if let confirmation {
                    Button(confirmation.action, role: confirmation.destructive ? .destructive : nil) {
                        state.confirm(plugin, row.id)
                    }
                }
            } message: {
                Text(confirmation?.message ?? "")
            }
        case .number(let number, let range):
            LabeledContent {
                HStack(spacing: 4) {
                    NumberField(value: number) { state.setNumber(plugin, row.id, $0, in: range) }
                        .frame(width: 64)
                    Stepper("", value: Binding(get: { number }, set: { state.setNumber(plugin, row.id, $0, in: range) }),
                            in: range)
                        .labelsHidden()
                }
            } label: {
                label(row)
            }
        case .value(let value):
            LabeledContent {
                Text(value)
            } label: {
                label(row)
            }
        }
    }

    @ViewBuilder
    private func label(_ row: SettingsRow) -> some View {
        Text(row.title)
        if let detail = row.detail { Text(detail) }
    }

    /// A folder's path beside its Finder icon.
    private func folderLabel(_ folder: URL) -> some View {
        Label {
            Text(Self.displayPath(folder))
        } icon: {
            Image(nsImage: IconCache.shared.icon(for: folder.path)).resizable().frame(width: 16, height: 16)
        }
    }

    static func displayPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// A number field that reports a new value only when editing ends (↩, Tab, clicking
/// elsewhere, or leaving the page), not on every key: lowering a limit can delete data, so
/// "100" mustn't pass through 1. Text that isn't a number puts the current value back.
private struct NumberField: NSViewRepresentable {
    let value: Int
    let onCommit: (Int) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = CommitOnRemovalField(string: String(value))
        field.alignment = .right
        field.delegate = context.coordinator
        // SwiftUI can release the coordinator before removing the field, so hold it strongly;
        // it doesn't hold the field.
        let coordinator = context.coordinator
        field.onRemoval = { coordinator.commit($0) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil && field.stringValue != String(value) {
            field.stringValue = String(value)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumberField

        init(parent: NumberField) {
            self.parent = parent
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            commit(field)
        }

        func commit(_ field: NSTextField) {
            guard let value = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else {
                field.stringValue = String(parent.value)
                return
            }
            guard value != parent.value else { return }
            // Removal happens while SwiftUI is updating views, when the page can't change
            // state yet.
            let onCommit = parent.onCommit
            DispatchQueue.main.async { onCommit(value) }
        }
    }
}

/// Commits its text before leaving the window: switching Settings pages removes the field
/// without taking focus, which would otherwise drop what was typed.
private final class CommitOnRemovalField: NSTextField {
    var onRemoval: (NSTextField) -> Void = { _ in }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            onRemoval(self)
            abortEditing()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}
