import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import SwiftUI
import Testing
@testable import SwiftCast

/// The Settings pages hosted offscreen and driven through their AppKit controls where SwiftUI
/// backs them with native views (`RecorderButton`, `NSSwitch`, `NSTextField`,
/// `NSSegmentedControl`, `NSTableView`), and through the views' own extracted button/picker
/// controls and `Binding`s plus rendered output for SwiftUI-drawn buttons and pickers.
/// Confirmation alerts are only tested through the model: presenting one would put a sheet on
/// screen.
@MainActor
@Suite("Settings views", .serialized)
struct SettingsViewTests {
    // MARK: General

    @Test("Recording a shortcut on General sets it and suspends hotkeys meanwhile")
    func generalRecordsShortcut() throws {
        let fixture = SettingsFixture.make(.general)
        let (host, root) = fixture.hostDetail()
        let recorder = try #require(root.allDescendants(ofType: RecorderButton.self).first)
        let initialReset = fixture.view.shortcutResetButton
        #expect(recorder.title == "⌥Space")
        #expect(initialReset.title == "Reset")
        #expect(!initialReset.isEnabled)
        initialReset.press()
        #expect(fixture.fakes.calls.isEmpty)
        let before = host.render()

        recorder.performClick(nil)
        #expect(recorder.isRecording)
        #expect(host.window.firstResponder === recorder)
        host.press(.character(" "), modifiers: [.control, .option], via: .firstResponder)
        host.settle(runLoopTurns: 2)

        #expect(!recorder.isRecording)
        #expect(fixture.fakes.calls == [
            .setRecording(true), .setRecording(false), .setShortcut(SettingsFixture.otherShortcut),
        ])
        #expect(fixture.settings.shortcut == SettingsFixture.otherShortcut)
        #expect(recorder.title == "⌃⌥Space")
        let afterRecord = host.render()
        #expect(afterRecord.pixelBytes != before.pixelBytes)

        let enabledReset = fixture.view.shortcutResetButton
        #expect(enabledReset.isEnabled)
        enabledReset.press()
        host.settle(runLoopTurns: 2)
        #expect(fixture.settings.shortcut == .default)
        #expect(recorder.title == "⌥Space")
        #expect(!fixture.view.shortcutResetButton.isEnabled)
        #expect(host.render().pixelBytes != afterRecord.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("A rejected recording keeps the shortcut and reports the error")
    func generalShortcutError() throws {
        let fixture = SettingsFixture.make(.general)
        fixture.fakes.shortcutError = "In use"
        let (host, root) = fixture.hostDetail()
        let recorder = try #require(root.allDescendants(ofType: RecorderButton.self).first)

        recorder.performClick(nil)
        host.press(.character(" "), modifiers: [.control, .option], via: .firstResponder)
        host.settle(runLoopTurns: 2)
        #expect(fixture.model.shortcutError == "In use")
        #expect(fixture.settings.shortcut == .default)
        #expect(recorder.title == "⌥Space")
        host.expectNeverPresented()
    }

    @Test("The restore picker and the model stay in step both ways")
    func restorePickerBinding() {
        let fixture = SettingsFixture.make(.general)
        let (host, _) = fixture.hostDetail()
        let before = host.render()
        let picker = fixture.view.restorePicker
        #expect(picker.options.map(\.label) == SettingsModel.restoreChoices.map(\.label))
        #expect(picker.selectedLabel == "1 minute")

        #expect(picker.select(label: "5 minutes"))
        host.settle(runLoopTurns: 2)
        #expect(fixture.settings.restoreInterval == 300)
        #expect(fixture.view.restorePicker.selectedLabel == "5 minutes")
        let afterPick = host.render()
        #expect(afterPick.pixelBytes != before.pixelBytes)

        fixture.settings.restoreInterval = 15
        host.settle(runLoopTurns: 2)
        #expect(fixture.view.restorePicker.selectedLabel == "15 seconds")
        let afterModel = host.render()
        #expect(afterModel.pixelBytes != afterPick.pixelBytes)
        #expect(afterModel.pixelBytes != before.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("The input source picker lists the fakes' sources and writes the choice")
    func inputSourcePickerBinding() {
        let fixture = SettingsFixture.make(.general)
        let (host, _) = fixture.hostDetail()
        let before = host.render()
        let picker = fixture.view.inputSourcePicker
        #expect(picker.options.map(\.label) == ["Don't change", "Last used in launcher", "ABC", "German"])
        #expect(picker.selectedLabel == "Don't change")

        #expect(picker.select(label: "German"))
        host.settle(runLoopTurns: 2)
        #expect(fixture.settings.launcherInputSource == .fixed("com.apple.keylayout.German"))
        #expect(fixture.view.inputSourcePicker.selectedLabel == "German")
        #expect(host.render().pixelBytes != before.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("The launch at login switch goes through the login item fake")
    func launchAtLoginSwitch() throws {
        let fixture = SettingsFixture.make(.general)
        let (host, root) = fixture.hostDetail()
        let toggle = try #require(root.allDescendants(ofType: NSSwitch.self).first)
        #expect(toggle.state == .off)

        toggle.state = .on
        toggle.sendOwnAction()
        host.settle(runLoopTurns: 2)
        #expect(fixture.fakes.calls == [.setLaunchAtLogin(true)])
        #expect(fixture.model.launchAtLogin)
        host.expectNeverPresented()
    }

    @Test("Missing permissions show an Open System Settings button that uses the environment")
    func permissionButtons() throws {
        let fixture = SettingsFixture.make(.generalMissingPermissions)
        let (host, _) = fixture.hostDetail()
        let before = host.render()
        let buttons = fixture.view.permissionOpenButtons
        #expect(buttons.count == 2)
        #expect(buttons.allSatisfy { $0.title == "Open System Settings…" && $0.isEnabled })
        try #require(buttons.first).press()
        #expect(fixture.fakes.calls == [.openPermissionSettings(.accessibility)])

        fixture.grant(Set(Permission.allCases))
        host.settle(runLoopTurns: 2)
        #expect(fixture.view.permissionOpenButtons.isEmpty)
        #expect(host.render().pixelBytes != before.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("Cleared buttons read Cleared and are disabled until the next visit")
    func clearedButtons() {
        let fixture = SettingsFixture.make(.generalCleared)
        let (host, _) = fixture.hostDetail(size: SettingsFixture.fullDetailSize)
        let before = host.render()
        let cleared = fixture.view.clearHistoryButtons
        #expect(cleared.map { $0.title } == ["Cleared", "Cleared"])
        #expect(cleared.allSatisfy { !$0.isEnabled })
        cleared.forEach { $0.press() }
        #expect(!fixture.model.confirmingClearHistory)
        #expect(!fixture.model.confirmingClearUsage)

        fixture.model.resetTransientState()
        host.settle(runLoopTurns: 2)
        let clear = fixture.view.clearHistoryButtons
        #expect(clear.map { $0.title } == ["Clear…", "Clear…"])
        #expect(clear.allSatisfy { $0.isEnabled })
        #expect(host.render().pixelBytes != before.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("Show in Finder goes through the environment")
    func showLogsButton() {
        let fixture = SettingsFixture.make(.general)
        let (host, _) = fixture.hostDetail(size: SettingsFixture.fullDetailSize)
        let rendered = host.render()
        #expect(rendered.inkedPixelCount(in: NSRect(x: 0, y: 0, width: rendered.pixelsWide, height: rendered.pixelsHigh)) > 0)
        let button = fixture.view.showLogsButton
        #expect(button.title == "Show in Finder")
        #expect(button.isEnabled)
        button.press()
        #expect(fixture.fakes.calls == [.showLogs])
        host.expectNeverPresented()
    }

    // MARK: Plugin pages

    @Test("The Enabled switch turns the plugin off")
    func pluginEnabledSwitch() throws {
        let fixture = SettingsFixture.make(.pluginControls)
        let (host, root) = fixture.hostDetail()
        let enabled = try #require(root.allDescendants(ofType: NSSwitch.self).first)
        #expect(enabled.state == .on)

        enabled.state = .off
        enabled.sendOwnAction()
        host.settle(runLoopTurns: 2)
        #expect(fixture.settings.disabledPlugins == ["clipboard"])
        #expect(!fixture.model.isEnabled(fixture.clipboard))
        host.expectNeverPresented()
    }

    @Test("A disabled plugin's page shows its switch off")
    func pluginDisabledPage() throws {
        let fixture = SettingsFixture.make(.pluginDisabled)
        let (host, root) = fixture.hostDetail()
        let enabled = try #require(root.allDescendants(ofType: NSSwitch.self).first)
        #expect(enabled.state == .off)
        #expect(fixture.model.generalBadge == 0)
        host.expectNeverPresented()
    }

    @Test("Plugin toggle and choice rows reach the plugin")
    func pluginToggleAndChoice() throws {
        let fixture = SettingsFixture.make(.pluginControls)
        let (host, root) = fixture.hostDetail(size: SettingsFixture.fullDetailSize)
        let switches = root.allDescendants(ofType: NSSwitch.self)
        #expect(switches.count == 2)
        let images = try #require(switches.last)
        #expect(images.state == .on)
        images.state = .off
        images.sendOwnAction()
        host.settle(runLoopTurns: 2)

        let beforeChoice = host.render()
        let sections = fixture.view.pluginSections(for: fixture.clipboard)
        let retention = try #require(sections.choicePicker(id: "retention"))
        #expect(retention.options.map(\.label) == ["A Day", "A Week", "A Month"])
        #expect(retention.selectedLabel == "A Week")
        #expect(retention.select(label: "A Month"))
        host.settle(runLoopTurns: 2)

        #expect(fixture.clipboard.setCalls == [
            .init(id: "images", value: .bool(false)), .init(id: "retention", value: .choice("month")),
        ])
        #expect(images.state == .off)
        #expect(sections.choicePicker(id: "retention")?.selectedLabel == "A Month")
        #expect(host.render().pixelBytes != beforeChoice.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("Plugin buttons run, and a disabled one can't be pressed")
    func pluginButtons() throws {
        let fixture = SettingsFixture.make(.pluginControls)
        let (host, _) = fixture.hostDetail(size: SettingsFixture.fullDetailSize)
        let rendered = host.render()
        #expect(rendered.inkedPixelCount(in: NSRect(x: 0, y: 0, width: rendered.pixelsWide, height: rendered.pixelsHigh)) > 0)

        let sections = fixture.view.pluginSections(for: fixture.clipboard)
        let export = try #require(sections.actionButton(id: "export"))
        #expect(export.title == "Export…")
        #expect(!export.isEnabled)
        export.press()
        #expect(fixture.clipboard.performed.isEmpty)

        let clearAll = try #require(sections.actionButton(id: "clear"))
        #expect(clearAll.title == "Clear All…")
        #expect(clearAll.isEnabled)

        let rebuild = try #require(sections.actionButton(id: "reindex"))
        #expect(rebuild.title == "Rebuild")
        #expect(rebuild.isEnabled)
        rebuild.press()
        host.settle(runLoopTurns: 2)
        #expect(fixture.clipboard.performed == ["reindex"])
        host.expectNeverPresented()
    }

    @Test("Add Folder… adds what the picker chose")
    func pluginAddFolder() throws {
        let fixture = SettingsFixture.make(.pluginControls)
        fixture.fakes.pickedFolders = [URL(fileURLWithPath: "/Users")]
        let (host, _) = fixture.hostDetail(size: SettingsFixture.fullDetailSize)
        let before = host.render()

        let addFolder = try #require(fixture.view.pluginSections(for: fixture.clipboard).addFolderButton(id: "folders"))
        #expect(addFolder.title == "Add Folder…")
        #expect(addFolder.isEnabled)
        addFolder.press()
        host.settle(runLoopTurns: 2)
        #expect(fixture.fakes.calls == [.pickFolders(prompt: "Choose folders to watch")])
        #expect(fixture.clipboard.setCalls == [
            .init(id: "folders", value: .folders([URL(fileURLWithPath: "/Library"), URL(fileURLWithPath: "/Users")])),
        ])
        #expect(host.render().pixelBytes != before.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("The number field puts back text that isn't a number and clamps the rest")
    func pluginNumberValidation() async throws {
        let fixture = SettingsFixture.make(.pluginControls)
        let (host, root) = fixture.hostDetail()
        let field = try #require(root.allDescendants(ofType: NSTextField.self).first { $0.isEditable })
        #expect(field.stringValue == "100")

        endEditing(field, with: "lots")
        await Task.yield()
        host.settle(runLoopTurns: 2)
        #expect(field.stringValue == "100")
        #expect(fixture.clipboard.setCalls.isEmpty)

        endEditing(field, with: "100")
        await Task.yield()
        host.settle(runLoopTurns: 2)
        #expect(fixture.clipboard.setCalls.isEmpty, "an unchanged value isn't sent")

        endEditing(field, with: " 9000 ")
        let committed = await settle(host, until: {
            fixture.clipboard.setCalls == [.init(id: "limit", value: .int(500))]
                && field.stringValue == "500"
        })
        #expect(committed)
        #expect(fixture.clipboard.setCalls == [.init(id: "limit", value: .int(500))])
        #expect(field.stringValue == "500")
        host.expectNeverPresented()
    }

    @Test("View shortcut Clear and Reset follow the shortcut")
    func pluginViewShortcutButtons() throws {
        let fixture = SettingsFixture.make(.pluginControls)
        let (host, root) = fixture.hostDetail()
        let recorder = try #require(root.allDescendants(ofType: RecorderButton.self).first)
        let clear = fixture.view.viewShortcutClearButton(for: fixture.clipboard)
        let reset = fixture.view.viewShortcutResetButton(for: fixture.clipboard)
        #expect(recorder.title == "⇧⌘Space")
        #expect(clear.title == "Clear")
        #expect(clear.isEnabled)
        #expect(reset.title == "Reset")
        #expect(!reset.isEnabled)
        let before = host.render()

        clear.press()
        host.settle(runLoopTurns: 2)
        #expect(fixture.fakes.calls == [.setViewShortcut(nil, "clipboard")])
        #expect(recorder.title == RecorderButton.emptyTitle)
        #expect(!fixture.view.viewShortcutClearButton(for: fixture.clipboard).isEnabled)
        let enabledReset = fixture.view.viewShortcutResetButton(for: fixture.clipboard)
        #expect(enabledReset.isEnabled)
        let afterClear = host.render()
        #expect(afterClear.pixelBytes != before.pixelBytes)

        enabledReset.press()
        host.settle(runLoopTurns: 2)
        #expect(recorder.title == "⇧⌘Space")
        #expect(fixture.view.viewShortcutClearButton(for: fixture.clipboard).isEnabled)
        #expect(!fixture.view.viewShortcutResetButton(for: fixture.clipboard).isEnabled)
        #expect(host.render().pixelBytes != afterClear.pixelBytes)
        host.expectNeverPresented()
    }

    @Test("A rejected view shortcut keeps the old one and records the error for that plugin")
    func pluginViewShortcutError() throws {
        let fixture = SettingsFixture.make(.pluginShortcutError)
        let (host, root) = fixture.hostDetail()
        let recorder = try #require(root.allDescendants(ofType: RecorderButton.self).first)
        #expect(recorder.title == "⇧⌘Space")
        #expect(fixture.model.viewShortcutErrors == ["clipboard": "⌃⌥Space is already in use."])
        host.expectNeverPresented()
    }

    @Test("A plugin without a view has no shortcut recorder")
    func pluginWithoutView() {
        let fixture = SettingsFixture(granted: Set(Permission.allCases), page: .plugin("calculator"))
        let (host, root) = fixture.hostDetail()
        #expect(root.allDescendants(ofType: RecorderButton.self).isEmpty)
        #expect(root.allDescendants(ofType: NSSwitch.self).count == 1)
        host.expectNeverPresented()
    }

    // MARK: Statistics

    @Test("The period control and the range stay in step both ways")
    func statisticsRangeControl() throws {
        let fixture = SettingsFixture.make(.statisticsFilled)
        let (host, root) = fixture.hostDetail()
        let control = try #require(root.allDescendants(ofType: NSSegmentedControl.self).first)
        #expect(control.segmentCount == UsageStats.Range.allCases.count)
        #expect((0..<control.segmentCount).map { control.label(forSegment: $0) }
                == UsageStats.Range.allCases.map(\.label))
        #expect(control.selectedSegment == 1)

        control.selectedSegment = 0
        control.sendOwnAction()
        host.settle(runLoopTurns: 2)
        #expect(fixture.statisticsState.range == .today)

        fixture.statisticsState.range = .all
        host.settle(runLoopTurns: 2)
        #expect(control.selectedSegment == 4)
        host.expectNeverPresented()
    }

    @Test("A use recorded while the page shows redraws it")
    func statisticsRedrawOnUse() {
        let fixture = SettingsFixture.make(.statisticsEmpty)
        let (host, _) = fixture.hostDetail()
        let empty = host.render()
        fixture.fillStatistics()
        let filled = host.render()
        #expect(empty.pixelBytes != filled.pixelBytes)
        host.expectNeverPresented()
    }

    // MARK: Sidebar

    @Test("Selecting a sidebar row navigates, and navigating selects the row")
    func sidebarSelection() async throws {
        let fixture = SettingsFixture.make(.general)
        let (host, root) = fixture.hostSidebar()
        let table = try #require(root.allDescendants(ofType: NSTableView.self).first)
        #expect(table.selectedRow == 0)

        table.selectRowIndexes([1], byExtendingSelection: false)
        #expect(await settle(until: { fixture.navigation.page == .statistics }))

        fixture.navigation.page = .general
        host.settle(runLoopTurns: 2)
        #expect(table.selectedRow == 0)
        host.expectNeverPresented()
    }

    // MARK: Snapshot fixture

    @Test("Every snapshot state renders the same pixels twice, offscreen",
          arguments: SettingsFixture.Scenario.allCases)
    func scenariosRenderDeterministically(_ scenario: SettingsFixture.Scenario) {
        let fixture = SettingsFixture.make(scenario)
        let (detail, _) = fixture.hostDetail()
        let first = detail.render()
        detail.settle(runLoopTurns: 2)
        let second = detail.render()
        #expect(first.pixelsWide == Int(SettingsFixture.detailSize.width * 2))
        #expect(first.pixelBytes == second.pixelBytes)
        #expect(first.inkedPixelCount(in: NSRect(x: 0, y: 0, width: first.pixelsWide, height: first.pixelsHigh)) > 0)
        detail.expectNeverPresented()

        let (sidebar, _) = fixture.hostSidebar()
        #expect(sidebar.render().pixelBytes == sidebar.render().pixelBytes)
        sidebar.expectNeverPresented()
    }

    @Test("Two fixtures in the same state render identically")
    func fixturesAreIndependentAndDeterministic() {
        let first = SettingsFixture.make(.pluginControls).hostDetail().host.render()
        let second = SettingsFixture.make(.pluginControls).hostDetail().host.render()
        #expect(first.pixelBytes == second.pixelBytes)
    }

    private func endEditing(_ field: NSTextField, with text: String) {
        field.stringValue = text
        field.delegate?.controlTextDidEndEditing?(
            Notification(name: NSControl.textDidEndEditingNotification, object: field))
    }
}

