import AppKit
import Carbon.HIToolbox

/// Switches the keyboard input source to the one chosen for the launcher while it's open, and
/// back when it closes.
///
/// The launcher is a non-activating panel, so SwiftCast never becomes the frontmost app and
/// per-app switchers (such as Input Source Pro) never see it; this is the launcher's own rule.
@MainActor
final class InputSourceSwitcher {
    struct Option: Hashable {
        let id: String
        let title: String
    }

    /// The keyboard input source calls this makes; tests substitute their own.
    @MainActor
    struct System {
        /// The current keyboard source's ID, and a way to select that same source again.
        var current: () -> (id: String, reselect: () -> Void)?
        /// Switches to the source `id` through `context`.
        var select: (_ id: String, _ context: NSTextInputContext) -> Void

        static var live: System {
            System(
                current: {
                    guard let source = InputSourceSwitcher.currentSource(),
                          let id = InputSourceSwitcher.identifier(of: source) else { return nil }
                    return (id, { TISSelectInputSource(source) })
                },
                select: { id, context in context.selectedKeyboardInputSource = id }
            )
        }
    }

    private let system: System
    /// What `end` goes back to, and the source `begin` switched to, if it did.
    private var session: (reselectPrevious: () -> Void, previousID: String, switchedTo: String?)?

    init(system: System = .live) {
        self.system = system
    }

    /// The enabled keyboard input sources the user can pick, by name.
    static func options() -> [Option] {
        enabledKeyboardSources().compactMap { source in
            guard let id = identifier(of: source),
                  let title: String = property(kTISPropertyLocalizedName, of: source) else { return nil }
            return Option(id: id, title: title)
        }
    }

    /// Records the current source for `end`, then switches to `preferredID` (when given and not
    /// already current) through `context`, the search field's own input context: a panel that
    /// doesn't activate its app can't change the source any other way.
    func begin(preferredID: String?, in context: NSTextInputContext?) {
        guard session == nil, let current = system.current() else { return }
        var switchedTo: String?
        if let preferredID, preferredID != current.id, let context {
            system.select(preferredID, context)
            switchedTo = preferredID
        }
        session = (current.reselect, current.id, switchedTo)
    }

    /// Ends the session and returns the source the launcher closed with.
    ///
    /// With `restoringUnlessChanged`, goes back to the source from before `begin` only if it's
    /// still the one `begin` switched to: a source the user picked since stands. Without it,
    /// always goes back: whatever was picked in the launcher stays the launcher's.
    @discardableResult
    func end(restoringUnlessChanged: Bool) -> String? {
        guard let session else { return nil }
        self.session = nil
        guard let currentID = system.current()?.id else { return nil }
        let restore = restoringUnlessChanged
            ? session.switchedTo == currentID
            : currentID != session.previousID
        if restore { session.reselectPrevious() }
        return currentID
    }

    private static func currentSource() -> TISInputSource? {
        TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    }

    private static func identifier(of source: TISInputSource) -> String? {
        property(kTISPropertyInputSourceID, of: source)
    }

    private static func enabledKeyboardSources() -> [TISInputSource] {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.filter { source in
            property(kTISPropertyInputSourceCategory, of: source) == kTISCategoryKeyboardInputSource as String
                && property(kTISPropertyInputSourceIsSelectCapable, of: source) == true
        }
    }

    /// TIS hands back untyped pointers; a value of another type reads as absent.
    private static func property<Value>(_ key: CFString, of source: TISInputSource) -> Value? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Value
    }
}
