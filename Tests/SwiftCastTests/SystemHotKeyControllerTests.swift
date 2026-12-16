import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: hotkeys", .serialized)
struct SystemHotKeyControllerTests {
    // Layout-independent shortcuts (Space, Return, Tab and F-keys never consult the keyboard layout).
    private static let ctrlAltSpace = Shortcut(keyCode: 49, modifiers: Shortcut.control | Shortcut.option)
    private static let shiftCmdSpace = Shortcut(keyCode: 49, modifiers: Shortcut.shift | Shortcut.command)
    private static let cmdReturn = Shortcut(keyCode: 36, modifiers: Shortcut.command)
    private static let altTab = Shortcut(keyCode: 48, modifiers: Shortcut.option)
    private static let f5 = Shortcut(keyCode: 96, modifiers: 0)
    private static let altF5 = Shortcut(keyCode: 96, modifiers: Shortcut.option)

    private func makeRig(
        plugins: [any LauncherPlugin],
        disabled: Set<String> = []
    ) -> (world: SystemWorld, hotKeys: SystemFakeHotKeys, controller: HotKeyController) {
        let world = SystemWorld(plugins: plugins, disabled: disabled)
        let hotKeys = SystemFakeHotKeys()
        let controller = HotKeyController(
            settings: world.settings,
            host: world.host,
            model: world.model,
            register: hotKeys.register
        )
        return (world, hotKeys, controller)
    }

    // MARK: Registration and dispatch

    @Test("Start registers the launcher and enabled views, updates hints and menu item, and dispatches")
    func startRegistersAndDispatches() {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let snippets = SystemFakePlugin(
            id: "snippets", viewTitle: "Snippets", defaultViewShortcut: Self.cmdReturn)
        let disabledView = SystemFakePlugin(
            id: "disabledView", viewTitle: "Disabled View", defaultViewShortcut: Self.altTab)
        let plain = SystemFakePlugin(id: "plain", defaultViewShortcut: Self.f5)

        let (world, hotKeys, controller) = makeRig(
            plugins: [clipboard, snippets, disabledView, plain],
            disabled: ["disabledView"]
        )
        var toggles = 0
        var toggledViews: [String] = []
        controller.onToggle = { toggles += 1 }
        controller.onToggleView = { toggledViews.append($0.id) }

        let openItem = NSMenuItem(title: "Open SwiftCast", action: nil, keyEquivalent: "")
        controller.openMenuItem = openItem
        #expect(openItem.keyEquivalent == " ")
        #expect(openItem.keyEquivalentModifierMask == [.option])

        controller.start()
        #expect(hotKeys.active == [Shortcut.default, Self.shiftCmdSpace, Self.cmdReturn])
        #expect(world.model.viewShortcuts == ["clipboard": "⇧⌘Space", "snippets": "⌘↩"])

        #expect(hotKeys.press(.default))
        #expect(toggles == 1)
        #expect(hotKeys.press(Self.shiftCmdSpace))
        #expect(hotKeys.press(Self.cmdReturn))
        #expect(toggledViews == ["clipboard", "snippets"])
        #expect(!hotKeys.press(Self.altTab), "disabled plugin views are not registered")
        #expect(!hotKeys.press(Self.f5), "plugins without a view are not registered")
        #expect(NSApp?.isActive != true)
    }

    @Test("Start continues registering views when the launcher shortcut is taken, and skips launcher duplicates")
    func startWithTakenAndDuplicateViewShortcut() {
        let colliding = SystemFakePlugin(
            id: "colliding", viewTitle: "Colliding", defaultViewShortcut: .default)
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)

        let (world, hotKeys, controller) = makeRig(plugins: [colliding, clipboard])
        var toggles = 0
        var toggledViews: [String] = []
        controller.onToggle = { toggles += 1 }
        controller.onToggleView = { toggledViews.append($0.id) }

        hotKeys.taken = [.default]
        controller.start()
        #expect(hotKeys.active == [Self.shiftCmdSpace])
        #expect(!hotKeys.press(.default))
        #expect(hotKeys.press(Self.shiftCmdSpace))
        #expect(toggledViews == ["clipboard"])