@MainActor
@Suite("Shortcut recorder", .serialized)
struct ShortcutRecorderTests {
    private func makeRecorder(_ shortcut: Shortcut? = .default)
        -> (host: OffscreenHost, button: RecorderButton, recorded: Box<[Shortcut]>, changes: Box<[Bool]>) {
        let host = OffscreenHost(size: NSSize(width: 200, height: 40))
        let button = RecorderButton()
        let recorded = Box<[Shortcut]>([])
        let changes = Box<[Bool]>([])
        button.shortcut = shortcut
        button.onRecord = { recorded.value.append($0) }
        button.onRecordingChange = { changes.value.append($0) }
        host.host(button)
        return (host, button, recorded, changes)
    }

    @Test("Shows the shortcut, or a prompt without one")
    func titles() {
        let (host, button, _, _) = makeRecorder()
        #expect(button.title == "⌥Space")
        button.shortcut = nil
        #expect(button.title == RecorderButton.emptyTitle)
        #expect(button.intrinsicContentSize.width >= 140)
        host.expectNeverPresented()
    }

    @Test("Clicking starts recording; a valid combination is recorded and stops it")
    func recordsValidShortcut() {
        let (host, button, recorded, changes) = makeRecorder()
        button.performClick(nil)
        #expect(button.isRecording)
        #expect(button.title == RecorderButton.recordingPrompt)
        #expect(host.window.firstResponder === button)

        host.press(.character(" "), modifiers: [.control, .option], via: .firstResponder)
        #expect(!button.isRecording)
        #expect(recorded.value == [SettingsFixture.otherShortcut])
        #expect(changes.value == [true, false])
        host.expectNeverPresented()
    }

