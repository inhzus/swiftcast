import AppKit
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

/// A plugin's own view in the launcher: previews, the two-press destructive action, notices,
/// the empty view, the grid layout and going back. See `LauncherFixture`.
@MainActor
@Suite("Launcher views", .serialized)
struct LauncherViewTests {
    @Test("Opening a view sets the placeholder, heading and hints, with the list beside a preview")
    func openView() {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.host.settle()
        #expect(f.searchField.placeholderString == "Search Clipboard History…")
        #expect(f.controller.cardState == .view(preview: true))
        #expect(f.controller.cardHeight == LauncherViewController.maxCardHeight)
        #expect(f.controller.sectionLabel.stringValue == "Clipboard History")
        #expect(f.hints == ["↩ Paste", "⌘↩ Copy", "⌃⌫ Delete", "esc Back"])
        #expect(f.controller.scrollView.frame.width == LauncherViewController.viewListWidth)
        #expect(!f.controller.previewView.isHidden)
        f.host.expectNeverPresented()
    }

    @Test("Text preview, then a decoded image, then an empty preview for a missing file")
    func previews() async {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.host.settle()
        let preview = f.controller.previewView

        #expect(preview.shown == .text("hello world\nsecond line"))
        #expect(preview.textView.string == "hello world\nsecond line")
        #expect(!preview.textScroll.isHidden)
        #expect(preview.imageView.isHidden)
        #expect(preview.detailLabel.stringValue == "2 lines")

        f.press(.downArrow)
        await f.waitForPreviewImage()
        #expect(preview.shown == .image(f.imageURL))
        #expect(preview.imageView.image != nil)
        #expect(!preview.imageView.isHidden)
        #expect(preview.textScroll.isHidden)
        #expect(preview.textView.string == "")
        #expect(preview.detailLabel.stringValue == "64×48 PNG")

        f.press(.downArrow)
        await f.waitForPreviewImage()
        #expect(preview.shown == .image(f.missingImageURL))
        #expect(preview.imageView.image == nil)
        #expect(preview.detailLabel.stringValue == "File missing")

        // Back to the decoded image: shown from the cache at once.
        f.press(.upArrow)
        #expect(preview.imageView.image != nil)
        f.host.expectNeverPresented()
    }

    @Test("Rows without previews take the full width")
    func noPreview() {
        let f = LauncherFixture()
        f.clips.viewRows = [LauncherFixture.clip("plain")]
        f.model.open(f.clips)
        f.host.settle()
        #expect(f.controller.cardState == .view(preview: false))
        #expect(f.controller.previewView.isHidden)
        #expect(f.controller.scrollView.frame.width == LauncherViewController.width)
        f.host.expectNeverPresented()
    }

    @Test("⌃⌫ asks to confirm in red; a second ⌃⌫ deletes and keeps the panel open")
    func destructiveConfirmation() {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.host.settle()

        f.pressControlDelete()
        #expect(f.model.pendingDeletion?.result.id == "hello world")
        #expect(f.hints == ["↩ Paste", "⌘↩ Copy", "⌃⌫ Confirm", "esc Back"])
        #expect(f.notice == "Press ⌃⌫ again to delete")
        #expect(f.controller.noticeLabel.textColor == .systemRed)
        #expect(f.effects.performed.isEmpty)
        #expect(f.searchField.stringValue == "")
        #expect(f.model.openView === f.clips)  // ⌃⌫ in an empty field doesn't go back

        f.pressControlDelete()
        #expect(f.effects.performed == [.custom("delete")])
        #expect(f.clips.log == ["Delete hello world"])
        #expect(f.shownTitles == ["screenshot.png", "missing.png"])
        #expect(f.model.selection == 0)
        #expect(f.hints == ["↩ Paste", "⌘↩ Copy", "⌃⌫ Delete", "esc Back"])
        #expect(f.notice == nil)
        #expect(f.dismissCount == 0)
        f.host.expectNeverPresented()
    }

    @Test("Moving the selection cancels a pending deletion")
    func destructiveCancelledBySelection() {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.pressControlDelete()
        #expect(f.notice != nil)

        f.press(.downArrow)
        #expect(f.model.pendingDeletion == nil)
        #expect(f.notice == nil)
        #expect(f.hints.contains("⌃⌫ Delete"))

        f.pressControlDelete()  // first press again, on the new row
        #expect(f.model.pendingDeletion?.result.id == "screenshot.png")
        #expect(f.effects.performed.isEmpty)
        f.host.expectNeverPresented()
    }

