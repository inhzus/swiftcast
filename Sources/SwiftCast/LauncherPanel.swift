import AppKit

/// Borderless floating panel that hosts the launcher UI.
///
/// It's one fixed size and fully transparent: the search capsule and results card inside it
/// change shape with Core Animation instead. Resizing a window costs one to two frames on
/// screen; clicks on the transparent parts fall through to whatever is below.
///
/// Not `final` only so tests can subclass it with a panel that never goes on screen.
class LauncherPanel: NSPanel {
    var onCancel: () -> Void = {}
    var onSettings: () -> Void = {}

    init(content: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: LauncherViewController.windowSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        // The surfaces draw their own shadows; a window shadow would outline the empty area.
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // The content animates itself in; the window should just appear.
        animationBehavior = .none
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Where keys go: clicking the preview to select its text makes it first responder, and
    /// the next key other than ⌘C or ⌘A goes back to the search field, so typing searches,
    /// ↑/↓ move the selection and Esc goes back as usual.
    weak var searchField: NSTextField?
    weak var previewTextView: NSView?

    override func sendEvent(_ event: NSEvent) {
        returnFocusFromPreview(for: event)
        super.sendEvent(event)
    }

    /// Before handling `event`, moves focus from the preview back to the search field unless
    /// the preview should get it.
    private func returnFocusFromPreview(for event: NSEvent) {
        guard event.type == .keyDown, isKeyWindow, let previewTextView, firstResponder === previewTextView,
              let searchField, !Self.isPreviewCommand(event) else { return }
        makeFirstResponder(searchField)
        // Taking focus selects all; put the caret at the end so the key adds to the query.
        searchField.currentEditor()?.selectedRange = NSRange(
            location: (searchField.stringValue as NSString).length, length: 0)
    }

    /// ⌘C and ⌘A, which act on the preview's own text.
    private static func isPreviewCommand(_ event: NSEvent) -> Bool {
        commandFlags(of: event) == .command
            && ["c", "a"].contains(event.charactersIgnoringModifiers?.lowercased())
    }

    /// The modifier keys held for `event`, without Caps Lock, which shouldn't stop ⌘C.
    private static func commandFlags(of event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
    }

    /// The launcher's form, while one is open; set by `LauncherViewController`.
    weak var formView: FormView?

    /// Esc that no field handled: it reaches here when nothing has the keys, e.g. after a
    /// click took focus out of a form's fields. An open form goes back rather than hiding the
    /// panel. (While an input method is composing, it consumes Esc before this.)
    override func cancelOperation(_ sender: Any?) {
        if let formView, !formView.isHidden, formView.window === self {
            formView.cancel()
            return
        }
        onCancel()
    }

    /// Edit commands for the search field, ⌘, and ⌘Q. These normally come from the main menu,
    /// which an accessory app's non-activating panel never gets to use.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘ keys come here before `sendEvent`, and the preview would take ⌘V and ⌘X itself.
        returnFocusFromPreview(for: event)
        if event.type == .keyDown, Self.commandFlags(of: event) == .command {
            if event.charactersIgnoringModifiers == "," {
                onSettings()
                return true
            }
            let action: Selector? = switch event.charactersIgnoringModifiers {
            case "a": #selector(NSText.selectAll(_:))
            case "c": #selector(NSText.copy(_:))
            case "v": #selector(NSText.paste(_:))
            case "x": #selector(NSText.cut(_:))
            case "q": #selector(NSApplication.terminate(_:))
            default: nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - Placement

    /// Where the panel opens; `onPlacementChange` reports a new one after a drag.
    var placement = LauncherPlacement.default
    var onPlacementChange: (LauncherPlacement) -> Void = { _ in }

    /// A screen as placement sees it.
    struct Display: Equatable {
        var frame: NSRect
        var visibleFrame: NSRect

        init(frame: NSRect, visibleFrame: NSRect) {
            self.frame = frame
            self.visibleFrame = visibleFrame
        }

        @MainActor
        init(_ screen: NSScreen) {
            self.init(frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }

    /// The screens and pointer placement measures against; tests substitute their own.
    @MainActor
    struct Displays {
        var all: () -> [Display]
        /// Used when no screen holds the point placement looks for.
        var main: () -> Display?
        var mouseLocation: () -> NSPoint

        static var live: Displays {
            Displays(
                all: { NSScreen.screens.map { Display($0) } },
                main: { NSScreen.main.map { Display($0) } },
                mouseLocation: { NSEvent.mouseLocation }
            )
        }
    }

    var displays = Displays.live
    /// Felt when a drag snaps to the default placement.
    var snapFeedback: () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// How close, in points, a drag has to come to the default center or height to snap to it.
    static let snapDistance: CGFloat = 12
    /// The origin when the current drag started; nil when not dragging.
    private var dragStart: NSPoint?
    private var snapped = (x: false, y: false)

    /// Places the panel at `placement` on the screen under the mouse.
    func positionOnActiveScreen() {
        let mouse = displays.mouseLocation()
        guard let screen = displays.all().first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? displays.main() else { return }
        setFrameOrigin(origin(for: placement, in: screen.visibleFrame))
    }

    func beginDrag() {
        dragStart = frame.origin
        snapped = (false, false)
    }

    /// Moves the panel `offset` from where the drag started, snapping each axis to the
    /// default placement when it comes within `snapDistance`.
    func drag(by offset: NSSize) {
        guard let dragStart else { return }
        var origin = NSPoint(x: dragStart.x + offset.width, y: dragStart.y + offset.height)
        guard let visible = capsuleScreen(for: origin)?.visibleFrame else { return }
        let target = self.origin(for: .default, in: visible)
        let snapX = abs(origin.x - target.x) <= Self.snapDistance
        let snapY = abs(origin.y - target.y) <= Self.snapDistance
        if snapX { origin.x = target.x }
        if snapY { origin.y = target.y }
        if (snapX && !snapped.x) || (snapY && !snapped.y) {
            snapFeedback()
        }
        snapped = (snapX, snapY)
        setFrameOrigin(clamped(origin, in: visible))
    }

    /// Saves where a drag left the panel. A snapped axis is saved as the default exactly, so
    /// it stays centered on screens of any size.
    func endDrag() {
        defer { dragStart = nil }
        guard let dragStart, frame.origin != dragStart,
              let visible = capsuleScreen(for: frame.origin)?.visibleFrame else { return }
        let capsuleTop = frame.maxY - LauncherViewController.margin
        placement = LauncherPlacement(
            centerX: snapped.x ? LauncherPlacement.default.centerX : (frame.midX - visible.minX) / visible.width,
            topFromTop: snapped.y ? LauncherPlacement.default.topFromTop : (visible.maxY - capsuleTop) / visible.height
        )
        onPlacementChange(placement)
    }

    /// Moves the panel back to the default placement.
    func resetPlacement() {
        placement = .default
        onPlacementChange(placement)
        if let visible = capsuleScreen(for: frame.origin)?.visibleFrame {
            setFrameOrigin(origin(for: placement, in: visible))
        }
    }

    /// The screen the search capsule is on with the panel at `origin`. That's the one the
    /// placement is measured against: the transparent margins can reach onto another screen,
    /// which `screen` (the one with most of the window) may then be.
    private func capsuleScreen(for origin: NSPoint) -> Display? {
        let capsuleCenter = NSPoint(
            x: origin.x + frame.width / 2,
            y: origin.y + frame.height - LauncherViewController.margin - LauncherViewController.capsuleHeight / 2
        )
        return displays.all().first { NSPointInRect(capsuleCenter, $0.frame) }
            ?? screen.map { Display($0) } ?? displays.main()
    }

    /// The origin that puts the capsule at `placement` within `visible`.
    private func origin(for placement: LauncherPlacement, in visible: NSRect) -> NSPoint {
        let capsuleMidX = visible.minX + visible.width * placement.centerX
        let capsuleTop = visible.maxY - visible.height * placement.topFromTop
        return clamped(
            NSPoint(x: capsuleMidX - frame.width / 2, y: capsuleTop + LauncherViewController.margin - frame.height),
            in: visible
        )
    }

    /// Keeps the capsule inside `visible`; the transparent margins may go past it.
    private func clamped(_ origin: NSPoint, in visible: NSRect) -> NSPoint {
        let margin = LauncherViewController.margin
        let capsuleHeight = LauncherViewController.capsuleHeight
        return NSPoint(
            x: min(max(origin.x, visible.minX - margin), visible.maxX + margin - frame.width),
            y: min(
                max(origin.y, visible.minY + capsuleHeight + margin - frame.height),
                visible.maxY + margin - frame.height
            )
        )
    }
}

/// Where the launcher's search capsule sits, as fractions of the screen's visible frame: its
/// center from the left, and its top from the top. Fractions carry over to any screen.
struct LauncherPlacement: Codable, Equatable {
    var centerX: Double
    var topFromTop: Double

    static let `default` = LauncherPlacement(centerX: 0.5, topFromTop: 0.2)
}

/// The search capsule's background: dragging it moves the panel, double-clicking it puts the
/// panel back in its default place. The search field and clear button keep their own clicks.
final class DragHandleView: NSView {
    override func mouseDown(with event: NSEvent) {
        guard let panel = window as? LauncherPanel else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            panel.resetPlacement()
            return
        }
        let start = NSEvent.mouseLocation
        panel.beginDrag()
        panel.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { event, stop in
            guard let event else { return }
            MainActor.assumeIsolated {
                if event.type == .leftMouseUp {
                    panel.endDrag()
                    stop.pointee = true
                    return
                }
                let mouse = NSEvent.mouseLocation
                panel.drag(by: NSSize(width: mouse.x - start.x, height: mouse.y - start.y))
            }
        }
    }
}
