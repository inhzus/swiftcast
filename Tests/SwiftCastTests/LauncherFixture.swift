import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

/// Named launcher states for snapshot tests; see `LauncherFixture.show(_:)`.
enum LauncherScene: String, CaseIterable, Sendable {
    /// Just opened: the empty capsule, no card.
    case idle
    /// "s" typed: 13 rows (more than fit), the first selected.
    case results
    /// "s" typed, then ↓ twice: the third row selected.
    case selection
    /// "s" typed, then ↓ to the last row, so the list has scrolled.
    case overflow
    /// "zzz" typed: the "No results" card.
    case noResults
    /// The Clipboard History view on its first row: a text preview.
    case previewText
    /// The second row: an image preview, decoded.
    case previewImage
    /// The third row: an image whose file is gone, so an empty preview.
    case previewMissing
    /// After one ⌃⌫ on the first row: "Confirm" and the red notice.
    case confirmDelete
    /// Back in the view right after saving its form: the "Saved" notice.
    case notice
    /// The view with nothing matching the search: "Nothing here yet".
    case emptyView
    /// The Emoji grid, second cell selected.
    case grid
    /// The "New Clip" form, first field focused.
    case form
    /// The form after Save with nothing filled in: an error under the first field.
    case formInvalid
}

/// A real `LauncherViewController` and `LauncherViewModel`, hosted in an `OffscreenHost` with
/// isolated fakes: three test plugins, an in-memory database for history and usage, effects
/// that are only recorded, and a temporary image for previews. Nothing is shown, activated,
/// opened, copied or pasted. The controller is never "presented" (`animateIn` isn't called),
/// so the card and highlight move without animation and renders are stable.
///
/// Behavior tests: `let f = LauncherFixture()`, then drive it with `type`, `press`,
/// `pressControlDelete()`, `pressCommandReturn()`, `click(row:)`, `hover(row:)` or the model,
/// and inspect `controller`, `model`, `effects`, `dismissCount` and the plugins' `log`.
///
/// Snapshot tests: one fresh fixture per scene, with flat glass so the render doesn't depend
/// on the system's Liquid Glass or what's behind the window:
///
///     let f = await LauncherFixture.make(.previewImage, glass: .flat, appearance: .darkAqua)
///     let image = f.host.renderImage(scale: 2)  // compare with a reference image
///
/// `glass` defaults to `.native`, what the app uses.
@MainActor
final class LauncherFixture {
    let host: OffscreenHost
    let model: LauncherViewModel
    let controller: LauncherViewController
    let effects = LauncherEffectsRecorder()
    let history: QueryHistory
    /// Search results: 13 apps, 12 of them containing "s".
    let apps: LauncherTestPlugin
    /// A "Clipboard History" row in search, opening a list view with text and image previews
    /// and a destructive Delete, and the "new" form subview.
    let clips: LauncherTestPlugin
    /// A grid view of 40 emoji.
    let emoji: LauncherTestPlugin
    /// A PNG the second clip previews, and a path next to it with no file, the third's.
    let imageURL: URL
    let missingImageURL: URL
    /// Times the model asked to hide the panel.
    private(set) var dismissCount = 0

    private let imageDirectory: URL
    private let events: EventBox

    static let formFields = [
        FormField(id: "name", label: "Name", placeholder: "Greeting", kind: .line, isRequired: true),
        FormField(id: "body", label: "Body", placeholder: "Hello", kind: .multiline, isRequired: true),
    ]

