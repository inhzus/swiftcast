import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: app settings reload and migration", .serialized)
struct SystemAppSettingsTests {
    private static let ctrlAltSpace = Shortcut(keyCode: 49, modifiers: Shortcut.control | Shortcut.option)
    private static let shiftCmdSpace = Shortcut(keyCode: 49, modifiers: Shortcut.shift | Shortcut.command)
    private static let cmdReturn = Shortcut(keyCode: 36, modifiers: Shortcut.command)
    private static let altTab = Shortcut(keyCode: 48, modifiers: Shortcut.option)

    @Test("Empty defaults load default values and all changes round-trip across instances")
    func defaultsAndRoundTrip() throws {
        let suite = SystemTestDefaults()
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let snippets = SystemFakePlugin(
            id: "snippets", viewTitle: "Snippets", defaultViewShortcut: Self.altTab)
        let otherView = SystemFakePlugin(
            id: "other", viewTitle: "Other", defaultViewShortcut: Self.ctrlAltSpace)
        let plain = SystemFakePlugin(id: "plain", defaultViewShortcut: Self.cmdReturn)

        let settings = AppSettings(defaults: suite.defaults)
        #expect(settings.shortcut == .default)
        #expect(settings.viewShortcuts.isEmpty)
        #expect(settings.restoreInterval == 60)
        #expect(settings.launcherInputSource == .unchanged)
        #expect(settings.disabledPlugins.isEmpty)

        settings.shortcut = Self.ctrlAltSpace
        settings.viewShortcuts["clipboard"] = .some(nil)
        settings.viewShortcuts["snippets"] = .some(Self.cmdReturn)
        settings.viewShortcuts["plain"] = .some(Self.altTab)
        settings.restoreInterval = 0
        settings.launcherInputSource = .fixed("com.apple.keylayout.German")
        settings.disabledPlugins = ["snippets", "apps"]
        #expect(suite.defaults.stringArray(forKey: "disabledPlugins") == ["apps", "snippets"])

        let reloaded = AppSettings(defaults: suite.defaults)
        #expect(reloaded.shortcut == Self.ctrlAltSpace)
        #expect(try #require(reloaded.viewShortcuts["clipboard"]) == nil)
        #expect(reloaded.viewShortcut(for: clipboard) == nil, "an explicit clear does not revert to the default")
        #expect(reloaded.viewShortcut(for: snippets) == Self.cmdReturn)
        #expect(reloaded.viewShortcut(for: otherView) == Self.ctrlAltSpace)
        #expect(reloaded.viewShortcut(for: plain) == nil, "plugins without a view never report a view shortcut")
        #expect(reloaded.restoreInterval == 0)
        #expect(reloaded.launcherInputSource == .fixed("com.apple.keylayout.German"))
        #expect(reloaded.disabledPlugins == ["apps", "snippets"])
    }

    @Test("Initialization removes retired keys while keeping current settings and plugin preferences")
    func removesRetiredKeys() {
        let suite = SystemTestDefaults()
        let retired = [
            "searchFolders",
            "launchHistory",
            "queryHistory",
            "launcherPlacement",
            "lastLauncherInputSource",
        ]
        for key in retired {
            suite.defaults.set("legacy-\(key)", forKey: key)
        }
        suite.defaults.set(120.0, forKey: "restoreInterval")
        suite.defaults.set(["maxItems": 250], forKey: "clipboard")

        let settings = AppSettings(defaults: suite.defaults)
        for key in retired {
            #expect(suite.defaults.object(forKey: key) == nil, "retired key \(key) should be removed")
        }
        #expect(settings.restoreInterval == 120)
        #expect(suite.defaults.dictionary(forKey: "clipboard")?["maxItems"] as? Int == 250)
    }

    @Test("Corrupt or mismatched stored values fall back to defaults")
    func corruptValuesFallBack() {
        let suite = SystemTestDefaults()
        let badJSON = Data("not json".utf8)
        suite.defaults.set(badJSON, forKey: "hotKey")
        suite.defaults.set(badJSON, forKey: "viewShortcuts")
        suite.defaults.set(badJSON, forKey: "launcherInputSource")
        suite.defaults.set("not a number", forKey: "restoreInterval")
        suite.defaults.set(42, forKey: "disabledPlugins")

        let settings = AppSettings(defaults: suite.defaults)
        #expect(settings.shortcut == .default)
        #expect(settings.viewShortcuts.isEmpty)
        #expect(settings.restoreInterval == 60)
        #expect(settings.launcherInputSource == .unchanged)
        #expect(settings.disabledPlugins.isEmpty)
    }