        // Once the launcher shortcut is free, reregister gives it to the launcher, not the colliding view.
        hotKeys.taken = []
        world.settings.shortcut = .default
        controller.reregister()
        #expect(hotKeys.active == [.default, Self.shiftCmdSpace])
        #expect(hotKeys.press(.default))
        #expect(toggles == 1)
        #expect(toggledViews == ["clipboard"])
    }

    // MARK: Conflicts

    @Test("Changing the launcher shortcut rejects conflicts with enabled or disabled views")
    func launcherShortcutConflicts() {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let disabledView = SystemFakePlugin(
            id: "disabledView", viewTitle: "Disabled View", defaultViewShortcut: Self.altTab)

        let (world, hotKeys, controller) = makeRig(
            plugins: [clipboard, disabledView], disabled: ["disabledView"])
        controller.start()
        let attemptsBefore = hotKeys.attempts.count

        #expect(controller.setShortcut(Self.shiftCmdSpace) == "⇧⌘Space already opens Clipboard History.")
        #expect(controller.setShortcut(Self.altTab) == "⌥⇥ already opens Disabled View.")
        #expect(hotKeys.attempts.count == attemptsBefore, "conflicts fail before touching the system")
        #expect(world.settings.shortcut == .default)
        #expect(hotKeys.active == [.default, Self.shiftCmdSpace])

        // Re-setting the launcher's own shortcut is not a conflict.
        #expect(controller.setShortcut(.default) == nil)
        #expect(hotKeys.active == [Self.shiftCmdSpace, .default])
    }

    @Test("Changing a view shortcut rejects conflicts with the launcher and other views, and ignores unknown plugins")
    func viewShortcutConflicts() {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let snippets = SystemFakePlugin(
            id: "snippets", viewTitle: "Snippets", defaultViewShortcut: Self.cmdReturn)

        let (world, hotKeys, controller) = makeRig(plugins: [clipboard, snippets])
        controller.start()
        let attemptsBefore = hotKeys.attempts.count

        #expect(controller.setViewShortcut(Self.altTab, for: "unknown") == nil)
        #expect(controller.setViewShortcut(.default, for: "clipboard") == "⌥Space already opens SwiftCast.")
        #expect(controller.setViewShortcut(Self.cmdReturn, for: "clipboard") == "⌘↩ already opens Snippets.")
        #expect(hotKeys.attempts.count == attemptsBefore)
        #expect(world.settings.viewShortcut(for: clipboard) == Self.shiftCmdSpace)
        #expect(hotKeys.active == [.default, Self.shiftCmdSpace, Self.cmdReturn])

        // Re-setting the plugin's own shortcut succeeds.
        #expect(controller.setViewShortcut(Self.shiftCmdSpace, for: "clipboard") == nil)
        #expect(hotKeys.active == [.default, Self.cmdReturn, Self.shiftCmdSpace])
    }

    // MARK: Rollback and updates

    @Test("A failed launcher registration rolls back the previous hotkey, setting and menu item")
    func launcherRollbackWhenTaken() {
        let (world, hotKeys, controller) = makeRig(plugins: [])
        let openItem = NSMenuItem(title: "Open SwiftCast", action: nil, keyEquivalent: "")
        controller.openMenuItem = openItem
        var toggles = 0
        controller.onToggle = { toggles += 1 }
        controller.start()

        hotKeys.taken = [Self.ctrlAltSpace]
        #expect(controller.setShortcut(Self.ctrlAltSpace) == "⌃⌥Space is already used by another app.")
        #expect(world.settings.shortcut == .default)
        #expect(hotKeys.active == [.default])
        #expect(openItem.keyEquivalent == " ")
        #expect(openItem.keyEquivalentModifierMask == [.option])
        #expect(hotKeys.press(.default))
        #expect(toggles == 1)

        // When free, changing succeeds and updates the menu item.
        hotKeys.taken = []
        #expect(controller.setShortcut(Self.ctrlAltSpace) == nil)
        #expect(world.settings.shortcut == Self.ctrlAltSpace)
        #expect(hotKeys.active == [Self.ctrlAltSpace])
        #expect(openItem.keyEquivalent == " ")
        #expect(openItem.keyEquivalentModifierMask == [.control, .option])
        #expect(!hotKeys.press(.default))
        #expect(hotKeys.press(Self.ctrlAltSpace))
        #expect(toggles == 2)

        // A key with no menu equivalent clears the menu item's keyEquivalent while keeping its modifiers.
        #expect(controller.setShortcut(Self.altF5) == nil)
        #expect(openItem.keyEquivalent == "")
        #expect(openItem.keyEquivalentModifierMask == [.option])
    }

    @Test("A failed view registration rolls back; clearing turns off the default and refreshes hints")
    func viewRollbackAndClear() {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let snippets = SystemFakePlugin(id: "snippets", viewTitle: "Snippets")

        let (world, hotKeys, controller) = makeRig(plugins: [clipboard, snippets])
        var toggledViews: [String] = []
        var refreshes = 0
        controller.onToggleView = { toggledViews.append($0.id) }
        controller.start()
        world.model.onResultsChange = { refreshes += 1 }

        // Taken shortcut rolls back to the plugin's previous view hotkey.
        hotKeys.taken = [Self.ctrlAltSpace]
        #expect(controller.setViewShortcut(Self.ctrlAltSpace, for: "clipboard")
                == "⌃⌥Space is already used by another app.")
        #expect(world.settings.viewShortcut(for: clipboard) == Self.shiftCmdSpace)
        #expect(world.model.viewShortcuts == ["clipboard": "⇧⌘Space"])
        #expect(refreshes == 0)
        #expect(hotKeys.press(Self.shiftCmdSpace))
        #expect(toggledViews == ["clipboard"])

        // Taken shortcut on a plugin without one leaves it unregistered.
        #expect(controller.setViewShortcut(Self.ctrlAltSpace, for: "snippets")
                == "⌃⌥Space is already used by another app.")
        #expect(world.settings.viewShortcut(for: snippets) == nil)
        #expect(world.model.viewShortcuts == ["clipboard": "⇧⌘Space"])

        // Clearing removes the hotkey and stores an explicit nil so the default doesn't return.
        #expect(controller.setViewShortcut(nil, for: "clipboard") == nil)
        #expect(world.settings.viewShortcut(for: clipboard) == nil)
        #expect(world.model.viewShortcuts.isEmpty)
        #expect(refreshes == 1)
        #expect(!hotKeys.press(Self.shiftCmdSpace))

        // Setting a valid shortcut on snippets registers it and updates hints.
        #expect(controller.setViewShortcut(Self.altTab, for: "snippets") == nil)
        #expect(world.model.viewShortcuts == ["snippets": "⌥⇥"])
        #expect(refreshes == 2)
        #expect(hotKeys.press(Self.altTab))
        #expect(toggledViews == ["clipboard", "snippets"])
    }

    @Test("Disabled plugins store view shortcuts without registering until enabled, and disabling unregisters")
    func pluginEnableDisableHotKeys() {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let snippets = SystemFakePlugin(id: "snippets", viewTitle: "Snippets")

        let (world, hotKeys, controller) = makeRig(plugins: [clipboard, snippets], disabled: ["snippets"])
        controller.start()

        // While disabled, setting a shortcut doesn't attempt OS registration (even if taken).
        hotKeys.taken = [Self.altTab]
        #expect(controller.setViewShortcut(Self.altTab, for: "snippets") == nil)
        #expect(world.settings.viewShortcut(for: snippets) == Self.altTab)
        #expect(hotKeys.active == [.default, Self.shiftCmdSpace])
        #expect(world.model.viewShortcuts == ["clipboard": "⇧⌘Space"])

        // Enabling snippets and disabling clipboard swaps the active view hotkeys and hints.
        hotKeys.taken = []
        world.host.setDisabled(["clipboard"])
        controller.registerViewHotKeys()
        #expect(hotKeys.active == [.default, Self.altTab])
        #expect(world.model.viewShortcuts == ["snippets": "⌥⇥"])
        #expect(!hotKeys.press(Self.shiftCmdSpace))
    }

    // MARK: Recording

    @Test("Recording releases every hotkey, defers reregistration, and restores all hotkeys when done")
    func recordingPausesAndRestores() {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let (_, hotKeys, controller) = makeRig(plugins: [clipboard])
        var toggles = 0
        var toggledViews: [String] = []
        controller.onToggle = { toggles += 1 }
        controller.onToggleView = { toggledViews.append($0.id) }
        controller.start()

        controller.setRecording(true)
        #expect(hotKeys.active.isEmpty)
        #expect(!hotKeys.press(.default))
        #expect(!hotKeys.press(Self.shiftCmdSpace))

        let attemptsWhilePaused = hotKeys.attempts.count
        controller.reregister()
        controller.registerViewHotKeys()
        #expect(hotKeys.attempts.count == attemptsWhilePaused)
        #expect(hotKeys.active.isEmpty)

        controller.setRecording(false)
        #expect(hotKeys.active == [.default, Self.shiftCmdSpace])
        #expect(hotKeys.press(.default))
        #expect(hotKeys.press(Self.shiftCmdSpace))
        #expect(toggles == 1)
        #expect(toggledViews == ["clipboard"])
        #expect(NSApp?.isActive != true)
    }
}