    init(glass: GlassSurface.Style = .native, appearance: NSAppearance.Name = .aqua) {
        imageDirectory = FileManager.default.temporaryDirectory
            .appending(path: "LauncherFixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        imageURL = imageDirectory.appending(path: "screenshot.png")
        missingImageURL = imageDirectory.appending(path: "missing.png")
        Self.writePNG(to: imageURL)

        apps = Self.makeApps()
        clips = Self.makeClips(imageURL: imageURL, missingImageURL: missingImageURL)
        emoji = Self.makeEmoji()

        let database = Database.inMemory(schema: AppDatabase.schema)
        let usage = UsageStore(database: database)
        history = QueryHistory(database: database)
        model = LauncherViewModel(
            host: PluginHost(plugins: [apps, clips, emoji], usage: usage),
            history: history, usage: usage, stats: UsageStats(database: database), effects: effects)
        model.viewShortcuts = ["clips": "⌥⌘V"]

        let events = EventBox()
        self.events = events
        controller = LauncherViewController(model: model, glass: glass, currentEvent: { events.event })
        host = OffscreenHost(size: LauncherViewController.windowSize, appearance: appearance)
        model.onDismiss = { [unowned self] in dismissCount += 1 }

        host.host(controller.view)
        controller.prepareForShow(restoring: false)  // focuses the search field, as on show
        host.settle()
    }

    deinit {
        try? FileManager.default.removeItem(at: imageDirectory)
    }

    /// A fresh fixture showing `scene`.
    static func make(
        _ scene: LauncherScene, glass: GlassSurface.Style = .native, appearance: NSAppearance.Name = .aqua
    ) async -> LauncherFixture {
        let fixture = LauncherFixture(glass: glass, appearance: appearance)
        await fixture.show(scene)
        return fixture
    }

    /// Drives a fresh fixture to `scene` the way a user would. Call once, on a new fixture.
    func show(_ scene: LauncherScene) async {
        switch scene {
        case .idle:
            break
        case .results:
            type("s")
        case .selection:
            type("s")
            press(.downArrow)
            press(.downArrow)
        case .overflow:
            type("s")
            for _ in 0..<12 { press(.downArrow) }
        case .noResults:
            type("zzz")
        case .previewText:
            model.open(clips)
        case .previewImage:
            model.open(clips)
            press(.downArrow)
            await waitForPreviewImage()
        case .previewMissing:
            model.open(clips)
            press(.downArrow)
            press(.downArrow)
            await waitForPreviewImage()
        case .confirmDelete:
            model.open(clips)
            pressControlDelete()
        case .notice:
            model.open(clips, subview: "new")
            type("Greeting")
            press(.tab)
            type("Hello")
            controller.formSaveButton.performClick(nil)
        case .emptyView:
            model.open(clips)
            type("zzz")
        case .grid:
            model.open(emoji)
            press(.rightArrow)
        case .form:
            model.open(clips, subview: "new")
        case .formInvalid:
            model.open(clips, subview: "new")
            controller.formSaveButton.performClick(nil)
        }
        host.settle()
    }

    // MARK: Input

    var searchField: SearchField { controller.searchField }
    /// The search field's field editor, while the field has the keys.
    var editor: NSTextView? { searchField.currentEditor() as? NSTextView }

    func type(_ text: String) {
        host.type(text)
        host.settle()
    }

    func press(_ key: Key, modifiers: NSEvent.ModifierFlags = []) {
        host.press(key, modifiers: modifiers)
        host.settle()
    }

    /// ⌃⌫, which the controller recognizes from the current event.
    func pressControlDelete() {
        pressAsCurrentEvent(.deleteBackward, modifiers: .control)
    }

    /// ⌘↩ in the search field, which the controller recognizes from the current event.
    func pressCommandReturn() {
        pressAsCurrentEvent(.returnKey, modifiers: .command)
    }

    /// Presses `key` with the controller seeing it as `NSApp.currentEvent`, which synthetic
    /// events don't set.
    private func pressAsCurrentEvent(_ key: Key, modifiers: NSEvent.ModifierFlags) {
        events.event = Self.keyDown(key, modifiers: modifiers)
        defer { events.event = nil }
        press(key, modifiers: modifiers)
    }

    static func keyDown(_ key: Key, modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union(key.implicitModifiers),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: key.characters, charactersIgnoringModifiers: key.characters,
            isARepeat: false, keyCode: key.keyCode)
    }

    /// Clicks list row `index` in an empty spot (between icon and title), through hit-testing.
    func click(row index: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let row = controller.resultsList.shownRows[index] else {
            Issue.record("row \(index) isn't shown", sourceLocation: sourceLocation)
            return
        }
        let target = host.click(at: row.convert(NSPoint(x: 48, y: row.bounds.midY), to: host.container))
        #expect(target === row, "the click hit \(String(describing: target))", sourceLocation: sourceLocation)
        host.settle()
    }