    @Test("A combination without ⌘, ⌥ or ⌃ shows a hint and keeps listening")
    func rejectsPlainKeys() {
        let (host, button, recorded, changes) = makeRecorder()
        button.performClick(nil)
        host.press(.character(" "), modifiers: [.shift], via: .firstResponder)
        #expect(button.isRecording)
        #expect(button.hint == RecorderButton.modifierHint)
        #expect(button.title == RecorderButton.modifierHint)
        #expect(recorded.value.isEmpty)

        host.press(.character(" "), modifiers: [.command], via: .firstResponder)
        #expect(recorded.value == [Shortcut(keyCode: 49, modifiers: Shortcut.command)])
        #expect(changes.value == [true, false])
        host.expectNeverPresented()
    }

    @Test("An F-key needs no modifier")
    func functionKey() {
        let (host, button, recorded, _) = makeRecorder()
        button.performClick(nil)
        host.press(Key(characters: String(Character(UnicodeScalar(UInt16(NSF5FunctionKey))!)), keyCode: 96,
                       implicitModifiers: [.function]), via: .firstResponder)
        #expect(recorded.value.map(\.keyCode) == [96])
        host.expectNeverPresented()
    }

    @Test("Esc cancels without recording; clicking again cancels too")
    func cancels() {
        let (host, button, recorded, changes) = makeRecorder()
        button.performClick(nil)
        host.press(.escape, via: .firstResponder)
        #expect(!button.isRecording)
        #expect(button.title == "⌥Space")

        button.performClick(nil)
        button.performClick(nil)
        #expect(!button.isRecording)
        #expect(recorded.value.isEmpty)
        #expect(changes.value == [true, false, true, false])
        host.expectNeverPresented()
    }

