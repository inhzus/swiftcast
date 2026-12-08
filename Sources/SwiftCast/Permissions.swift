import AppKit
import ApplicationServices
import Observation
import SwiftCastPluginKit

/// Which macOS permissions SwiftCast has, for the ones plugins need (`LauncherPlugin.permissions`).
/// Checked again whenever SwiftCast becomes active, since the user grants them in System
/// Settings and comes back.
@MainActor
@Observable
final class Permissions {
    static let shared = Permissions()

    private(set) var granted: Set<Permission> = []
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Permissions.shared.refresh() }
        }
    }

    func refresh() {
        let now = Set(Permission.allCases.filter(Self.isGranted))
        if now != granted { granted = now }
    }

    func isGranted(_ permission: Permission) -> Bool {
        granted.contains(permission)
    }

    /// What `plugins` need that isn't granted, by permission.
    func missing(for plugins: [any LauncherPlugin]) -> [Permission] {
        refresh()
        return Self.needs(of: plugins).map(\.permission).filter { !isGranted($0) }
    }

    /// Each permission `plugins` need, with which plugin needs it and why, in a stable order.
    static func needs(of plugins: [any LauncherPlugin]) -> [Need] {
        Permission.allCases.compactMap { permission in
            let uses = plugins.flatMap { plugin in
                plugin.permissions.filter { $0.permission == permission }.map { Need.Use(plugin: plugin.name, reason: $0.reason) }
            }
            return uses.isEmpty ? nil : Need(permission: permission, uses: uses)
        }
    }

    /// A permission and the features that need it.
    struct Need {
        struct Use {
            var plugin: String
            var reason: String
        }

        var permission: Permission
        var uses: [Use]
    }

    /// Opens the permission's list in System Settings → Privacy & Security.
    static func openSettings(for permission: Permission) {
        let anchor = switch permission {
        case .accessibility: "Privacy_Accessibility"
        case .fullDiskAccess: "Privacy_AllFiles"
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }

    /// Files only Full Disk Access can read, any of which may be missing.
    private static let fullDiskAccessProbes = [
        "/Library/Application Support/com.apple.TCC/TCC.db",
        "~/Library/Application Support/com.apple.TCC/TCC.db",
        "~/Library/Safari/Bookmarks.plist",
    ]

    private static func isGranted(_ permission: Permission) -> Bool {
        switch permission {
        case .accessibility:
            return AXIsProcessTrusted()
        case .fullDiskAccess:
            // No API says; the usual probe is opening a file only Full Disk Access can read.
            // The system TCC database is on every Mac (the user's isn't, on macOS 27); the
            // others are fallbacks. `isReadableFile` only checks POSIX permissions, so it says
            // yes either way.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return Self.fullDiskAccessProbes.contains { path in
                guard let handle = FileHandle(forReadingAtPath: path.replacingOccurrences(of: "~", with: home)) else {
                    return false
                }
                try? handle.close()
                return true
            }
        }
    }
}