    /// Clicks grid cell `index` below its glyph, through hit-testing.
    func click(cell index: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let cell = controller.resultsGrid.shownCells[index] else {
            Issue.record("cell \(index) isn't shown", sourceLocation: sourceLocation)
            return
        }
        let target = host.click(at: cell.convert(NSPoint(x: cell.bounds.midX, y: 3), to: host.container))
        #expect(target === cell, "the click hit \(String(describing: target))", sourceLocation: sourceLocation)
        host.settle()
    }

    /// Moves the mouse onto list row `index`.
    func hover(row index: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let row = controller.resultsList.shownRows[index],
              let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else {
            Issue.record("can't hover row \(index)", sourceLocation: sourceLocation)
            return
        }
        controller.resultsList.mouseMoved(with: event)
        host.settle()
    }

    /// Waits for the preview's image decode, if one is running.
    func waitForPreviewImage() async {
        await controller.previewView.imageLoad?.value
        host.settle()
    }

    // MARK: Inspection

    /// Titles of the list rows on show, in order.
    var shownTitles: [String] {
        controller.resultsList.shownRows.sorted { $0.key < $1.key }.map { $0.value.row?.result.title ?? "" }
    }

    var selectedTitle: String? { model.selectedItem?.result.title }

    /// The key hints, as "keys action".
    var hints: [String] { controller.hintsView.hints.map { "\($0.keys) \($0.action)" } }

    /// The notice left of the hints, or `nil` when none is visible.
    var notice: String? {
        let label = controller.noticeLabel
        return label.isHidden ? nil : label.stringValue
    }

    /// The form's inputs, in field order: text fields for one-line fields, text views for
    /// multi-line ones.
    var formInputs: [NSView] {
        let form = controller.formView
        guard let document = form.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView else { return [] }
        return document.subviews.compactMap { view -> NSView? in
            if let field = view as? NSTextField, (field.delegate as AnyObject?) === form { return field }
            if let text = (view as? NSScrollView)?.documentView as? NSTextView,
               (text.delegate as AnyObject?) === form { return text }
            return nil
        }
    }

    /// Which form input has the keys.
    var focusedFormIndex: Int? {
        let responder = host.window.firstResponder
        return formInputs.firstIndex { input in
            input === responder || ((responder as? NSTextView)?.delegate as AnyObject?) === input
        }
    }

    /// Visible error text in the form.
    var formErrors: [String] {
        guard let document = controller.formView.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView
        else { return [] }
        return document.subviews.compactMap { view in
            guard let label = view as? NSTextField, !label.isHidden, label.textColor == .systemRed,
                  !label.stringValue.isEmpty else { return nil }
            return label.stringValue
        }
    }

    /// Whether the search field has the keys.
    var searchFieldIsFocused: Bool {
        guard let editor else { return false }
        return host.window.firstResponder === editor
    }

    // MARK: Fakes

    private static func makeApps() -> LauncherTestPlugin {
        let plugin = LauncherTestPlugin(id: "apps", name: "Applications", resultLimit: 12)
        plugin.results = [
            "Safari", "Slack", "System Settings", "Spotify", "Script Editor", "Screenshot", "Simulator",
            "Stocks", "Shortcuts", "Stickies", "Sketch", "Photos", "Calendar", "系统设置",
        ].map { title in
            let url = URL(fileURLWithPath: "/Applications/\(title).app")
            return ResultItem(
                id: title, title: title, icon: .symbol("star"),
                actions: [ResultAction("Open", .openApplication(url)), ResultAction("Show in Finder", .revealInFinder(url))])
        }
        return plugin
    }

    private static func makeClips(imageURL: URL, missingImageURL: URL) -> LauncherTestPlugin {
        let plugin = LauncherTestPlugin(id: "clips", name: "Clipboard", resultLimit: 5, viewTitle: "Clipboard History")
        plugin.results = [
            ResultItem(id: "history", title: "Clipboard History", icon: .symbol("doc.on.clipboard"),
                       actions: [ResultAction("Open", .openView)]),
        ]
        plugin.viewRows = [
            clip("hello world", preview: .text("hello world\nsecond line"), detail: "2 lines"),
            clip("screenshot.png", preview: .image(imageURL), detail: "64×48 PNG"),
            clip("missing.png", preview: .image(missingImageURL), detail: "File missing"),
        ]
        plugin.subviewLayouts = ["new": .form(formFields)]
        plugin.subviewTitles = ["new": "New Clip"]
        return plugin
    }