    @Test("Losing key status, or leaving the window, stops recording")
    func stopsWithWindow() {
        let (host, button, _, changes) = makeRecorder()
        button.performClick(nil)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: host.window)
        #expect(!button.isRecording)
        #expect(host.window.firstResponder !== button)

        button.performClick(nil)
        button.removeFromSuperview()
        #expect(!button.isRecording)
        #expect(changes.value == [true, false, true, false])
        host.expectNeverPresented()
    }

    @Test("⌘ combinations arriving as key equivalents are recorded too")
    func keyEquivalents() throws {
        let (host, button, recorded, _) = makeRecorder()
        button.performClick(nil)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
            windowNumber: host.window.windowNumber, context: nil, characters: " ",
            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        #expect(button.performKeyEquivalent(with: event))
        #expect(recorded.value == [Shortcut(keyCode: 49, modifiers: Shortcut.command | Shortcut.option)])
        // Not recording: left to other key equivalents.
        #expect(!button.performKeyEquivalent(with: event))
        host.expectNeverPresented()
    }
}

@MainActor
@Suite("Settings window", .serialized)
struct SettingsWindowTests {
    /// Records what the controller asks of the app and the screen.
    final class PresenterLog {
        var activations = 0
        var shown: [NSWindow] = []
        var hides = 0
    }

