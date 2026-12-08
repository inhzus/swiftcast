// Adapted from ClearBar's `ControlCenterBridge.swift`
// (https://github.com/limingming66/clear-bar), Copyright (c) 2026 Marco Lee, used under the
// MIT License; see THIRD_PARTY_NOTICES.md. ClearBar worked out where macOS 27 keeps the menu
// bar's list of apps and how to change it without Accessibility or Screen Recording access.
//
// Changes from ClearBar: parsing and editing are pure functions over the domain's dictionary,
// so they can be tested without touching the system; the domain's state (unsupported, needs
// Full Disk Access, ready) is reported instead of thrown; only `isAllowed` is ever changed
// (ClearBar's "Fix", which deletes a record, isn't carried over); and every change restarts
// MenuBarAgent, as ClearBar's `reloadMenuBarAgent` does, since on macOS 27.0.1 the menu bar
// doesn't pick up a change otherwise.

import Foundation
import SwiftCastPluginKit

/// One app in the menu bar's list (System Settings → Menu Bar → Allow in the Menu Bar).
struct MenuBarRecord: Equatable, Sendable {
    /// The app's bundle ID, or `loc:<kind>:<value>` for an entry found by another location.
    var key: String
    var bundleID: String?
    /// The app's or executable's path, for an entry without a bundle ID.
    var path: String?
    /// Whether the app may show its icons in the menu bar.
    var isAllowed: Bool
}

/// What reading the menu bar's list found.
enum MenuBarListState: Equatable, Sendable {
    /// This macOS keeps no such list (it's new in macOS 27), or keeps it in a form we don't know.
    case unsupported
    /// The list's file exists but can't be read: SwiftCast needs Full Disk Access.
    case needsAccess
    case ready([MenuBarRecord])
}

/// Reads and changes the menu bar's list of apps. Calls block, so make them off the main actor.
protocol MenuBarListStore: Sendable {
    func read() -> MenuBarListState
    /// Sets `isAllowed` of the apps whose keys are given; other entries are left alone.
    func setAllowed(_ changes: [String: Bool]) throws
}

struct MenuBarListError: Error, CustomStringConvertible {
    let description: String
}

/// The list as macOS 27 keeps it: the `trackedApplications` key of Control Center's preferences
/// in its group container, a binary plist (an array of alternating key and value dictionaries)
/// stored as data. Reached through `defaults`, so cfprefsd sees writes and the menu bar updates.
struct ControlCenterMenuBarList: MenuBarListStore {
    static let domainPath = FileManager.default.homeDirectoryForCurrentUser.path
        + "/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter"

    /// Where the domain is saved once, before the first change, in case macOS's format changes
    /// under us and the user wants it back.
    static let backupURL = Database.directory.appending(path: "MenuBar/controlcenter-backup.plist")

    func read() -> MenuBarListState {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else { return .unsupported }
        let domain: [String: Any]
        do {
            domain = try Self.export()
        } catch {
            Log.error("can't read the menu bar list (\(error))", category: "menuBar")
            return .unsupported
        }
        // Without Full Disk Access, `defaults` reads the domain as empty.
        if domain.isEmpty {
            return FileManager.default.fileExists(atPath: Self.domainPath + ".plist") && !Self.canReadFile
                ? .needsAccess : .unsupported
        }
        do {
            return try TrackedApplications.records(in: domain).map(MenuBarListState.ready) ?? .unsupported
        } catch {
            Log.error("can't parse the menu bar list (\(error))", category: "menuBar")
            return .unsupported
        }
    }