    static func clip(_ title: String, preview: ResultPreview? = nil, detail: String? = nil) -> ResultItem {
        ResultItem(
            id: title, title: title, icon: .symbol("doc.on.clipboard"),
            actions: [
                ResultAction("Paste", .paste(title)),
                ResultAction("Copy", .copy(title)),
                ResultAction("Delete", .custom("delete"), isDestructive: true),
            ],
            preview: preview, previewDetail: detail)
    }

    private static func makeEmoji() -> LauncherTestPlugin {
        let plugin = LauncherTestPlugin(id: "emoji", name: "Emoji", resultLimit: 5, viewTitle: "Emoji")
        plugin.viewLayout = .grid
        plugin.viewRows = (0..<40).map { offset in
            let glyph = String(Character(UnicodeScalar(0x1F600 + offset)!))
            return ResultItem(
                id: glyph, title: glyph, icon: .symbol("face.smiling"),
                actions: [ResultAction("Paste", .paste(glyph))],
                previewDetail: offset == 0 ? "grinning face" : "emoji \(offset)")
        }
        return plugin
    }

    /// A 64×48 teal PNG with a white center.
    private static func writePNG(to url: URL) {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(srgbRed: 0.2, green: 0.6, blue: 0.7, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 64, height: 48).fill()
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1).setFill()
        NSRect(x: 16, y: 12, width: 32, height: 24).fill()
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// What the controller sees as the current event.
@MainActor
private final class EventBox {
    var event: NSEvent?
}

/// A plugin whose rows the test sets, logging what the app tells it. Search and view rows
/// are filtered by the query (case-insensitive substring).
@MainActor
final class LauncherTestPlugin: LauncherPlugin {
    let id: String
    let name: String
    let summary = ""
    let icon = ResultIcon.symbol("star")
    let sectionTitle: String
    let resultLimit: Int
    let viewTitle: String?
    var viewLayout = ViewLayout.list
    var subviewLayouts: [String: ViewLayout] = [:]
    var subviewTitles: [String: String] = [:]

    var results: [ResultItem] = []
    var viewRows: [ResultItem] = []
    /// What the view says when it has no rows; `nil` for the app's own message.
    var emptyMessage: String?
    var formOutcome = FormOutcome.done(message: "Saved")
    /// What a destructive action returns: a failure message, or `nil` after removing the row.
    var destructiveFailure: String?
    private(set) var log: [String] = []

    init(id: String, name: String, resultLimit: Int, viewTitle: String? = nil) {
        self.id = id
        self.name = name
        sectionTitle = name
        self.resultLimit = resultLimit
        self.viewTitle = viewTitle
    }

    func results(for query: String) -> [ResultItem] {
        query.isEmpty ? [] : results.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    func viewResults(for query: String) -> [ResultItem] {
        query.isEmpty ? viewRows : viewRows.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    func viewTitle(for viewID: String) -> String? { subviewTitles[viewID] ?? viewTitle }
    func viewLayout(for viewID: String) -> ViewLayout { subviewLayouts[viewID] ?? viewLayout }
    func emptyViewMessage(for viewID: String?) -> String? { emptyMessage }

    func submitForm(viewID: String, values: [String: String]) -> FormOutcome {
        log.append("submit \(viewID) " + values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))
        return formOutcome
    }

    func didPerform(_ action: ResultAction, on item: ResultItem) {
        log.append("\(action.title) \(item.id)")
    }

    func didPerformDestructive(_ action: ResultAction, on item: ResultItem) -> String? {
        log.append("\(action.title) \(item.id)")
        if destructiveFailure == nil { viewRows.removeAll { $0.id == item.id } }
        return destructiveFailure
    }
}

/// Records effects instead of carrying them out.
@MainActor
final class LauncherEffectsRecorder: EffectPerforming {
    private(set) var performed: [Effect] = []

    func perform(_ effect: Effect) {
        performed.append(effect)
    }
}