    private func makeController(_ fixture: SettingsFixture)
        -> (controller: SettingsWindowController, log: PresenterLog, makes: Box<Int>) {
        let log = PresenterLog()
        let makes = Box(0)
        let presenter = SettingsWindowPresenter(
            activateApp: { log.activations += 1 },
            showWindow: { log.shown.append($0) },
            hideApp: { log.hides += 1 })
        let controller = SettingsWindowController(presenter: presenter) {
            makes.value += 1
            return fixture.view
        }
        return (controller, log, makes)
    }

    @Test("Show builds the window once, sized and styled, without putting it on screen")
    func windowSizingAndStyle() throws {
        let fixture = SettingsFixture.make(.general)
        let (controller, log, makes) = makeController(fixture)
        #expect(controller.window == nil)

        controller.show()
        let window = try #require(controller.window)
        #expect(window is SettingsWindow)
        #expect(window.contentRect(forFrameRect: window.frame).size == SettingsWindowController.contentSize)
        #expect(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .fullSizeContentView]))
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.toolbar != nil)
        #expect(window.toolbarStyle == .unified)
        #expect(!window.isReleasedWhenClosed)
        #expect(window.delegate === controller)

        let split = try #require(window.contentViewController as? NSSplitViewController)
        #expect(split.splitViewItems.count == 2)
        let sidebar = try #require(split.splitViewItems.first)
        #expect(sidebar.behavior == .sidebar)
        #expect(!sidebar.canCollapse)
        #expect(sidebar.minimumThickness == SettingsWindowController.sidebarWidth)
        #expect(sidebar.maximumThickness == SettingsWindowController.sidebarWidth)

