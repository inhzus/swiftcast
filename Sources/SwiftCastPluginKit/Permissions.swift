import Foundation

/// A macOS privacy permission a plugin can need. The app shows each one an enabled plugin
/// needs on Settings → General, with whether it's granted and a way to grant it.
public enum Permission: String, Hashable, Sendable, CaseIterable {
    case accessibility
    case fullDiskAccess

    /// As System Settings → Privacy & Security names it.
    public var name: String {
        switch self {
        case .accessibility: "Accessibility"
        case .fullDiskAccess: "Full Disk Access"
        }
    }
}

/// A permission a plugin needs, and what for, e.g. "To paste entries into the app you're in".
public struct PermissionNeed: Hashable, Sendable {
    public var permission: Permission
    public var reason: String

    public init(_ permission: Permission, reason: String) {
        self.permission = permission
        self.reason = reason
    }
}
