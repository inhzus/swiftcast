import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: input source switching", .serialized)
struct SystemInputSourceTests {
    private static let abc = "com.apple.keylayout.ABC"
    private static let german = "com.apple.keylayout.German"
    private static let kana = "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese"

    /// A detached input context; `SystemFakeInputSources` never calls into TIS on it.
    private func makeContext() -> (NSTextView, NSTextInputContext) {
        _ = NSApplication.shared
        let view = NSTextView()
        return (view, NSTextInputContext(client: view))
    }

    @Test("Already on the preferred source skips switching, and only restores when last-used saw a change")
    func alreadyOnPreferredSource() {
        let (view, context) = makeContext()
        _ = view
        let sources = SystemFakeInputSources()
        let switcher = InputSourceSwitcher(system: sources.system)

        sources.currentID = Self.kana
        switcher.begin(preferredID: Self.kana, in: context)
        #expect(sources.selectedThroughContext.isEmpty)
        #expect(switcher.end(restoringUnlessChanged: true) == Self.kana)
        #expect(sources.reselected.isEmpty)

        // In last-used mode, changing the source while open still restores the app's source on end.
        switcher.begin(preferredID: Self.kana, in: context)
        sources.currentID = Self.german
        #expect(switcher.end(restoringUnlessChanged: false) == Self.german)
        #expect(sources.reselected == [Self.kana])
        #expect(sources.currentID == Self.kana)
    }

    @Test("Without an input context, begin records the session without switching")
    func nilContextSkipsSwitchButRecordsSession() {
        let sources = SystemFakeInputSources()
        let switcher = InputSourceSwitcher(system: sources.system)

        sources.currentID = Self.abc
        switcher.begin(preferredID: Self.kana, in: nil)
        #expect(sources.selectedThroughContext.isEmpty)
        #expect(sources.currentID == Self.abc)
        #expect(switcher.end(restoringUnlessChanged: true) == Self.abc)
        #expect(sources.reselected.isEmpty)

        // If the user switches sources manually in last-used mode, end still restores the original.
        switcher.begin(preferredID: Self.kana, in: nil)
        sources.currentID = Self.german
        #expect(switcher.end(restoringUnlessChanged: false) == Self.german)
        #expect(sources.reselected == [Self.abc])
        #expect(sources.currentID == Self.abc)
    }

    @Test("Nested begin is ignored and ending without an active session returns nil")
    func duplicateBeginAndEndAreNoOps() {
        let (view, context) = makeContext()
        _ = view
        let sources = SystemFakeInputSources()
        let switcher = InputSourceSwitcher(system: sources.system)

        #expect(switcher.end(restoringUnlessChanged: true) == nil)
        #expect(switcher.end(restoringUnlessChanged: false) == nil)

        sources.currentID = Self.abc
        switcher.begin(preferredID: Self.kana, in: context)
        switcher.begin(preferredID: Self.german, in: context)
        #expect(sources.selectedThroughContext == [Self.kana])
        #expect(sources.currentID == Self.kana)

        #expect(switcher.end(restoringUnlessChanged: true) == Self.kana)
        #expect(sources.reselected == [Self.abc])
        #expect(switcher.end(restoringUnlessChanged: true) == nil)
        #expect(sources.reselected == [Self.abc])
    }

    @Test("A missing current source on begin or end fails safely and does not leak a session")
    func missingCurrentSource() {
        let (view, context) = makeContext()
        _ = view
        let sources = SystemFakeInputSources()
        let switcher = InputSourceSwitcher(system: sources.system)

        sources.currentID = nil
        switcher.begin(preferredID: Self.kana, in: context)
        #expect(sources.selectedThroughContext.isEmpty)
        #expect(switcher.end(restoringUnlessChanged: false) == nil)

        // Losing the current source before end clears the session without reselecting.
        sources.currentID = Self.abc
        switcher.begin(preferredID: Self.kana, in: context)
        sources.currentID = nil
        #expect(switcher.end(restoringUnlessChanged: true) == nil)
        #expect(sources.reselected.isEmpty)

        // A later session starts cleanly.
        sources.currentID = Self.german
        switcher.begin(preferredID: Self.kana, in: context)
        #expect(sources.selectedThroughContext == [Self.kana, Self.kana])
        #expect(switcher.end(restoringUnlessChanged: true) == Self.kana)
        #expect(sources.reselected == [Self.german])
    }

    @Test("Last-used mode does not reselect when the user switched back to the original source")
    func lastUsedSkipsRedundantReselect() {
        let (view, context) = makeContext()
        _ = view
        let sources = SystemFakeInputSources()
        let switcher = InputSourceSwitcher(system: sources.system)

        sources.currentID = Self.abc
        switcher.begin(preferredID: Self.kana, in: context)
        sources.currentID = Self.abc
        #expect(switcher.end(restoringUnlessChanged: false) == Self.abc)
        #expect(sources.reselected.isEmpty)
    }

    @Test("PanelController updates last-used back to the app's source, restores after switching to unchanged, and ignores prewarm")
    func panelControllerEdgeCases() {
        let rig = SystemPanelRig(world: SystemWorld(plugins: []))

        // Prewarm never touches the input source.
        rig.settings.launcherInputSource = .fixed(Self.kana)
        rig.controller.prewarm()
        rig.runLater()
        #expect(rig.inputSources.selectedThroughContext.isEmpty)
        #expect(rig.inputSources.reselected.isEmpty)

        // Last-used overwrites the saved ID even when the user switches back to the app's own source.
        rig.settings.launcherInputSource = .lastUsed
        rig.world.state.set(Self.german, forKey: "lastLauncherInputSource")
        rig.controller.show()
        #expect(rig.inputSources.selectedThroughContext == [Self.german])
        rig.inputSources.currentID = Self.abc
        rig.controller.hide()
        #expect(rig.world.state.string("lastLauncherInputSource") == Self.abc)
        #expect(rig.inputSources.reselected.isEmpty)
        rig.finishFades()

        // Next show is already on ABC so it skips selecting.
        rig.controller.show()
        #expect(rig.inputSources.selectedThroughContext == [Self.german])
        rig.controller.hide()
        rig.finishFades()

        // Switching the setting to unchanged while the panel is open still ends the active session cleanly.
        rig.settings.launcherInputSource = .fixed(Self.kana)
        rig.controller.show()
        #expect(rig.inputSources.selectedThroughContext == [Self.german, Self.kana])
        rig.settings.launcherInputSource = .unchanged
        rig.controller.hide()
        #expect(rig.inputSources.reselected == [Self.abc])
        #expect(rig.inputSources.currentID == Self.abc)
        rig.finishFades()

        // Reopening during a fade-out begins a fresh input source session.
        rig.settings.launcherInputSource = .fixed(Self.kana)
        rig.controller.show()
        rig.controller.hide()
        #expect(rig.inputSources.currentID == Self.abc)
        rig.controller.toggle()
        #expect(rig.inputSources.selectedThroughContext == [Self.german, Self.kana, Self.kana, Self.kana])
        rig.panel.expectNeverReallyShown()
    }
}
