import AppKit
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

/// A form subview in the launcher: focus, validation, saving and cancelling, through the real
/// controller, model and `FormView`. See `LauncherFixture`.
@MainActor
@Suite("Launcher forms", .serialized)
struct LauncherFormTests {
    @Test("Opening a form puts its title in the capsule and the caret in the first field")
    func opening() {
        let f = LauncherFixture()
        f.model.open(f.clips, subview: "new")
        f.host.settle()

        #expect(f.controller.cardState == .form)
        #expect(f.searchField.isHidden)
        #expect(!f.controller.formTitleLabel.isHidden)
        #expect(f.controller.formTitleLabel.stringValue == "New Clip")
        #expect(f.controller.capsuleIcon.image === LauncherViewController.formIcon)
        #expect(f.controller.clearButton.isHidden)
        #expect(!f.controller.formView.isHidden)
        #expect(f.controller.scrollView.isHidden)
        #expect(f.formInputs.count == 2)
        #expect(f.focusedFormIndex == 0)
        #expect(f.controller.cardHeight
            == f.controller.formView.preferredHeight + LauncherViewController.formFooterHeight)
        f.host.expectNeverPresented()
    }

    @Test("⇥ and ⇧⇥ move between fields, wrapping")
    func tabbing() {
        let f = LauncherFixture()
        f.model.open(f.clips, subview: "new")
        f.host.settle()

        f.press(.tab)
        #expect(f.focusedFormIndex == 1)
        f.press(.tab)  // the multi-line field takes ⇥ for focus too
        #expect(f.focusedFormIndex == 0)
        f.press(Key(characters: "\u{19}", keyCode: 48), modifiers: .shift)  // ⇧⇥ types a backtab
        #expect(f.focusedFormIndex == 1)
        f.host.expectNeverPresented()
    }

    @Test("Save checks required fields in order, focusing the first missing one, and grows the card")
    func validation() {
        let f = LauncherFixture()
        f.model.open(f.clips, subview: "new")
        f.host.settle()
        let baseHeight = f.controller.cardHeight
        f.press(.tab)  // start away from the field that will be missing

        f.controller.formSaveButton.performClick(nil)
        f.host.settle()
        #expect(f.formErrors == ["Name is required"])
        #expect(f.focusedFormIndex == 0)
        #expect(f.controller.cardHeight > baseHeight)
        #expect(f.clips.log.isEmpty)

        f.type("Greeting")  // editing the field clears its error
        #expect(f.formErrors.isEmpty)
        #expect(f.controller.cardHeight == baseHeight)

        // ⌘↩ from any field submits too.
        let commandReturn = LauncherFixture.keyDown(.returnKey, modifiers: .command)!
        #expect(f.controller.formView.performKeyEquivalent(with: commandReturn))
        f.host.settle()
        #expect(f.formErrors == ["Body is required"])
        #expect(f.focusedFormIndex == 1)
        #expect(f.model.formFields != nil)
        f.host.expectNeverPresented()
    }

    @Test("Saving hands the values to the plugin and returns to its view with a notice")
    func save() {
        let f = LauncherFixture()
        f.model.open(f.clips, subview: "new")
        f.host.settle()
        f.type("Greeting")
        f.press(.returnKey)  // consumed in a one-line field: no submit, no move
        #expect(f.focusedFormIndex == 0)
        #expect(f.clips.log.isEmpty)
        f.press(.tab)
        f.type("Hi")
        f.press(.returnKey)  // a new line in the multi-line field
        f.type("there")

        f.controller.formSaveButton.performClick(nil)
        f.host.settle()
        #expect(f.clips.log == ["submit new body=Hi\nthere,name=Greeting"])
        #expect(f.model.openView === f.clips)
        #expect(f.model.openViewID == nil)
        #expect(f.controller.cardState == .view(preview: true))
        #expect(f.notice == "Saved")
        #expect(f.controller.noticeLabel.textColor == .secondaryLabelColor)
        #expect(f.controller.formView.isHidden)
        #expect(!f.searchField.isHidden)
        #expect(f.controller.formTitleLabel.isHidden)
        #expect(f.controller.capsuleIcon.image === LauncherViewController.searchIcon)
        #expect(f.searchFieldIsFocused)
        #expect(f.dismissCount == 0)

        f.press(.downArrow)  // the notice lasts until the selection moves
        #expect(f.notice == nil)
        f.host.expectNeverPresented()
    }

    @Test("A plugin's rejection keeps the form open with its message")
    func pluginRejects() {
        let f = LauncherFixture()
        f.clips.formOutcome = .invalid(fieldID: nil, message: "Couldn’t save the clip")
        f.model.open(f.clips, subview: "new")
        f.type("Greeting")
        f.press(.tab)
        f.type("Hi")

        f.controller.formSaveButton.performClick(nil)
        f.host.settle()
        #expect(f.clips.log.count == 1)
        #expect(f.formErrors == ["Couldn’t save the clip"])
        #expect(f.controller.cardState == .form)
        #expect(f.controller.formView.values == ["name": "Greeting", "body": "Hi"])
        f.host.expectNeverPresented()
    }

    @Test("Esc cancels to where the form was opened from, dropping the draft")
    func cancel() {
        let f = LauncherFixture()
        f.model.open(f.clips, subview: "new")
        f.type("Draft")
        f.press(.escape)
        #expect(f.model.openView == nil)
        #expect(f.controller.cardState == .hidden)
        #expect(!f.searchField.isHidden)
        #expect(f.searchFieldIsFocused)
        #expect(f.dismissCount == 0)
        #expect(f.clips.log.isEmpty)

        // Opened from the plugin's view, Esc from the multi-line field goes back there.
        f.model.open(f.clips)
        f.model.open(f.clips, subview: "new")
        f.host.settle()
        #expect(f.controller.formView.values == ["name": "", "body": ""])
        f.press(.tab)
        f.press(.escape)
        #expect(f.model.openView === f.clips)
        #expect(f.model.openViewID == nil)
        #expect(f.controller.cardState == .view(preview: true))
        #expect(f.searchFieldIsFocused)
        f.host.expectNeverPresented()
    }
}
