import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

/// Offscreen image snapshots for the launcher across light (`.aqua`) and dark (`.darkAqua`)
/// appearances at fixed 2x scale, using flat glass surfaces, animations disabled, and isolated
/// in-memory fixtures. Never shows a window or activates the app.
@MainActor
@Suite("Launcher snapshots", .serialized)
struct LauncherSnapshotTests {
    private enum SnapshotAppearance: String, CaseIterable {
        case light
        case dark

        var appearanceName: NSAppearance.Name {
            switch self {
            case .light: .aqua
            case .dark: .darkAqua
            }
        }
    }

    // MARK: - Search

    @Test("Empty search capsule with flat glass and no card")
    func emptyCapsule() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.idle, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .hidden)
            #expect(fixture.controller.card.isHidden)
            #expect(fixture.controller.clearButton.isHidden)
            return fixture
        }
    }

    @Test("Three search results with selection, highlights, detail, subtitle and shortcut")
    func threeResults() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            fixture.apps.results = [
                ResultItem(
                    id: "safari",
                    title: "Safari",
                    highlightedIndices: [0],
                    detail: "/Applications",
                    icon: .tile("safari.fill", .blue),
                    actions: [
                        ResultAction("Open", .openApplication(URL(fileURLWithPath: "/Applications/Safari.app"))),
                        ResultAction("Show in Finder", .revealInFinder(URL(fileURLWithPath: "/Applications/Safari.app"))),
                    ],
                    match: .prefix
                ),
                ResultItem(
                    id: "slack",
                    title: "Slack",
                    highlightedIndices: [0],
                    detail: "/Applications",
                    subtitle: "Team communication",
                    icon: .tile("bubble.left.and.bubble.right.fill", .purple),
                    actions: [
                        ResultAction("Open", .openApplication(URL(fileURLWithPath: "/Applications/Slack.app"))),
                        ResultAction("Show in Finder", .revealInFinder(URL(fileURLWithPath: "/Applications/Slack.app"))),
                    ],
                    match: .prefix
                ),
            ]
            fixture.clips.results = [
                ResultItem(
                    id: "history",
                    title: "Clipboard History",
                    highlightedIndices: [12],
                    detail: "12 items",
                    icon: .tile("doc.on.clipboard.fill", .green),
                    actions: [ResultAction("Open", .openView)],
                    match: .wordPrefix
                ),
            ]
            fixture.type("s")
            fixture.press(.downArrow)

            #expect(fixture.controller.cardState == .results(rows: 3))
            #expect(fixture.model.items.count == 3)
            #expect(fixture.model.selection == 1)
            #expect(fixture.shownTitles == ["Safari", "Slack", "Clipboard History"])
            #expect(fixture.controller.resultsList.shownRows[2]?.row?.shortcut == "⌥⌘V")
            return fixture
        }
    }

    @Test("Overflow search list scrolled to the last row")
    func scrolledOverflow() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.overflow, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .results(rows: 13))
            #expect(fixture.controller.cardHeight == LauncherViewController.maxCardHeight)
            #expect(fixture.model.selection == 12)
            #expect(fixture.controller.scrollView.contentView.bounds.minY > 0)
            return fixture
        }
    }

    @Test("No results empty card with clear button")
    func noResults() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.noResults, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .empty)
            #expect(fixture.controller.emptyLabel.stringValue == "No results")
            #expect(!fixture.controller.emptyLabel.isHidden)
            #expect(!fixture.controller.clearButton.isHidden)
            return fixture
        }
    }

    @Test("Search field with IME marked text composition")
    func searchMarkedText() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            let editor = try #require(fixture.editor)
            editor.setMarkedText(
                "s'y's",
                selectedRange: NSRange(location: 5, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            fixture.host.settle()

            #expect(editor.hasMarkedText())
            #expect(fixture.model.query == "sys")
            #expect(fixture.shownTitles == ["System Settings"])
            #expect(fixture.controller.cardState == .results(rows: 1))
            return fixture
        }
    }

    // MARK: - Plugin views and previews

    @Test("Plugin view with monospaced text preview and detail")
    func textPreview() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.previewText, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .view(preview: true))
            #expect(!fixture.controller.previewView.isHidden)
            #expect(!fixture.controller.previewView.textScroll.isHidden)
            #expect(fixture.controller.previewView.detailLabel.stringValue == "2 lines")
            return fixture
        }
    }

    @Test("Plugin view with decoded image preview and detail")
    func imagePreview() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.previewImage, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .view(preview: true))
            #expect(!fixture.controller.previewView.imageView.isHidden)
            #expect(fixture.controller.previewView.imageView.image != nil)
            #expect(fixture.controller.previewView.detailLabel.stringValue == "64×48 PNG")
            return fixture
        }
    }

    @Test("Plugin view without previews using the full card width")
    func noPreview() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            fixture.clips.viewRows = [
                LauncherFixture.clip("Draft meeting notes"),
                LauncherFixture.clip("Quarterly roadmap"),
                LauncherFixture.clip("Release checklist"),
            ]
            fixture.model.open(fixture.clips)
            fixture.host.settle()
            fixture.press(.downArrow)

            #expect(fixture.controller.cardState == .view(preview: false))
            #expect(fixture.controller.previewView.isHidden)
            #expect(fixture.controller.scrollView.frame.width == LauncherViewController.width)
            #expect(fixture.model.selection == 1)
            return fixture
        }
    }

    @Test("Grid view with selected emoji cell and detail line")
    func grid() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.grid, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .grid)
            #expect(fixture.model.selection == 1)
            #expect(!fixture.controller.gridDetailLabel.isHidden)
            #expect(fixture.controller.gridDetailLabel.stringValue == "emoji 1")
            return fixture
        }
    }

    // MARK: - Forms

    @Test("Clean form subview with required and optional fields")
    func formClean() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            fixture.clips.subviewLayouts["new"] = .form([
                FormField(id: "name", label: "Name", placeholder: "Greeting", kind: .line, isRequired: true),
                FormField(id: "body", label: "Body", placeholder: "Hello", kind: .multiline, isRequired: true),
                FormField(id: "keyword", label: "Keyword", placeholder: "e.g. hi", kind: .line, isRequired: false),
            ])
            fixture.model.open(fixture.clips, subview: "new")
            fixture.host.settle()

            #expect(fixture.controller.cardState == .form)
            #expect(fixture.formInputs.count == 3)
            #expect(fixture.focusedFormIndex == 0)
            #expect(fixture.formErrors.isEmpty)
            return fixture
        }
    }

    @Test("Form subview with inline field validation error")
    func formFieldError() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.formInvalid, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .form)
            #expect(fixture.formErrors == ["Name is required"])
            #expect(fixture.focusedFormIndex == 0)
            return fixture
        }
    }

    @Test("Form subview with form-level error message below fields")
    func formError() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            fixture.clips.formOutcome = .invalid(fieldID: nil, message: "Couldn’t save the clip")
            fixture.model.open(fixture.clips, subview: "new")
            fixture.host.settle()
            fixture.type("Greeting")
            fixture.press(.tab)
            fixture.type("Hello there")
            fixture.controller.formSaveButton.performClick(nil)
            fixture.host.settle()

            #expect(fixture.controller.cardState == .form)
            #expect(fixture.formErrors == ["Couldn’t save the clip"])
            return fixture
        }
    }

    @Test("Form multiline field with IME marked text hiding its placeholder")
    func formMarkedText() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            fixture.model.open(fixture.clips, subview: "new")
            fixture.host.settle()
            fixture.type("Greeting")
            fixture.press(.tab)

            #expect(fixture.formInputs.count == 2)
            let textView = try #require(fixture.formInputs.dropFirst().first as? NSTextView)
            textView.setMarkedText(
                "ni'hao",
                selectedRange: NSRange(location: 6, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            fixture.host.settle()

            #expect(fixture.controller.cardState == .form)
            #expect(fixture.focusedFormIndex == 1)
            #expect(textView.hasMarkedText())
            let placeholdersHidden = textView.subviews.compactMap { $0 as? NSTextField }.allSatisfy(\.isHidden)
            #expect(placeholdersHidden)
            return fixture
        }
    }

    // MARK: - Notices, hints and icons

    @Test("Pending destructive delete warning notice and Confirm hint")
    func pendingDelete() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.confirmDelete, glass: .flat, appearance: appearance)
            #expect(fixture.notice == "Press ⌃⌫ again to delete")
            #expect(fixture.controller.noticeLabel.textColor == .systemRed)
            #expect(fixture.hints.contains("⌃⌫ Confirm"))
            return fixture
        }
    }

    @Test("Post-save neutral notice left of key hints")
    func notice() async throws {
        try await verifyLauncher { appearance in
            let fixture = await LauncherFixture.make(.notice, glass: .flat, appearance: appearance)
            #expect(fixture.controller.cardState == .view(preview: true))
            #expect(fixture.notice == "Saved")
            #expect(fixture.controller.noticeLabel.textColor == .secondaryLabelColor)
            return fixture
        }
    }

    @Test("Key hints view rendering search, view, confirm delete and form key caps")
    func hints() {
        let size = NSSize(width: 440, height: 164)
        let rows: [[(keys: String, action: String)]] = [
            [("↩", "Open"), ("⌘↩", "Show in Finder"), ("esc", "Close")],
            [("↩", "Paste"), ("⌘↩", "Copy"), ("⌃⌫", "Delete"), ("esc", "Back")],
            [("↩", "Paste"), ("⌘↩", "Copy"), ("⌃⌫", "Confirm"), ("esc", "Back")],
            [("⇥", "Next"), ("⌘↩", "Save"), ("esc", "Back")],
        ]

        for appearance in SnapshotAppearance.allCases {
            let host = OffscreenHost(size: size, appearance: appearance.appearanceName)
            let root = NSView(frame: NSRect(origin: .zero, size: size))
            let margin: CGFloat = 12
            let (surface, content) = GlassSurface.make(cornerRadius: 16, style: .flat)
            surface.frame = NSRect(
                x: margin,
                y: margin,
                width: size.width - margin * 2,
                height: size.height - margin * 2
            )
            content.frame = surface.bounds
            root.addSubview(surface)

            let paddingX: CGFloat = 20
            let paddingY: CGFloat = 16
            let rowSpacing: CGFloat = 12
            for (index, rowHints) in rows.enumerated() {
                let hintsView = KeyHintsView(hints: rowHints)
                let intrinsic = hintsView.intrinsicContentSize
                let y = content.bounds.height - paddingY - CGFloat(index + 1) * intrinsic.height
                    - CGFloat(index) * rowSpacing
                hintsView.frame = NSRect(x: paddingX, y: y, width: intrinsic.width, height: intrinsic.height)
                #expect(hintsView.frame.maxX <= content.bounds.width - paddingX)
                content.addSubview(hintsView)
            }

            host.host(root)
            host.expectSnapshot(named: appearance.rawValue, scale: 2)
            host.expectNeverPresented()
        }
    }

    @Test("Result row icons covering file, tile tints and SF Symbols")
    func icons() async throws {
        try await verifyLauncher { appearance in
            let fixture = LauncherFixture(glass: .flat, appearance: appearance)
            fixture.apps.viewRows = [
                ResultItem(
                    id: "calc",
                    title: "Calculator",
                    highlightedIndices: [0, 1, 2, 3],
                    detail: "= 12 × 4",
                    icon: .file("/System/Applications/Calculator.app"),
                    actions: [ResultAction("Copy", .copy("48"))]
                ),
                ResultItem(
                    id: "snippets",
                    title: "Snippets",
                    detail: "3 snippets",
                    subtitle: "addr",
                    icon: .tile("text.quote", .orange),
                    actions: [ResultAction("Open", .openView)]
                ),
                ResultItem(
                    id: "emoji",
                    title: "Emoji",
                    detail: "Unicode picker",
                    icon: .tile("face.smiling.inverse", .yellow),
                    actions: [ResultAction("Open", .openView)]
                ),
                ResultItem(
                    id: "apps",
                    title: "Applications",
                    subtitle: "/Applications",
                    icon: .tile("square.grid.2x2.fill", .blue),
                    actions: [ResultAction("Open", .openApplication(URL(fileURLWithPath: "/Applications")))]
                ),
                ResultItem(
                    id: "clipboard",
                    title: "Clipboard History",
                    detail: "24 items",
                    icon: .tile("doc.on.clipboard.fill", .green),
                    actions: [ResultAction("Open", .openView)]
                ),
                ResultItem(
                    id: "menubar",
                    title: "Menu Bar",
                    subtitle: "Active window",
                    icon: .tile("menubar.rectangle", .indigo),
                    actions: [ResultAction("Run", .custom("run"))]
                ),
                ResultItem(
                    id: "actions",
                    title: "Quick Actions",
                    detail: "Custom tint",
                    icon: .tile("sparkles", .pink),
                    actions: [ResultAction("Run", .custom("run"))]
                ),
                ResultItem(
                    id: "settings",
                    title: "System Settings",
                    subtitle: "Privacy & Security",
                    icon: .symbol("gearshape.fill"),
                    actions: [ResultAction("Open", .open(URL(fileURLWithPath: "/System/Applications/System Settings.app")))]
                ),
            ]
            fixture.model.open(fixture.apps)
            fixture.host.settle()

            #expect(fixture.controller.cardState == .view(preview: false))
            #expect(fixture.shownTitles.count == LauncherViewController.maxVisibleRows)
            return fixture
        }
    }

    // MARK: - Helpers

    private func verifyLauncher(
        filePath: StaticString = #filePath,
        testName: String = #function,
        sourceLocation: SourceLocation = #_sourceLocation,
        build: (NSAppearance.Name) async throws -> LauncherFixture
    ) async throws {
        for appearance in SnapshotAppearance.allCases {
            let fixture = try await build(appearance.appearanceName)
            fixture.host.settle()
            fixture.host.expectSnapshot(
                named: appearance.rawValue,
                scale: 2,
                filePath: filePath,
                testName: testName,
                sourceLocation: sourceLocation
            )
            fixture.host.expectNeverPresented(sourceLocation: sourceLocation)
        }
    }
}
