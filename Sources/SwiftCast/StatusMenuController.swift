import AppKit
import SwiftCastCore
import SwiftCastPluginKit

/// SwiftCast's icon in the menu bar and its menu: Open SwiftCast, Settings and Quit. When an
/// enabled plugin needs a permission SwiftCast doesn't have, the menu leads with a way to it.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    var onOpen: () -> Void = {}
    /// Opens Settings at a page.
    var onSettings: (SettingsPage) -> Void = { _ in }

    private let host: PluginHost
    /// The menu bar item; `nil` when built without one (in tests).
    private let statusItem: NSStatusItem?
    private let missingPermissions: @MainActor ([any LauncherPlugin]) -> [Permission]
    let menu = NSMenu()
    /// "Permissions Needed…" and its separator, shown while a permission is missing.
    private let permissionItems: [NSMenuItem]

    /// The "Open SwiftCast" item, whose key equivalent shows the global shortcut.
    let openItem = NSMenuItem(title: "Open SwiftCast", action: #selector(open), keyEquivalent: "")

    /// - Parameters:
    ///   - statusBar: Where the icon goes; `nil` builds the menu without putting it in the menu bar.
    ///   - missingPermissions: What the given plugins need that isn't granted.
    init(host: PluginHost, statusBar: NSStatusBar? = .system,
         missingPermissions: @escaping @MainActor ([any LauncherPlugin]) -> [Permission] = {
             Permissions.shared.missing(for: $0)
         }) {
        self.host = host
        self.missingPermissions = missingPermissions
        statusItem = statusBar?.statusItem(withLength: NSStatusItem.squareLength)
        let permissions = NSMenuItem(title: "Permissions Needed…", action: #selector(showPermissions), keyEquivalent: "")
        permissions.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
        permissionItems = [permissions, .separator()]
        super.init()
        statusItem?.button?.image = StatusIcon.image

        permissions.target = self
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit SwiftCast", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem?.menu = menu
    }

    /// Shows or removes "Permissions Needed…" as the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let missing = !missingPermissions(host.enabledPlugins).isEmpty
        let shown = permissionItems[0].menu != nil
        if missing, !shown {
            for (offset, item) in permissionItems.enumerated() { menu.insertItem(item, at: offset) }
        } else if !missing, shown {
            for item in permissionItems { menu.removeItem(item) }
        }
    }

    @objc private func open() {
        onOpen()
    }

    @objc private func showSettings() {
        onSettings(.general)
    }

    @objc private func showPermissions() {
        onSettings(.general)
    }
}
