import AppKit
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: launcher panel placement and focus", .serialized)
struct SystemLauncherPanelTests {
    let displays = SystemFakeDisplays()

    private func panel() -> SystemOffscreenPanel {
        makeOffscreenPanel(displays: displays)
    }

    /// The capsule sits where `placement` says on `display`.
    private func expectCapsule(of panel: LauncherPanel, at placement: LauncherPlacement,
                               on display: LauncherPanel.Display,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        let visible = display.visibleFrame
        let capsule = CapsuleGeometry(panel: panel)
        #expect(isClose(capsule.midX, visible.minX + visible.width * placement.centerX, tolerance: 0.5),
                sourceLocation: sourceLocation)
        #expect(isClose(capsule.top, visible.maxY - visible.height * placement.topFromTop, tolerance: 0.5),
                sourceLocation: sourceLocation)
    }

    // MARK: Placement

    @Test("Opens at the default placement on the screen under the mouse")
    func defaultPlacementOnMouseScreen() {
        displays.all = [SystemFakeDisplays.primary, SystemFakeDisplays.secondary]
        let panel = panel()

        displays.mouse = NSPoint(x: 300, y: 300)
        panel.positionOnActiveScreen()
        expectCapsule(of: panel, at: .default, on: SystemFakeDisplays.primary)

        displays.mouse = NSPoint(x: 2000, y: 1200)
        panel.positionOnActiveScreen()
        expectCapsule(of: panel, at: .default, on: SystemFakeDisplays.secondary)
        panel.expectNeverReallyShown()
    }

    @Test("A saved placement carries over to a screen of another size as fractions")
    func placementFractionsAcrossScreens() {
        displays.all = [SystemFakeDisplays.primary, SystemFakeDisplays.secondary]
        let panel = panel()
        let placement = LauncherPlacement(centerX: 0.3, topFromTop: 0.4)
        panel.placement = placement

        displays.mouse = NSPoint(x: 10, y: 10)
        panel.positionOnActiveScreen()
        expectCapsule(of: panel, at: placement, on: SystemFakeDisplays.primary)

        displays.mouse = NSPoint(x: 3000, y: 100)
        panel.positionOnActiveScreen()
        expectCapsule(of: panel, at: placement, on: SystemFakeDisplays.secondary)
    }

    @Test("Falls back to the main screen when the mouse is on none")
    func mouseOffEveryScreen() {
        let panel = panel()
        displays.mouse = NSPoint(x: -5000, y: -5000)
        panel.positionOnActiveScreen()
        expectCapsule(of: panel, at: .default, on: SystemFakeDisplays.primary)
    }

    @Test("A placement past the edges keeps the capsule inside the visible frame")
    func placementClampedToVisibleFrame() {
        let panel = panel()
        let visible = SystemFakeDisplays.primary.visibleFrame

        panel.placement = LauncherPlacement(centerX: 0, topFromTop: 0)
        panel.positionOnActiveScreen()
        var capsule = CapsuleGeometry(panel: panel)
        #expect(capsule.left == visible.minX)
        #expect(capsule.top == visible.maxY)

        panel.placement = LauncherPlacement(centerX: 1, topFromTop: 1)
        panel.positionOnActiveScreen()
        capsule = CapsuleGeometry(panel: panel)
        #expect(capsule.right == visible.maxX)
        #expect(capsule.bottom == visible.minY)
    }

    // MARK: Dragging

    @Test("Dragging near the default snaps each axis, with feedback only on snapping")
    func dragSnapsPerAxis() {
        let panel = panel()
        var snaps = 0
        panel.snapFeedback = { snaps += 1 }
        panel.positionOnActiveScreen()
        let start = panel.frame.origin
        let within = LauncherPanel.snapDistance

        panel.beginDrag()
        panel.drag(by: NSSize(width: within - 4, height: -(within - 7)))
        #expect(panel.frame.origin == start)
        #expect(snaps == 1)

        panel.drag(by: NSSize(width: 40, height: 2))
        #expect(panel.frame.origin == NSPoint(x: start.x + 40, y: start.y))
        #expect(snaps == 1, "staying snapped on y gives no new feedback")

        panel.drag(by: NSSize(width: -10, height: 30))
        #expect(panel.frame.origin == NSPoint(x: start.x, y: start.y + 30))
        #expect(snaps == 2, "snapping x again gives feedback")

        panel.drag(by: NSSize(width: within + 1, height: within + 1))
        #expect(panel.frame.origin == NSPoint(x: start.x + within + 1, y: start.y + within + 1))
        #expect(snaps == 2)
        panel.endDrag()
        panel.expectNeverReallyShown()
    }

    @Test("Ending a drag saves the placement; a snapped axis saves the default exactly")
    func endDragPersistsPlacement() throws {
        let panel = panel()
        var saved: [LauncherPlacement] = []
        panel.onPlacementChange = { saved.append($0) }
        panel.positionOnActiveScreen()
        let visible = SystemFakeDisplays.primary.visibleFrame

        panel.beginDrag()
        panel.drag(by: NSSize(width: 3, height: -90))
        panel.endDrag()

        let placement = try #require(saved.last)
        #expect(saved.count == 1)
        #expect(placement.centerX == LauncherPlacement.default.centerX)
        #expect(isClose(placement.topFromTop, 0.2 + 90 / visible.height))
        #expect(panel.placement == placement)

        // Repositioning from the saved placement puts the panel back where the drag left it.
        let origin = panel.frame.origin
        panel.setFrameOrigin(.zero)
        panel.positionOnActiveScreen()
        #expect(isClose(panel.frame.origin.x, origin.x, tolerance: 0.001))
        #expect(isClose(panel.frame.origin.y, origin.y, tolerance: 0.001))
    }

    @Test("A drag that ends where it started saves nothing")
    func dragWithoutMovementSavesNothing() {
        let panel = panel()
        var saved = 0
        panel.onPlacementChange = { _ in saved += 1 }
        panel.positionOnActiveScreen()

        panel.beginDrag()
        panel.drag(by: NSSize(width: 50, height: 0))
        panel.drag(by: .zero)
        panel.endDrag()
        #expect(saved == 0)

        // Without `beginDrag`, drags and ends do nothing.
        let origin = panel.frame.origin
        panel.drag(by: NSSize(width: 200, height: 200))
        panel.endDrag()
        #expect(panel.frame.origin == origin)
        #expect(saved == 0)
    }

    @Test("Dragging far off keeps the capsule on the visible frame")
    func dragClampedToBounds() {
        let panel = panel()
        panel.positionOnActiveScreen()
        let visible = SystemFakeDisplays.primary.visibleFrame

        panel.beginDrag()
        panel.drag(by: NSSize(width: -10_000, height: -10_000))
        var capsule = CapsuleGeometry(panel: panel)
        #expect(capsule.left == visible.minX)
        #expect(capsule.bottom == visible.minY)

        panel.drag(by: NSSize(width: 10_000, height: 10_000))
        capsule = CapsuleGeometry(panel: panel)
        #expect(capsule.right == visible.maxX)
        #expect(capsule.top == visible.maxY)
        panel.endDrag()
        #expect(isClose(panel.placement.topFromTop, 0))
    }

    @Test("Snapping measures against the screen the capsule is dragged onto")
    func dragSnapsOnOtherScreen() {
        displays.all = [SystemFakeDisplays.primary, SystemFakeDisplays.secondary]
        let panel = panel()
        var snaps = 0
        panel.snapFeedback = { snaps += 1 }
        displays.mouse = NSPoint(x: 100, y: 100)
        panel.positionOnActiveScreen()
        let startCapsule = CapsuleGeometry(panel: panel)
        let target = SystemFakeDisplays.secondary.visibleFrame
        let targetMidX = target.midX
        let targetTop = target.maxY - target.height * LauncherPlacement.default.topFromTop

        panel.beginDrag()
        panel.drag(by: NSSize(width: targetMidX - startCapsule.midX + 5, height: targetTop - startCapsule.top - 6))
        let capsule = CapsuleGeometry(panel: panel)
        #expect(capsule.midX == targetMidX)
        #expect(isClose(capsule.top, targetTop, tolerance: 0.001))
        #expect(snaps == 1)
    }

    @Test("Resetting, and double-clicking the drag handle, put the panel back at the default")
    func resetPlacement() throws {
        let panel = panel()
        var saved: [LauncherPlacement] = []
        panel.onPlacementChange = { saved.append($0) }
        panel.placement = LauncherPlacement(centerX: 0.1, topFromTop: 0.7)
        panel.positionOnActiveScreen()

        panel.resetPlacement()
        #expect(panel.placement == .default)
        #expect(saved == [.default])
        expectCapsule(of: panel, at: .default, on: SystemFakeDisplays.primary)

        panel.placement = LauncherPlacement(centerX: 0.9, topFromTop: 0.5)
        panel.positionOnActiveScreen()
        let handle = DragHandleView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        panel.contentView?.addSubview(handle)
        let doubleClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 0, clickCount: 2, pressure: 1))
        handle.mouseDown(with: doubleClick)
        #expect(panel.placement == .default)
        #expect(saved == [.default, .default])
        expectCapsule(of: panel, at: .default, on: SystemFakeDisplays.primary)
        panel.expectNeverReallyShown()
    }

    // MARK: Focus routing

    /// A panel with a search field and a selectable preview, the preview focused.
    private func focusRig() throws -> (SystemOffscreenPanel, NSTextField, NSTextView) {
        let content = NSView(frame: NSRect(origin: .zero, size: LauncherViewController.windowSize))
        let field = NSTextField(frame: NSRect(x: 40, y: 500, width: 400, height: 24))
        field.stringValue = "abc"
        let preview = NSTextView(frame: NSRect(x: 40, y: 100, width: 400, height: 200))
        preview.isEditable = false
        preview.isSelectable = true
        preview.string = "preview text"
        content.addSubview(field)
        content.addSubview(preview)
        let panel = makeOffscreenPanel(hosting: content, displays: displays)
        panel.searchField = field
        panel.previewTextView = preview
        #expect(panel.makeFirstResponder(preview))
        #expect(panel.firstResponder === preview)
        return (panel, field, preview)
    }

    @Test("A typed key while the preview has focus goes back to the end of the search")
    func keyReturnsFocusToSearch() throws {
        let (panel, field, _) = try focusRig()
        panel.simulatedKey = true

        panel.sendEvent(keyDownEvent("x", keyCode: 7, window: panel))
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(panel.firstResponder === editor)
        #expect(editor.string == "abcx")
        #expect(editor.selectedRange() == NSRange(location: 4, length: 0))
        panel.expectNeverReallyShown()
    }

    @Test("⌘A stays with the preview; ⌘, opens Settings from the search")
    func previewCommandsKeepFocus() throws {
        let (panel, field, preview) = try focusRig()
        panel.simulatedKey = true
        var settings = 0
        panel.onSettings = { settings += 1 }

        _ = panel.performKeyEquivalent(with: keyDownEvent("a", keyCode: 0, modifiers: .command, window: panel))
        #expect(panel.firstResponder === preview)

        // Caps Lock doesn't stop ⌘A from counting as the preview's.
        _ = panel.performKeyEquivalent(with: keyDownEvent("a", keyCode: 0, modifiers: [.command, .capsLock], window: panel))
        #expect(panel.firstResponder === preview)

        #expect(panel.performKeyEquivalent(with: keyDownEvent(",", keyCode: 43, modifiers: .command, window: panel)))
        #expect(settings == 1)
        #expect(panel.firstResponder === field.currentEditor())
    }

    @Test("Focus stays put while the panel isn't key")
    func noRoutingWhenNotKey() throws {
        let (panel, _, preview) = try focusRig()
        var settings = 0
        panel.onSettings = { settings += 1 }

        #expect(panel.performKeyEquivalent(with: keyDownEvent(",", keyCode: 43, modifiers: .command, window: panel)))
        #expect(settings == 1)
        #expect(panel.firstResponder === preview)
    }

    @Test("Esc hides the panel, or goes back from a visible form")
    func escapeRouting() {
        let panel = panel()
        var cancels = 0
        panel.onCancel = { cancels += 1 }

        panel.cancelOperation(nil)
        #expect(cancels == 1)

        let form = FormView()
        var formCancels = 0
        form.onCancel = { formCancels += 1 }
        form.show([FormField(id: "a", label: "A")])
        panel.contentView?.addSubview(form)
        panel.formView = form
        panel.cancelOperation(nil)
        #expect(formCancels == 1)
        #expect(cancels == 1)

        form.isHidden = true
        panel.cancelOperation(nil)
        #expect(formCancels == 1)
        #expect(cancels == 2)
        panel.expectNeverReallyShown()
    }
}
