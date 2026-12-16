import AppKit
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

/// The launcher's search: typing, clearing, history, input methods, the list's keys and mouse,
/// scrolling, and restoring the last search. Real controller, view model and views; fake
/// plugins and effects (see `LauncherFixture`).
@MainActor
@Suite("Launcher search", .serialized)
struct LauncherSearchTests {
    @Test("Opens with an empty, focused field and no card")
    func idle() {
        let f = LauncherFixture()
        #expect(f.searchFieldIsFocused)
        #expect(f.searchField.placeholderString == SearchField.defaultPlaceholder)
        #expect(f.controller.cardState == .hidden)
        #expect(f.controller.card.isHidden)
        #expect(f.controller.clearButton.isHidden)
        f.host.expectNeverPresented()
    }

    @Test("Typing searches and fills the card with rows, heading and hints")
    func typingSearches() {
        let f = LauncherFixture()
        f.type("saf")

        #expect(f.model.query == "saf")
        #expect(f.shownTitles == ["Safari"])
        #expect(f.controller.cardState == .results(rows: 1))
        #expect(!f.controller.card.isHidden)
        #expect(f.controller.cardHeight == LauncherViewController.cardHeaderHeight
            + ResultsListView.height(forRows: 1) + LauncherViewController.cardHintsHeight)
        #expect(f.controller.sectionLabel.stringValue == "Applications")
        #expect(f.hints == ["↩ Open", "⌘↩ Show in Finder", "esc Close"])
        #expect(!f.controller.clearButton.isHidden)
        #expect(f.controller.resultsList.selectedIndex == 0)
        #expect(f.notice == nil)
        f.host.expectNeverPresented()
    }

    @Test("No results shows the empty card; deleting the query hides the card")
    func noResults() {
        let f = LauncherFixture()
        f.type("zzz")
        #expect(f.controller.cardState == .empty)
        #expect(!f.controller.emptyLabel.isHidden)
        #expect(f.controller.emptyLabel.stringValue == "No results")
        #expect(f.controller.scrollView.isHidden)
        #expect(f.controller.hintsView.isHidden)
        #expect(f.controller.cardHeight == LauncherViewController.emptyCardHeight)

        for _ in 0..<3 { f.press(.deleteBackward) }
        #expect(f.model.query == "")
        #expect(f.controller.cardState == .hidden)
        #expect(f.controller.card.isHidden)
        #expect(f.controller.clearButton.isHidden)
        f.host.expectNeverPresented()
    }

    @Test("The clear button empties the query, keeps focus and restarts history from the newest")
    func clearButton() {
        let f = LauncherFixture()
        f.history.record("older")
        f.history.record("newer")
        f.press(.upArrow)
        f.press(.upArrow)
        #expect(f.searchField.stringValue == "older")

        f.controller.clearButton.performClick(nil)
        f.host.settle()
        #expect(f.searchField.stringValue == "")
        #expect(f.model.query == "")
        #expect(f.controller.cardState == .hidden)
        #expect(f.controller.clearButton.isHidden)
        #expect(f.searchFieldIsFocused)

        f.press(.upArrow)
        #expect(f.searchField.stringValue == "newer")
        f.host.expectNeverPresented()
    }

    @Test("↑/↓ in an empty field step through history with the caret at the end")
    func history() throws {
        let f = LauncherFixture()
        f.history.record("older")
        f.history.record("saf")

        f.press(.upArrow)
        #expect(f.searchField.stringValue == "saf")
        #expect(f.model.query == "saf")
        #expect(f.shownTitles == ["Safari"])
        let editor = try #require(f.editor)
        #expect(editor.selectedRange == NSRange(location: 3, length: 0))

        f.press(.upArrow)
        #expect(f.searchField.stringValue == "older")
        f.press(.upArrow)  // oldest: stays
        #expect(f.searchField.stringValue == "older")
        f.press(.downArrow)
        #expect(f.searchField.stringValue == "saf")
        f.press(.downArrow)  // past the newest: back to an empty field
        #expect(f.searchField.stringValue == "")
        #expect(f.model.query == "")
        #expect(f.controller.cardState == .hidden)
        f.host.expectNeverPresented()
    }

    @Test("Typing after recalling history ends browsing, so ↑ moves the selection")
    func typingEndsHistory() {
        let f = LauncherFixture()
        f.history.record("s")
        f.press(.upArrow)
        f.type("l")  // caret at the end: "sl"
        #expect(f.model.query == "sl")
        #expect(f.shownTitles == ["Slack"])

        f.press(.upArrow)
        #expect(f.searchField.stringValue == "sl")
        #expect(f.model.selection == 0)
        f.host.expectNeverPresented()
    }

    @Test("Composing text searches without pinyin separators, then the committed text")
    func inputMethodComposition() throws {
        let f = LauncherFixture()
        let editor = try #require(f.editor)

        editor.setMarkedText(
            "s'y's", selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        f.host.settle()
        #expect(editor.hasMarkedText())
        #expect(f.model.query == "sys")
        #expect(f.shownTitles == ["System Settings"])

        editor.insertText("系统", replacementRange: NSRange(location: NSNotFound, length: 0))
        f.host.settle()
        #expect(!editor.hasMarkedText())
        #expect(f.searchField.stringValue == "系统")
        #expect(f.model.query == "系统")
        #expect(f.shownTitles == ["系统设置"])

        // Composing after committed text keeps the committed part.
        editor.setMarkedText(
            "s", selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        f.host.settle()
        #expect(f.model.query == "系统s")
        #expect(f.controller.cardState == .empty)
        f.host.expectNeverPresented()
    }

    @Test("↑/↓ move the highlight; ↩ dismisses, runs the primary action and records history")
    func listKeyboard() throws {
        let f = LauncherFixture()
        f.type("s")
        #expect(f.model.items.count == 13)

        f.press(.downArrow)
        f.press(.downArrow)
        #expect(f.model.selection == 2)
        let list = f.controller.resultsList
        #expect(list.selectedIndex == 2)
        #expect(!list.highlight.isHidden)
        #expect(list.highlight.frame == list.shownRows[2]?.frame)

        f.press(.upArrow)
        f.press(.upArrow)
        f.press(.upArrow)  // clamps at the top; no history step with a query
        #expect(f.model.selection == 0)
        #expect(f.searchField.stringValue == "s")

        f.press(.downArrow)
        let selected = try #require(f.model.selectedItem)
        f.press(.returnKey)
        #expect(f.dismissCount == 1)
        #expect(f.effects.performed == [selected.result.actions[0].effect])
        #expect(f.apps.log == ["Open \(selected.result.id)"])
        #expect(f.history.entries == ["s"])
        f.host.expectNeverPresented()
    }

    @Test("⌘↩ runs the secondary action")
    func commandReturn() {
        let f = LauncherFixture()
        f.type("saf")
        f.pressCommandReturn()
        #expect(f.effects.performed == [.revealInFinder(URL(fileURLWithPath: "/Applications/Safari.app"))])
        #expect(f.apps.log == ["Show in Finder Safari"])
        #expect(f.dismissCount == 1)
        #expect(f.searchField.stringValue == "saf")  // the key didn't edit the query
        f.host.expectNeverPresented()
    }

    @Test("Esc in the search dismisses")
    func escapeDismisses() {
        let f = LauncherFixture()
        f.type("saf")
        f.press(.escape)
        #expect(f.dismissCount == 1)
        #expect(f.effects.performed.isEmpty)
        f.host.expectNeverPresented()
    }

    @Test("More rows than fit: the card stops growing and the list scrolls to the selection")
    func overflowScroll() {
        let f = LauncherFixture()
        f.type("s")
        #expect(f.controller.cardState == .results(rows: 13))
        #expect(f.controller.cardHeight == LauncherViewController.maxCardHeight)

        let list = f.controller.resultsList
        let clip = f.controller.scrollView.contentView
        #expect(clip.bounds.minY == 0)
        for _ in 0..<12 { f.press(.downArrow) }
        #expect(f.model.selection == 12)
        #expect(clip.bounds.minY > 0)
        #expect(clip.bounds.contains(list.highlight.frame))
        #expect(list.shownRows[12]?.row?.result.id == f.model.items[12].result.id)

        for _ in 0..<12 { f.press(.upArrow) }
        #expect(f.model.selection == 0)
        #expect(clip.bounds.minY == 0)
        f.host.expectNeverPresented()
    }

    @Test("A long view tiles a small pool of rows as it scrolls")
    func longViewTiling() {
        let f = LauncherFixture()
        f.clips.viewRows = (0..<300).map { LauncherFixture.clip("Clip \($0)") }
        f.model.open(f.clips)
        f.host.settle()
        let list = f.controller.resultsList
        #expect(list.frame.height == ResultsListView.height(forRows: 300))
        #expect(list.shownRows[299] == nil)

        f.model.moveSelection(by: 299)
        f.host.settle()
        let clip = f.controller.scrollView.contentView
        #expect(clip.bounds.contains(list.highlight.frame))
        #expect(list.shownRows[299]?.row?.result.title == "Clip 299")
        #expect(list.shownRows[0] == nil)
        #expect(list.shownRows.count < 40)
        #expect(list.poolSize < 40)
        f.host.expectNeverPresented()
    }

    @Test("Hovering selects a row; clicking one runs its primary action")
    func mouse() throws {
        let f = LauncherFixture()
        f.type("s")

        f.hover(row: 2)
        #expect(f.model.selection == 2)
        #expect(f.controller.resultsList.selectedIndex == 2)
        #expect(f.dismissCount == 0)

        let clicked = try #require(f.model.items.dropFirst().first)
        f.click(row: 1)
        #expect(f.model.selection == 1)
        #expect(f.dismissCount == 1)
        #expect(f.effects.performed == [clicked.result.actions[0].effect])
        f.host.expectNeverPresented()
    }

    @Test("A view's row shows its shortcut; ↩ on it opens the view without dismissing")
    func openViewFromSearch() {
        let f = LauncherFixture()
        f.type("clip")
        #expect(f.shownTitles == ["Clipboard History"])
        #expect(f.controller.resultsList.shownRows[0]?.row?.shortcut == "⌥⌘V")
        #expect(f.hints == ["↩ Open", "esc Close"])

        f.press(.returnKey)
        #expect(f.model.openView === f.clips)
        #expect(f.dismissCount == 0)
        #expect(f.effects.performed.isEmpty)
        #expect(f.history.entries == ["clip"])
        #expect(f.searchField.stringValue == "")
        #expect(f.searchField.placeholderString == "Search Clipboard History…")
        #expect(f.searchFieldIsFocused)
        #expect(f.shownTitles == ["hello world", "screenshot.png", "missing.png"])
        f.host.expectNeverPresented()
    }

    @Test("Restoring keeps the query and selection with the text selected; typing replaces it")
    func restore() throws {
        let f = LauncherFixture()
        f.type("s")
        f.press(.downArrow)
        f.press(.downArrow)
        let selected = f.model.selectedItem

        f.controller.prepareForShow(restoring: true)
        f.host.settle()
        #expect(f.model.query == "s")
        #expect(f.model.selectedItem == selected)
        #expect(f.controller.resultsList.selectedIndex == 2)
        #expect(f.controller.cardState == .results(rows: 13))
        let editor = try #require(f.editor)
        #expect(editor.selectedRange == NSRange(location: 0, length: 1))

        f.type("cal")
        #expect(f.model.query == "cal")
        #expect(f.shownTitles == ["Calendar"])
        f.host.expectNeverPresented()
    }

    @Test("Showing without restoring clears the search and closes any view")
    func showFresh() {
        let f = LauncherFixture()
        f.model.open(f.clips)
        f.type("hello")
        f.controller.prepareForShow(restoring: false)
        f.host.settle()
        #expect(f.model.openView == nil)
        #expect(f.model.query == "")
        #expect(f.searchField.stringValue == "")
        #expect(f.searchField.placeholderString == SearchField.defaultPlaceholder)
        #expect(f.controller.cardState == .hidden)
        #expect(f.searchFieldIsFocused)
        f.host.expectNeverPresented()
    }
}
