import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: panel controller lifecycle", .serialized)
struct SystemPanelControllerTests {
    let clipboard = SystemFakePlugin(id: "clipboard", viewTitle: "Clipboard History")
    let snippets = SystemFakePlugin(id: "snippets", viewTitle: "Snippets")
    let off = SystemFakePlugin(id: "off")

    private func rig(disabled: Set<String> = []) -> SystemPanelRig {
        SystemPanelRig(world: SystemWorld(plugins: [clipboard, snippets, off], disabled: disabled))
    }

    /// Types `query` into the launcher's search, as the user would.
    private func search(_ query: String, in rig: SystemPanelRig) {
        rig.controller.launcher.searchField.stringValue = query
        rig.model.userEdited(query)
    }

    /// Hides the panel and lets the fade finish.
    private func hideFully(_ rig: SystemPanelRig) {
        rig.controller.hide()
        rig.finishFades()
    }

    // MARK: Show, toggle, hide

    @Test("Showing positions, focuses the search and tells enabled plugins later")
    func showFocusesAndNotifies() throws {
        let rig = rig(disabled: ["off"])
        rig.controller.show()

        #expect(rig.panel.isVisible)
        #expect(rig.panel.simulatedShows == 1)
        let capsule = CapsuleGeometry(panel: rig.panel)
        let visible = SystemFakeDisplays.primary.visibleFrame
        #expect(capsule.midX == visible.midX)
        let editor = try #require(rig.controller.launcher.searchField.currentEditor())
        #expect(rig.panel.firstResponder === editor)

        #expect(clipboard.panelShows == 0, "plugins hear about the panel on a later pass")
        rig.runLater()
        #expect(clipboard.panelShows == 1)
        #expect(snippets.panelShows == 1)
        #expect(off.panelShows == 0)
        rig.panel.expectNeverReallyShown()
    }

    @Test("Toggle shows, then fades out and orders out once the fade ends")
    func toggleLifecycle() {
        let rig = rig()
        rig.controller.toggle()
        #expect(rig.panel.isVisible)

        rig.controller.toggle()
        #expect(rig.controller.isHiding)
        #expect(rig.panel.isVisible, "still on screen while fading")
        #expect(rig.pendingFades.count == 1)

        rig.controller.hide()
        #expect(rig.pendingFades.count == 1, "a second hide during the fade does nothing")

        rig.finishFades()
        #expect(!rig.panel.isVisible)
        #expect(!rig.controller.isHiding)
        #expect(rig.panel.orderOuts == 1)

        rig.controller.toggle()
        #expect(rig.panel.isVisible)
        #expect(rig.panel.simulatedShows == 2)
        rig.panel.expectNeverReallyShown()
    }

    @Test("Toggling during the fade-out shows the panel again")
    func toggleDuringFade() {
        let rig = rig()
        rig.controller.show()
        rig.controller.hide()
        #expect(rig.controller.isHiding)

        rig.controller.toggle()
        #expect(!rig.controller.isHiding)
        #expect(rig.panel.simulatedShows == 2)
    }

    @Test("Hiding a panel that isn't showing does nothing")
    func hideWhenHidden() {
        let rig = rig()
        rig.controller.hide()
        #expect(rig.pendingFades.isEmpty)
        #expect(!rig.controller.isHiding)
    }

    // MARK: Restoring the last search

    @Test("A reopen within the restore interval brings back the search; later it starts fresh")
    func restoreWithinInterval() {
        let rig = rig()
        rig.settings.restoreInterval = 60
        clipboard.rows = [ResultItem(id: "a", title: "abc", icon: .symbol("star"), actions: [])]

        rig.controller.show()
        search("abc", in: rig)
        hideFully(rig)

        rig.advance(by: 59)
        rig.controller.show()
        #expect(rig.model.query == "abc")
        #expect(rig.controller.launcher.searchField.stringValue == "abc")
        hideFully(rig)

        rig.advance(by: 60)
        rig.controller.show()
        #expect(rig.model.query == "")
        #expect(rig.controller.launcher.searchField.stringValue == "")
    }

    @Test("The restore window starts when the panel was dismissed, not when the fade ended")
    func restoreMeasuredFromDismissal() {
        let rig = rig()
        rig.settings.restoreInterval = 10
        rig.controller.show()
        search("abc", in: rig)
        rig.controller.hide()
        rig.advance(by: 11)
        rig.finishFades()

        rig.controller.show()
        #expect(rig.model.query == "")
    }

    @Test("A restore interval of zero never restores, and a view's hotkey always starts fresh")
    func restoreDisabledAndViews() {
        let rig = rig()
        rig.settings.restoreInterval = 0
        rig.controller.show()
        search("abc", in: rig)
        hideFully(rig)
        rig.controller.show()
        #expect(rig.model.query == "")

        rig.settings.restoreInterval = 60
        search("abc", in: rig)
        hideFully(rig)
        rig.controller.show(view: clipboard)
        #expect(rig.model.query == "")
        #expect(rig.model.openView === clipboard)
    }

    // MARK: Views

