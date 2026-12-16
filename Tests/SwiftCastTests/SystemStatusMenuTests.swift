import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: status menu", .serialized)
struct SystemStatusMenuTests {
    @MainActor
    private final class FakePermissionState {
        var granted: Set<Permission> = []
        var checkedPlugins: [[String]] = []
    }

    private func makePermissions(_ state: FakePermissionState) -> Permissions {
        Permissions(check: { state.granted.contains($0) }, refreshesOnActivation: false)
    }

    @Test("Default menu holds Open, Settings and Quit with their shortcuts and targets")
    func defaultMenuContents() {
        let world = SystemWorld(plugins: [])
        let controller = StatusMenuController(
            host: world.host, statusBar: nil, missingPermissions: { _ in [] })

        #expect(controller.menu.delegate === controller)
        let items = controller.menu.items
        #expect(items.count == 5)
        #expect(items[0] === controller.openItem)
        #expect(items[0].title == "Open SwiftCast")
        #expect(items[0].keyEquivalent == "")
        #expect(items[0].target === controller)
        #expect(items[1].isSeparatorItem)
        #expect(items[2].title == "Settings…")
        #expect(items[2].keyEquivalent == ",")
        #expect(items[2].target === controller)
        #expect(items[3].isSeparatorItem)
        #expect(items[4].title == "Quit SwiftCast")
        #expect(items[4].keyEquivalent == "q")
        #expect(items[4].action == #selector(NSApplication.terminate(_:)))
        #expect(items[4].target == nil)
        #expect(NSApp?.isActive != true)
    }

    @Test("Permissions Needed appears when an enabled plugin lacks a permission and clears once granted or disabled")
    func permissionsRowLifecycle() {
        let clipboard = SystemFakePlugin(id: "clipboard")
        clipboard.permissions = [PermissionNeed(.accessibility, reason: "To paste")]
        let apps = SystemFakePlugin(id: "apps")
        apps.permissions = [PermissionNeed(.fullDiskAccess, reason: "To index")]

        let world = SystemWorld(plugins: [clipboard, apps])
        let state = FakePermissionState()
        let permissions = makePermissions(state)
        let controller = StatusMenuController(
            host: world.host,
            statusBar: nil,
            missingPermissions: { permissions.missing(for: $0) }
        )

        #expect(controller.menu.items.count == 5)

        // Missing permissions insert the warning item and its separator at the top, without duplicating.
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 7)
        #expect(controller.menu.items[0].title == "Permissions Needed…")
        #expect(controller.menu.items[0].image != nil)
        #expect(controller.menu.items[0].target === controller)
        #expect(controller.menu.items[1].isSeparatorItem)
        #expect(controller.menu.items[2] === controller.openItem)

        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 7, "repeated updates do not duplicate the row")

        // Granting one of two keeps the row.
        state.granted = [.accessibility]
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 7)

        // Disabling the plugin that needed the remaining permission removes the row.
        world.host.setDisabled(["apps"])
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 5)
        #expect(controller.menu.items[0] === controller.openItem)

        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 5)

        // Re-enabling brings it back; granting Full Disk Access clears it again.
        world.host.setDisabled([])
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 7)

        state.granted = [.accessibility, .fullDiskAccess]
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.count == 5)
        #expect(NSApp?.isActive != true)
    }

    @Test("Menu actions route Open, Settings and Permissions Needed to their callbacks")
    func menuActionsDispatch() {
        _ = NSApplication.shared
        let clipboard = SystemFakePlugin(id: "clipboard")
        clipboard.permissions = [PermissionNeed(.accessibility, reason: "To paste")]
        let world = SystemWorld(plugins: [clipboard])
        let controller = StatusMenuController(
            host: world.host, statusBar: nil, missingPermissions: { _ in [.accessibility] })

        var opens = 0
        var settingsPages: [SettingsPage] = []
        controller.onOpen = { opens += 1 }
        controller.onSettings = { settingsPages.append($0) }

        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items[0].title == "Permissions Needed…")
        #expect(controller.menu.items[2].title == "Open SwiftCast")
        #expect(controller.menu.items[4].title == "Settings…")
        #expect(controller.menu.items[6].title == "Quit SwiftCast")

        controller.menu.performActionForItem(at: 0)
        controller.menu.performActionForItem(at: 2)
        controller.menu.performActionForItem(at: 4)

        #expect(opens == 1)
        #expect(settingsPages == [.general, .general])
        #expect(NSApp?.isActive != true)
    }

    @Test("Updating the menu checks permissions only for enabled plugins")
    func checksOnlyEnabledPlugins() {
        let clipboard = SystemFakePlugin(id: "clipboard")
        let snippets = SystemFakePlugin(id: "snippets")
        let off = SystemFakePlugin(id: "off")
        let world = SystemWorld(plugins: [clipboard, snippets, off], disabled: ["off"])
        let state = FakePermissionState()
        let controller = StatusMenuController(
            host: world.host,
            statusBar: nil,
            missingPermissions: { plugins in
                state.checkedPlugins.append(plugins.map(\.id))
                return []
            }
        )

        controller.menuNeedsUpdate(controller.menu)
        world.host.setDisabled(["snippets", "off"])
        controller.menuNeedsUpdate(controller.menu)

        #expect(state.checkedPlugins == [["clipboard", "snippets"], ["clipboard"]])
    }
}