        #expect(log.activations == 1)
        #expect(log.shown.count == 1 && log.shown.first === window)
        #expect(!window.isVisible)
        #expect(!NSApp.isActive)

        controller.show()
        #expect(controller.window === window)
        #expect(makes.value == 1)
        #expect(log.activations == 2)
        #expect(log.shown.count == 2)
    }

    @Test("Opening again after a visit forgets Cleared")
    func showResetsTransientState() {
        let fixture = SettingsFixture.make(.generalCleared)
        let (controller, _, _) = makeController(fixture)
        controller.show()
        #expect(!fixture.model.historyCleared)
        fixture.model.confirmClearUsage()
        // Never on screen, so every show is a fresh visit.
        controller.show()
        #expect(!fixture.model.usageCleared)
    }

    @Test("The title follows the shown page")
    func titleTracksPage() async throws {
        let fixture = SettingsFixture.make(.general)
        let (controller, _, _) = makeController(fixture)
        controller.show()
        let window = try #require(controller.window)
        #expect(window.title == "General")

        fixture.navigation.page = .plugin("clipboard")
        #expect(await settle(until: { window.title == "Clipboard" }))
        fixture.navigation.page = .statistics
        #expect(await settle(until: { window.title == "Statistics" }))
        fixture.navigation.page = .plugin("gone")
        #expect(await settle(until: { window.title == "Settings" }))
    }

    @Test("Esc closes the window and hands focus back by hiding the app")
    func escapeCloses() throws {
        let fixture = SettingsFixture.make(.general)
        let (controller, log, _) = makeController(fixture)
        controller.show()
        let window = try #require(controller.window)

        window.cancelOperation(nil)
        #expect(log.hides == 1)
        #expect(!window.isVisible)
        #expect(!NSApp.isActive)
    }
}

/// A reference to a value that closures can change.
final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