    @Test("A view's hotkey opens it, switches to it, or closes the panel when it's showing")
    func toggleView() {
        let rig = rig()
        rig.controller.toggleView(clipboard)
        #expect(rig.panel.isVisible)
        #expect(rig.model.openView === clipboard)

        rig.controller.toggleView(snippets)
        #expect(rig.model.openView === snippets)
        #expect(!rig.controller.isHiding)

        // In a subview of the plugin, its hotkey goes back to the view rather than closing.
        rig.model.open(snippets, subview: "new")
        rig.controller.toggleView(snippets)
        #expect(rig.model.openView === snippets)
        #expect(rig.model.openViewID == nil)
        #expect(!rig.controller.isHiding)

        rig.controller.toggleView(snippets)
        #expect(rig.controller.isHiding)
    }

    // MARK: Dismissal

    @Test("The panel hides when it resigns key, on Esc, on the model's dismiss and before Settings")
    func dismissalRoutes() {
        let rig = rig()
        var settingsOpened = 0
        rig.controller.onSettings = { settingsOpened += 1 }

        rig.controller.show()
        rig.controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: rig.panel))
        #expect(rig.controller.isHiding)
        rig.finishFades()

        rig.controller.show()
        rig.panel.onCancel()
        #expect(rig.controller.isHiding)
        rig.finishFades()

        rig.controller.show()
        rig.model.onDismiss()
        #expect(rig.controller.isHiding)
        rig.finishFades()

        rig.controller.show()
        rig.panel.onSettings()
        #expect(rig.controller.isHiding)
        #expect(settingsOpened == 1)
        rig.finishFades()
        rig.panel.expectNeverReallyShown()
    }

    // MARK: Prewarm

    @Test("Prewarm runs an invisible cycle without taking focus, then orders out")
    func prewarm() {
        let rig = rig()
        rig.controller.prewarm()
        #expect(rig.panel.isVisible)
        #expect(rig.panel.alphaValue == 0)
        #expect(!rig.panel.isKeyWindow)

        rig.runLater()
        #expect(!rig.panel.isVisible)
        #expect(rig.panel.alphaValue == 1)
        #expect(rig.model.query == "", "the prewarm's typing is cleared")
        rig.panel.expectNeverReallyShown()
    }

    @Test("Prewarm leaves a panel alone that's showing or became key meanwhile")
    func prewarmYields() {
        let rig = rig()
        rig.controller.show()
        rig.controller.prewarm()
        #expect(rig.panel.simulatedShows == 1)

        let other = self.rig()
        other.controller.prewarm()
        other.panel.simulatedKey = true
        other.runLater()
        #expect(other.panel.isVisible)
    }

    // MARK: Placement persistence

    @Test("A dragged placement is saved to local state and used by the next launch")
    func placementPersists() throws {
        let rig = rig()
        rig.controller.show()
        let panel = rig.panel
        panel.beginDrag()
        panel.drag(by: NSSize(width: -200, height: -100))
        panel.endDrag()
        let saved = try #require(rig.world.state.value(LauncherPlacement.self, forKey: "launcherPlacement"))
        #expect(saved == panel.placement)
        #expect(saved != .default)

        let relaunched = rig.makeController()
        #expect(relaunched.panel.placement == saved)
    }

    // MARK: Input sources

    @Test("A fixed input source is switched to on show and restored on hide when unchanged")
    func fixedInputSource() {
        let rig = rig()
        let kana = "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese"
        rig.settings.launcherInputSource = .fixed(kana)

        rig.controller.show()
        #expect(rig.inputSources.selectedThroughContext == [kana])
        rig.controller.hide()
        #expect(rig.inputSources.reselected == ["com.apple.keylayout.ABC"])
        #expect(rig.inputSources.currentID == "com.apple.keylayout.ABC")
        rig.finishFades()

        // One the user picked in the launcher stands.
        rig.controller.show()
        rig.inputSources.currentID = "com.apple.keylayout.German"
        rig.controller.hide()
        #expect(rig.inputSources.reselected == ["com.apple.keylayout.ABC"])
        #expect(rig.inputSources.currentID == "com.apple.keylayout.German")
    }

    @Test("Last used: the source the launcher closed with is saved and used next time")
    func lastUsedInputSource() {
        let rig = rig()
        rig.settings.launcherInputSource = .lastUsed

        rig.controller.show()
        #expect(rig.inputSources.selectedThroughContext.isEmpty, "nothing saved yet")
        rig.inputSources.currentID = "com.apple.keylayout.German"
        rig.controller.hide()
        #expect(rig.inputSources.reselected == ["com.apple.keylayout.ABC"], "the user's app gets its source back")
        #expect(rig.world.state.string("lastLauncherInputSource") == "com.apple.keylayout.German")
        rig.finishFades()

        rig.controller.show()
        #expect(rig.inputSources.selectedThroughContext == ["com.apple.keylayout.German"])
    }

    @Test("Unchanged never switches or restores the input source")
    func unchangedInputSource() {
        let rig = rig()
        rig.settings.launcherInputSource = .unchanged
        rig.controller.show()
        rig.inputSources.currentID = "com.apple.keylayout.German"
        rig.controller.hide()
        #expect(rig.inputSources.selectedThroughContext.isEmpty)
        #expect(rig.inputSources.reselected.isEmpty)
        #expect(rig.world.state.string("lastLauncherInputSource") == nil)
    }
}