    func setAllowed(_ changes: [String: Bool]) throws {
        guard !changes.isEmpty else { return }
        backUpOnce()
        let domain = try Self.export()
        guard !domain.isEmpty else { throw MenuBarListError(description: "no access to Control Center's preferences") }
        let (updated, changed) = try TrackedApplications.applying(changes, to: domain)
        guard changed > 0 else { return }
        try Self.import(PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0))
        Self.reloadMenuBar()
    }

    /// MenuBarAgent, which draws apps' menu bar icons, reads the list when it starts and doesn't
    /// notice `defaults import`; launchd starts it again at once, with the new list.
    private static func reloadMenuBar() {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/killall")
        process.arguments = ["MenuBarAgent"]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Log.error("can't restart MenuBarAgent (\(error))", category: "menuBar")
        }
    }

    private static var canReadFile: Bool {
        FileHandle(forReadingAtPath: domainPath + ".plist") != nil
    }

    private func backUpOnce() {
        let fm = FileManager.default
        let source = Self.domainPath + ".plist"
        guard !fm.fileExists(atPath: Self.backupURL.path), fm.fileExists(atPath: source) else { return }
        do {
            try fm.createDirectory(at: Self.backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: URL(filePath: source), to: Self.backupURL)
        } catch {
            Log.error("can't back up Control Center's preferences (\(error))", category: "menuBar")
        }
    }

    private static func export() throws -> [String: Any] {
        let output = try defaults(["export", domainPath, "-"], input: nil)
        let plist = try PropertyListSerialization.propertyList(from: output, options: [], format: nil)
        guard let domain = plist as? [String: Any] else {
            throw MenuBarListError(description: "the domain isn't a dictionary")
        }
        return domain
    }

    private static func `import`(_ data: Data) throws {
        _ = try defaults(["import", domainPath, "-"], input: data)
    }

    /// Runs `/usr/bin/defaults`, feeding it `input`, and returns what it printed.
    private static func defaults(_ arguments: [String], input: Data?) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/defaults")
        process.arguments = arguments
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        if input != nil { process.standardInput = stdin }
        try process.run()
        if let input {
            // Written on another thread so a full stdout pipe can't deadlock the two.
            let writer = stdin.fileHandleForWriting
            DispatchQueue.global(qos: .userInitiated).async {
                writer.write(input)
                try? writer.close()
            }
        }
        // Read stderr alongside stdout for the same reason.
        nonisolated(unsafe) var errorData = Data()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            errorData = stderr.fileHandleForReading.readDataToEndOfFile()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw MenuBarListError(description: "defaults \(arguments[0]) failed: \(message.isEmpty ? "exit \(process.terminationStatus)" : message)")
        }
        return output
    }
}

/// Reading and editing `trackedApplications` within the domain's dictionary.
enum TrackedApplications {
    static let key = "trackedApplications"

    /// The apps in `domain`, one per key in the order found; `nil` when it has no list.
    static func records(in domain: [String: Any]) throws -> [MenuBarRecord]? {
        guard let data = domain[key] as? Data else { return nil }
        var seen = Set<String>()
        var records: [MenuBarRecord] = []
        for entry in try entries(in: data).entries {
            guard let entry = entry as? [String: Any], let isAllowed = entry["isAllowed"] as? Bool,
                  let identity = identity(of: entry), seen.insert(identity.key).inserted else { continue }
            records.append(MenuBarRecord(key: identity.key, bundleID: identity.bundleID, path: identity.path,
                                         isAllowed: isAllowed))
        }
        return records
    }

    /// `domain` with `isAllowed` of the apps in `changes` set, keeping everything else (and the
    /// list's own plist format), and how many entries changed.
    static func applying(_ changes: [String: Bool], to domain: [String: Any]) throws -> ([String: Any], changed: Int) {
        guard let data = domain[key] as? Data else { throw MenuBarListError(description: "no \(key)") }
        var (entries, format) = try entries(in: data)
        var changed = 0
        for index in entries.indices {
            guard var entry = entries[index] as? [String: Any], let current = entry["isAllowed"] as? Bool,
                  let identity = identity(of: entry), let target = changes[identity.key], target != current
            else { continue }
            entry["isAllowed"] = target
            entries[index] = entry
            changed += 1
        }
        var updated = domain
        updated[key] = try PropertyListSerialization.data(fromPropertyList: entries, format: format, options: 0)
        return (updated, changed)
    }

    private static func entries(in data: Data) throws -> (entries: [Any], format: PropertyListSerialization.PropertyListFormat) {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let list = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        guard let entries = list as? [Any] else { throw MenuBarListError(description: "\(key) isn't an array") }
        return (entries, format)
    }

    /// An entry's app: `location.bundle._0` is its bundle ID; other kinds of location (a path,
    /// say) are keyed by kind and value.
    private static func identity(of entry: [String: Any]) -> (key: String, bundleID: String?, path: String?)? {
        guard let location = entry["location"] as? [String: Any] else { return nil }
        if let bundle = location["bundle"] as? [String: Any], let id = bundle["_0"] as? String, !id.isEmpty {
            return (id, id, nil)
        }
        for (kind, value) in location.sorted(by: { $0.key < $1.key }) {
            let string = (value as? [String: Any])?["_0"] as? String ?? value as? String
            guard let string, !string.isEmpty else { continue }
            let path = string.hasPrefix("/") ? string : URL(string: string)?.path
            return ("loc:\(kind):\(string)", nil, path)
        }
        return nil
    }
}