    @Test("External defaults edits reload changed values and fire callbacks only for actual changes")
    func externalEditsReloadAndNotify() throws {
        let suite = SystemTestDefaults()
        let settings = AppSettings(defaults: suite.defaults)
        var shortcutChanges = 0
        var pluginChanges = 0
        settings.onShortcutsChange = { shortcutChanges += 1 }
        settings.onPluginsChange = { pluginChanges += 1 }

        // The app's own writes don't trigger external shortcut reloads or double plugin notifications.
        settings.shortcut = Self.ctrlAltSpace
        settings.viewShortcuts["clipboard"] = .some(Self.cmdReturn)
        settings.disabledPlugins = ["apps"]
        #expect(shortcutChanges == 0)
        #expect(pluginChanges == 1)

        // Writing the same shortcut value externally changes nothing.
        suite.defaults.set(try JSONEncoder().encode(Self.ctrlAltSpace), forKey: "hotKey")
        #expect(shortcutChanges == 0)

        // External shortcut change updates the property and notifies once.
        suite.defaults.set(try JSONEncoder().encode(Self.altTab), forKey: "hotKey")
        #expect(settings.shortcut == Self.altTab)
        #expect(shortcutChanges == 1)
        #expect(pluginChanges == 1)

        // External viewShortcuts change updates the dictionary and notifies once.
        let externalViews: [String: Shortcut?] = ["clipboard": nil]
        suite.defaults.set(try JSONEncoder().encode(externalViews), forKey: "viewShortcuts")
        #expect(try #require(settings.viewShortcuts["clipboard"]) == nil)
        #expect(shortcutChanges == 2)

        // Removing hotKey externally falls back to the default and notifies.
        suite.defaults.removeObject(forKey: "hotKey")
        #expect(settings.shortcut == .default)
        #expect(shortcutChanges == 3)

        // Non-shortcut external writes update values without firing onShortcutsChange.
        suite.defaults.set(300.0, forKey: "restoreInterval")
        #expect(settings.restoreInterval == 300)
        suite.defaults.set(try JSONEncoder().encode(LauncherInputSource.lastUsed), forKey: "launcherInputSource")
        #expect(settings.launcherInputSource == .lastUsed)
        #expect(shortcutChanges == 3)
        #expect(pluginChanges == 1)

        // External disabledPlugins change updates and triggers onPluginsChange once.
        suite.defaults.set(["clipboard", "apps"], forKey: "disabledPlugins")
        #expect(settings.disabledPlugins == ["apps", "clipboard"])
        #expect(pluginChanges == 2)
        #expect(shortcutChanges == 3)

        // Unrelated keys are ignored.
        suite.defaults.set("ignored", forKey: "unrelatedKey")
        #expect(shortcutChanges == 3)
        #expect(pluginChanges == 2)
    }

    @Test("External shortcut reloads reregister hotkeys unless the recorder is active")
    func externalShortcutReloadDrivesHotKeyController() throws {
        let clipboard = SystemFakePlugin(
            id: "clipboard", viewTitle: "Clipboard History", defaultViewShortcut: Self.shiftCmdSpace)
        let world = SystemWorld(plugins: [clipboard])
        let fakeHotKeys = SystemFakeHotKeys()
        let hotKeys = HotKeyController(
            settings: world.settings,
            host: world.host,
            model: world.model,
            register: fakeHotKeys.register
        )
        let openItem = NSMenuItem(title: "Open SwiftCast", action: nil, keyEquivalent: "")
        hotKeys.openMenuItem = openItem
        hotKeys.start()
        world.settings.onShortcutsChange = { hotKeys.reregister() }

        world.suite.defaults.set(try JSONEncoder().encode(Self.ctrlAltSpace), forKey: "hotKey")
        let views: [String: Shortcut?] = ["clipboard": Self.cmdReturn]
        world.suite.defaults.set(try JSONEncoder().encode(views), forKey: "viewShortcuts")

        #expect(fakeHotKeys.active == [Self.ctrlAltSpace, Self.cmdReturn])
        #expect(openItem.keyEquivalent == " ")
        #expect(openItem.keyEquivalentModifierMask == [.control, .option])
        #expect(world.model.viewShortcuts == ["clipboard": "⌘↩"])

        // While recording, external changes update settings but wait until recording ends to register.
        hotKeys.setRecording(true)
        world.suite.defaults.set(try JSONEncoder().encode(Self.altTab), forKey: "hotKey")
        #expect(world.settings.shortcut == Self.altTab)
        #expect(fakeHotKeys.active.isEmpty)

        hotKeys.setRecording(false)
        #expect(fakeHotKeys.active == [Self.altTab, Self.cmdReturn])
        #expect(openItem.keyEquivalent == "\t")
        #expect(openItem.keyEquivalentModifierMask == [.option])
        #expect(NSApp?.isActive != true)
    }
}