    @Test("A failed deletion shows the plugin's message as a plain notice")
    func destructiveFailure() {
        let f = LauncherFixture()
        f.clips.destructiveFailure = "Couldn’t delete the clip"
        f.model.open(f.clips)
        f.pressControlDelete()
        f.pressControlDelete()
        #expect(f.notice == "Couldn’t delete the clip")
        #expect(f.controller.noticeLabel.textColor == .secondaryLabelColor)
        #expect(f.shownTitles.count == 3)

        f.press(.downArrow)  // a notice lasts until the selection moves
        #expect(f.notice == nil)
        f.host.expectNeverPresented()
    }

    @Test("⌃⌫ on a row without a destructive action edits the query")
    func controlDeleteWithoutDestructiveAction() {
        let f = LauncherFixture()
        f.type("saf")
        f.pressControlDelete()
        #expect(f.model.pendingDeletion == nil)
        #expect(f.searchField.stringValue.count < 3)
        #expect(f.effects.performed.isEmpty)
        f.host.expectNeverPresented()
    }

    @Test("An empty view says so, with the plugin's own message when it has one")
    func emptyView() {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.type("zzz")
        #expect(f.controller.cardState == .empty)
        #expect(f.controller.emptyLabel.stringValue == "Nothing here yet")

        f.clips.emptyMessage = "Couldn’t load clips"
        f.model.refresh()
        f.host.settle()
        #expect(f.controller.emptyLabel.stringValue == "Couldn’t load clips")
        f.host.expectNeverPresented()
    }

    @Test("Esc and ⌫ in an empty field go back to the search")
    func goingBack() {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.press(.escape)
        #expect(f.model.openView == nil)
        #expect(f.dismissCount == 0)
        #expect(f.searchField.placeholderString == SearchField.defaultPlaceholder)
        #expect(f.controller.cardState == .hidden)

        f.model.open(f.clips)
        f.type("h")
        f.press(.deleteBackward)  // deletes the "h"
        #expect(f.model.openView === f.clips)
        f.press(.deleteBackward)  // empty field: back
        #expect(f.model.openView == nil)
        #expect(f.searchFieldIsFocused)
        f.host.expectNeverPresented()
    }

    @Test("Grid: arrows move across and between rows, clamped; the detail line follows")
    func gridKeyboard() {
        let f = LauncherFixture()
        f.model.open(f.emoji)
        f.host.settle()
        let grid = f.controller.resultsGrid
        let columns = grid.columns
        #expect(f.controller.cardState == .grid)
        #expect(columns > 2)
        #expect(f.controller.sectionLabel.stringValue == "Emoji")
        #expect(f.hints == ["↩ Paste", "esc Back"])
        #expect(f.controller.gridDetailLabel.stringValue == "grinning face")
        #expect(!f.controller.gridDetailLabel.isHidden)
        #expect(f.controller.previewView.isHidden)
        #expect(grid.shownCells[0]?.title == "😀")

        f.press(.leftArrow)
        #expect(f.model.selection == 0)
        f.press(.rightArrow)
        #expect(f.model.selection == 1)
        #expect(f.controller.gridDetailLabel.stringValue == "emoji 1")
        f.press(.downArrow)
        #expect(f.model.selection == 1 + columns)
        f.press(.leftArrow)
        #expect(f.model.selection == columns)
        f.press(.upArrow)
        #expect(f.model.selection == 0)
        #expect(grid.selectedIndex == 0)
        #expect(grid.highlight.frame == grid.shownCells[0]?.frame)

        // ↓ past the last row lands on the last cell.
        for _ in 0..<(40 / columns + 1) { f.press(.downArrow) }
        #expect(f.model.selection == 39)
        #expect(f.controller.gridScrollView.contentView.bounds.contains(grid.highlight.frame))

        f.press(.returnKey)
        #expect(f.dismissCount == 1)
        #expect(f.effects.performed == [.paste(f.emoji.viewRows[39].title)])
        f.host.expectNeverPresented()
    }

    @Test("Grid: hovering a cell selects it; clicking runs its action")
    func gridMouse() throws {
        let f = LauncherFixture()
        f.model.open(f.emoji)
        f.host.settle()

        let cell = try #require(f.controller.resultsGrid.shownCells[3])
        let point = cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)
        let moved = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: f.host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        f.controller.resultsGrid.mouseMoved(with: moved)
        #expect(f.model.selection == 3)
        #expect(f.dismissCount == 0)

        f.click(cell: 5)
        #expect(f.model.selection == 5)
        #expect(f.dismissCount == 1)
        #expect(f.effects.performed == [f.emoji.viewRows[5].actions[0].effect])
        f.host.expectNeverPresented()
    }
}
