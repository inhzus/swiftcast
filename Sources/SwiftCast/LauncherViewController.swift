import AppKit
import SwiftCastCore
import SwiftCastPluginKit

/// The launcher's content, Spotlight-style: a glass search capsule, and below it a glass card
/// with the results, a section heading and key hints.
///
/// Plain AppKit on purpose. Every view is created up front, so typing only changes the
/// content of existing views (see `ResultsListView`). The window never resizes (see
/// `LauncherPanel`); the card fits its content and animates to new sizes with Core Animation.
@MainActor
final class LauncherViewController: NSViewController, NSTextFieldDelegate {
    static let width: CGFloat = 680
    /// Transparent space around the surfaces, for their shadows.
    static let margin: CGFloat = 40
    static let capsuleHeight: CGFloat = 56
    static let cardGap: CGFloat = 8
    static let cardHeaderHeight: CGFloat = 26
    static let cardHintsHeight: CGFloat = 36
    static let formFooterHeight: CGFloat = 44
    static let emptyCardHeight: CGFloat = 64
    static let maxVisibleRows = 8
    /// Width of the list in a plugin's view; the preview takes the rest.
    static let viewListWidth: CGFloat = 270

    static var maxCardHeight: CGFloat {
        cardHeaderHeight + ResultsListView.height(forRows: maxVisibleRows) + cardHintsHeight
    }

    static var windowSize: NSSize {
        NSSize(width: width + margin * 2, height: margin * 2 + capsuleHeight + cardGap + maxCardHeight)
    }

    let model: LauncherViewModel
    let searchField = SearchField()
    /// How the capsule and card draw; `.native` in the app (see `GlassSurface.Style`).
    private let glassStyle: GlassSurface.Style
    /// The event being handled, for keys told apart by their modifiers (⌃⌫, ⌘↩). The app's
    /// `NSApp.currentEvent`; tests, whose synthetic events never set it, supply their own.
    private let currentEvent: @MainActor () -> NSEvent?

    // Views below are internal rather than private only so tests can inspect them.

    /// What the card shows; each state has its own height (see `height(for:)`).
    enum CardState: Equatable {
        case hidden
        case empty
        case results(rows: Int)
        /// A plugin's view, always at full height: the list, beside the selected row's preview
        /// when the rows have previews.
        case view(preview: Bool)
        /// A plugin's view laid out as a grid (`ViewLayout.grid`), at full height.
        case grid
        /// A form subview (`ViewLayout.form`), sized to fit its content up to full height.
        case form
    }
    private(set) var cardState = CardState.hidden
    private(set) var cardHeight: CGFloat = 0
    /// What the heading, notice and hints currently show; see `selectionChanged(animated:)`.
    private struct Footer: Equatable {
        var label: String
        var hints: [Hint]
        var notice: String
        /// The notice asks to confirm a deletion, so it's drawn in red.
        var isWarning: Bool
    }
    private var lastFooter: Footer?
    /// The plugin view (plugin ID and subview ID) the field and card are set up for, so they
    /// change only on entering or leaving one.
    private var shownViewID: String?
    /// Keys for a row's actions, in order.
    private static let actionKeys = ["↩", "⌘↩"]
    /// The key for a row's destructive action (`ResultAction.isDestructive`), pressed twice.
    private static let destructiveKey = "⌃⌫"

    /// Whether the panel is on screen, so changes animate. Off while it's prepared for showing.
    private var isPresented = false
    /// Bumped on every show, so a fade-out that finishes after a reopen doesn't hide the panel.
    private var presentation = 0

    let resultsList: ResultsListView
    let resultsGrid = ResultsGridView()
    let gridScrollView = NSScrollView()
    /// The selected cell's name, left of the key hints, in a grid view.
    let gridDetailLabel = NSTextField(labelWithString: "")
    /// Left of the key hints: what a second ⌃⌫ will do, or the model's notice.
    let noticeLabel = NSTextField(labelWithString: "")
    let formView = FormView()
    private let formFooter = NSView()
    private let formFooterSeparator = NSBox()
    private let formLeftHints = KeyHintsView(hints: [("⇥", "Next")])
    private let formRightHints = KeyHintsView(hints: [("esc", "Back")])
    let formSaveButton = NSButton(title: "Save ⌘↩", target: nil, action: nil)
    /// The form's heading, in the capsule in place of the search field.
    let formTitleLabel = NSTextField(labelWithString: "")
    /// The capsule's leading icon: a magnifier for search, a pencil on a form.
    let capsuleIcon = NSImageView()
    static let searchIcon = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")!
    static let formIcon = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "Form")!
    private(set) var card = NSView()
    private var cardContent = NSView()
    private let cardBody = NSView()
    let scrollView = NSScrollView()
    let emptyLabel = NSTextField(labelWithString: "No results")
    let previewView = PreviewView()
    /// The preview's selectable text, which the panel hands keys back from (see `LauncherPanel`).
    var previewTextView: NSView { previewView.textView }
    private let previewDivider = NSBox()
    let sectionLabel = NSTextField(labelWithString: "")
    let hintsView = KeyHintsView(hints: [])
    let clearButton = NSButton(
        image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear search")!,
        target: nil,
        action: nil
    )

    /// `glass` and `currentEvent` are for tests; the app passes neither.
    init(
        model: LauncherViewModel,
        glass: GlassSurface.Style = .native,
        currentEvent: @escaping @MainActor () -> NSEvent? = { NSApp.currentEvent }
    ) {
        self.model = model
        glassStyle = glass
        self.currentEvent = currentEvent
        resultsList = ResultsListView(capacity: model.itemLimit)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private static var capsuleFrame: NSRect {
        NSRect(x: margin, y: windowSize.height - margin - capsuleHeight, width: width, height: capsuleHeight)
    }

    private func height(for state: CardState) -> CGFloat {
        switch state {
        case .hidden: 0
        case .empty: Self.emptyCardHeight
        case .results(let rows):
            Self.cardHeaderHeight + ResultsListView.height(forRows: min(rows, Self.maxVisibleRows)) + Self.cardHintsHeight
        case .view, .grid: Self.maxCardHeight
        case .form:
            min(max(formView.preferredHeight, 0) + Self.formFooterHeight, Self.maxCardHeight)
        }
    }

    /// The card's frame for `height`, hanging below the capsule.
    private static func cardFrame(height: CGFloat) -> NSRect {
        NSRect(x: margin, y: capsuleFrame.minY - cardGap - height, width: width, height: height)
    }

    override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.windowSize))
        root.wantsLayer = true

        let (container, surfaces) = GlassSurface.container(style: glassStyle)
        container.frame = root.bounds
        container.autoresizingMask = [.width, .height]
        root.addSubview(container)

        let (capsule, capsuleContent) = GlassSurface.make(
            cornerRadius: Self.capsuleHeight / 2,
            content: DragHandleView(),
            style: glassStyle
        )
        capsule.frame = Self.capsuleFrame
        surfaces.addSubview(capsule)
        setUpCapsule(capsuleContent)

        let (card, cardContent) = GlassSurface.make(cornerRadius: 22, style: glassStyle)
        card.wantsLayer = true
        card.isHidden = true
        surfaces.addSubview(card)
        self.card = card
        self.cardContent = cardContent
        setUpCard()

        view = root
        model.onResultsChange = { [unowned self] in resultsChanged() }
        model.onSelectionChange = { [unowned self] in selectionChanged(animated: true) }
        model.onNoticeChange = { [unowned self] in selectionChanged(animated: false) }
        resultsChanged()
    }

    private func setUpCapsule(_ content: NSView) {
        let icon = capsuleIcon
        icon.image = Self.searchIcon
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor

        searchField.delegate = self
        searchField.onQueryChange = { [unowned self] query in
            if model.query != query { model.userEdited(query) }
        }

        clearButton.isBordered = false
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        clearButton.target = self
        clearButton.action = #selector(clearQuery)
        clearButton.toolTip = "Clear search"
        clearButton.isHidden = true

        // The capsule never changes size, so these frames are set once.
        let height = Self.capsuleHeight
        icon.frame = NSRect(x: 20, y: (height - 24) / 2, width: 24, height: 24)
        clearButton.frame = NSRect(x: Self.width - 40, y: (height - 20) / 2, width: 20, height: 20)
        searchField.frame = NSRect(x: 54, y: (height - 32) / 2, width: Self.width - 54 - 48, height: 32)
        formTitleLabel.font = .systemFont(ofSize: 24)
        formTitleLabel.textColor = .secondaryLabelColor
        formTitleLabel.lineBreakMode = .byTruncatingTail
        formTitleLabel.isHidden = true
        formTitleLabel.frame = NSRect(x: 56, y: (height - 30) / 2, width: Self.width - 56 - 48, height: 30)
        for view in [icon, searchField, formTitleLabel, clearButton] as [NSView] {
            content.addSubview(view)
        }
    }

    private func setUpCard() {
        resultsList.frame = NSRect(x: 0, y: 0, width: Self.width, height: 0)
        resultsList.onClick = { [unowned self] index in
            guard model.items.indices.contains(index) else { return }
            model.selection = index
            model.performPrimary()
        }
        resultsList.onHover = { [unowned self] index in
            if model.items.indices.contains(index) { model.selection = index }
        }

        scrollView.documentView = resultsList
        resultsGrid.frame = NSRect(x: 0, y: 0, width: Self.width, height: 0)
        resultsGrid.onClick = resultsList.onClick
        resultsGrid.onHover = resultsList.onHover
        gridScrollView.documentView = resultsGrid
        for scroll in [scrollView, gridScrollView] {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
        }
        gridDetailLabel.font = .systemFont(ofSize: 12)
        gridDetailLabel.textColor = .secondaryLabelColor
        gridDetailLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        noticeLabel.textColor = .secondaryLabelColor
        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.isHidden = true

        formView.isHidden = true
        formView.onSubmit = { [unowned self] values in
            guard let outcome = model.submitForm(values),
                  case .invalid(let fieldID, let message) = outcome else { return }
            formView.showError(fieldID: fieldID, message: message)
        }
        formView.onCancel = { [unowned self] in model.closeView() }
        formView.onHeightChange = { [unowned self] in
            guard cardState == .form else { return }
            setCardState(.form)
        }

        formFooter.isHidden = true
        formFooterSeparator.boxType = .separator
        formSaveButton.bezelStyle = .rounded
        formSaveButton.bezelColor = .controlAccentColor
        formSaveButton.controlSize = .regular
        formSaveButton.keyEquivalent = ""
        formSaveButton.target = self
        formSaveButton.action = #selector(submitForm)
        formSaveButton.sizeToFit()
        for view in [formFooterSeparator, formLeftHints, formRightHints, formSaveButton] as [NSView] {
            formFooter.addSubview(view)
        }
        layOutFormFooter()

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        sectionLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        sectionLabel.textColor = .secondaryLabelColor

        // The body is laid out at the card's target size and pinned to its top, so while the
        // card animates to a new height its content is revealed or clipped, never stretched.
        cardBody.autoresizingMask = [.width, .minYMargin]
        previewDivider.boxType = .separator
        for view in [sectionLabel, scrollView, gridScrollView, previewDivider, previewView, emptyLabel, hintsView,
                     gridDetailLabel, noticeLabel, formView, formFooter] as [NSView] {
            cardBody.addSubview(view)
        }
        cardContent.addSubview(cardBody)
    }

    /// Lays out the card's content for `state`, at its final height.
    private func layOutCardBody(for state: CardState) {
        let width = Self.width
        let height = self.height(for: state)
        cardBody.frame = NSRect(x: 0, y: cardContent.bounds.height - height, width: width, height: height)

        let (isView, hasPreview) = if case .view(let preview) = state { (true, preview) } else { (false, false) }
        let isGrid = state == .grid
        let isForm = state == .form
        let isResults = if case .results = state { true } else { isView }
        // A form's title is already in the capsule, so it has no section heading.
        sectionLabel.isHidden = !(isResults || isGrid)
        scrollView.isHidden = !isResults
        gridScrollView.isHidden = !isGrid
        formView.isHidden = !isForm
        formFooter.isHidden = !isForm
        hintsView.isHidden = !(isResults || isGrid)
        updateNoticeVisibility()
        previewView.isHidden = !hasPreview
        previewDivider.isHidden = !hasPreview
        emptyLabel.isHidden = state != .empty

        sectionLabel.frame = NSRect(x: 20, y: height - 21, width: 300, height: 15)
        let bodyHeight = max(height - Self.cardHeaderHeight - Self.cardHintsHeight, 0)
        let listWidth = hasPreview ? Self.viewListWidth : width
        scrollView.frame = NSRect(x: 0, y: Self.cardHintsHeight, width: listWidth, height: bodyHeight)
        gridScrollView.frame = NSRect(x: 0, y: Self.cardHintsHeight, width: width, height: bodyHeight)
        formView.frame = NSRect(x: 0, y: Self.formFooterHeight, width: width, height: max(height - Self.formFooterHeight, 0))
        formFooter.frame = NSRect(x: 0, y: 0, width: width, height: Self.formFooterHeight)
        previewDivider.frame = NSRect(x: listWidth, y: Self.cardHintsHeight + 8, width: 1, height: max(bodyHeight - 16, 0))
        previewView.frame = NSRect(
            x: listWidth + 1, y: Self.cardHintsHeight, width: width - listWidth - 1, height: bodyHeight)
        layOutHints()
        emptyLabel.frame = NSRect(x: 0, y: (height - 18) / 2, width: width, height: 18)

        let documentWidth = scrollView.contentSize.width
        if resultsList.frame.width != documentWidth {
            resultsList.setFrameSize(NSSize(width: documentWidth, height: resultsList.frame.height))
        }
        let gridWidth = gridScrollView.contentSize.width
        if resultsGrid.frame.width != gridWidth {
            resultsGrid.setFrameSize(NSSize(width: gridWidth, height: resultsGrid.frame.height))
        }
    }

    private func layOutHints() {
        let size = hintsView.intrinsicContentSize
        hintsView.frame = NSRect(
            x: Self.width - 20 - size.width,
            y: (Self.cardHintsHeight - size.height) / 2,
            width: size.width,
            height: size.height
        )
        gridDetailLabel.frame = NSRect(
            x: 20, y: (Self.cardHintsHeight - 16) / 2, width: max(hintsView.frame.minX - 32, 0), height: 16)
        noticeLabel.frame = gridDetailLabel.frame
    }

    private func layOutFormFooter() {
        let footerHeight = Self.formFooterHeight
        formFooterSeparator.frame = NSRect(x: 0, y: footerHeight - 1, width: Self.width, height: 1)

        let leftSize = formLeftHints.intrinsicContentSize
        formLeftHints.frame = NSRect(
            x: 20,
            y: (footerHeight - leftSize.height) / 2,
            width: leftSize.width,
            height: leftSize.height
        )

        let saveSize = formSaveButton.fittingSize
        formSaveButton.frame = NSRect(
            x: Self.width - 20 - saveSize.width,
            y: (footerHeight - saveSize.height) / 2,
            width: saveSize.width,
            height: saveSize.height
        )

        let rightSize = formRightHints.intrinsicContentSize
        formRightHints.frame = NSRect(
            x: formSaveButton.frame.minX - 14 - rightSize.width,
            y: (footerHeight - rightSize.height) / 2,
            width: rightSize.width,
            height: rightSize.height
        )
    }

    @objc private func submitForm() {
        formView.submit()
    }

    /// The notice takes the place of a grid's detail line while there is one.
    private func updateNoticeVisibility() {
        let hasFooter = switch cardState {
        case .results, .view, .grid: true
        case .hidden, .empty, .form: false
        }
        let hasNotice = !noticeLabel.stringValue.isEmpty
        noticeLabel.isHidden = !hasFooter || !hasNotice
        gridDetailLabel.isHidden = cardState != .grid || hasNotice
    }

    /// Whether the open plugin view is a grid.
    private var isGrid: Bool {
        model.openLayout == .grid
    }

    /// Whether the open plugin view is a form.
    private var isForm: Bool {
        model.formFields != nil
    }

    /// Moves the card to `state`: fading it in or out, or animating its height.
    private func setCardState(_ state: CardState) {
        let old = cardState
        let targetHeight = height(for: state)
        guard state != old || targetHeight != cardHeight else { return }
        cardState = state
        cardHeight = targetHeight
        let animated = isPresented
        card.layer?.removeAllAnimations()

        guard state != .hidden else {
            guard animated else {
                card.isHidden = true
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                card.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                // Animation completions run on the main thread.
                MainActor.assumeIsolated {
                    guard let self, self.cardState == .hidden else { return }
                    self.card.isHidden = true
                    self.card.alphaValue = 1
                }
            }
            return
        }

        let target = Self.cardFrame(height: targetHeight)
        if old == .hidden || card.isHidden {
            // Appear: slide down a little from under the capsule while fading in.
            card.frame = target
            layOutCardBody(for: state)
            card.isHidden = false
            guard animated else {
                card.alphaValue = 1
                return
            }
            card.alphaValue = 0
            card.frame = target.offsetBy(dx: 0, dy: 6)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                card.animator().alphaValue = 1
                card.animator().frame = target
            }
            return
        }

        card.alphaValue = 1
        layOutCardBody(for: state)
        guard animated else {
            card.frame = target
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.animator().frame = target
        }
    }

    // MARK: - Showing and hiding

    /// Fades and scales the content in. Call right after the panel is ordered front.
    func animateIn() {
        presentation += 1
        isPresented = true
        guard let layer = view.layer else { return }
        layer.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: Self.scaleTransform(0.98))
        scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = 0.15
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "present")
    }

    /// Fades the content out, then calls `completion` unless the panel was shown again meanwhile.
    func animateOut(completion: @escaping () -> Void) {
        isPresented = false
        let current = presentation
        guard let layer = view.layer else { return completion() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.presentation == current else { return }
                layer.removeAnimation(forKey: "dismiss")
                completion()
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.1
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "dismiss")
        CATransaction.commit()
    }

    /// Scales by `factor` around the top center of the capsule.
    private static func scaleTransform(_ factor: CGFloat) -> CATransform3D {
        let anchor = CGPoint(x: windowSize.width / 2, y: capsuleFrame.maxY)
        var transform = CATransform3DMakeTranslation(anchor.x, anchor.y, 0)
        transform = CATransform3DScale(transform, factor, factor, 1)
        return CATransform3DTranslate(transform, -anchor.x, -anchor.y, 0)
    }

    /// Exercises the typing path once (focus, insert text, search, fill rows) so its one-time
    /// setup happens before the user's first key. `prepareForShow(restoring:)` clears it afterward.
    func prewarm() {
        view.window?.makeFirstResponder(searchField)
        (searchField.currentEditor() as? NSTextView)?.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Called once the panel is ordered out: lets go of cached preview images.
    func panelDidHide() {
        previewView.purgeCache()
    }

    /// Readies the panel to be ordered front: either clears the search, or (`restoring`) keeps
    /// the last one with its text selected, so typing replaces it.
    func prepareForShow(restoring: Bool) {
        isPresented = false
        if restoring && !model.query.isEmpty {
            model.restore()
            if searchField.currentEditor() == nil {
                view.window?.makeFirstResponder(searchField)  // selects all on its own
            } else {
                searchField.currentEditor()?.selectAll(nil)
            }
            return
        }
        searchField.stringValue = ""
        model.reset()
        // Usually the field is still being edited from last time; re-focusing it would tear
        // down and rebuild its field editor.
        if searchField.currentEditor() == nil {
            PerfLog.measure("focus") { _ = view.window?.makeFirstResponder(searchField) }
        }
    }

    // MARK: - Model → view

    /// Identifies the open view or subview, or `nil` in the search.
    private var openViewKey: String? {
        model.openView.map { "\($0.id)/\(model.openViewID ?? "")" }
    }

    private func resultsChanged() {
        let enteringForm = shownViewID != openViewKey && isForm
        if shownViewID != openViewKey { viewChanged() }
        // Empty results only hide the list, leaving its rows as they are, so the next query
        // changes as few rows as possible.
        if !model.items.isEmpty {
            PerfLog.measure("reload") {
                if isGrid {
                    resultsGrid.update(model.items.map(\.result))
                } else {
                    resultsList.update(model.items.map { ResultsListView.Row(result: $0.result, shortcut: model.shortcut(for: $0)) })
                }
            }
        }
        let hasQuery = !model.query.isEmpty
        if clearButton.isHidden == hasQuery {
            clearButton.isHidden = !hasQuery
        }
        let state: CardState = if isForm {
            .form
        } else if model.openView != nil {
            model.items.isEmpty ? .empty : isGrid ? .grid : .view(preview: model.items.contains { $0.result.preview != nil })
        } else if !model.items.isEmpty {
            .results(rows: model.items.count)
        } else {
            hasQuery ? .empty : .hidden
        }
        if state == .empty {
            // Asked each time, since the plugin's reason (its storage failing, say) can change.
            let message = model.openView.map { $0.emptyViewMessage(for: model.openViewID) ?? "Nothing here yet" }
                ?? "No results"
            if emptyLabel.stringValue != message { emptyLabel.stringValue = message }
        }
        setCardState(state)
        if enteringForm {
            // The form takes the keys once it's on screen; the capsule shows its heading.
            (view.window as? LauncherPanel)?.formView = formView
            formView.focusFirstField()
            searchField.isHidden = true
            formTitleLabel.isHidden = false
            capsuleIcon.image = Self.formIcon
        }
        selectionChanged(animated: false)
    }

    /// Entering or leaving a plugin's view or subview: the field shows the view's (empty)
    /// search and placeholder, or a form replaces it, and leaving a form gives the field back
    /// the keys.
    private func viewChanged() {
        shownViewID = openViewKey
        searchField.stringValue = model.query
        searchField.placeholderString = model.openTitle.map { "Search \($0)…" } ?? SearchField.defaultPlaceholder
        if let fields = model.formFields {
            formView.show(fields)
            formTitleLabel.stringValue = model.openTitle ?? ""
        } else if searchField.isHidden {
            // Ends the form's editing (committing any composition) before its fields go.
            formView.show([])  // drops the draft
            (view.window as? LauncherPanel)?.formView = nil
            formTitleLabel.isHidden = true
            capsuleIcon.image = Self.searchIcon
            searchField.isHidden = false
            view.window?.makeFirstResponder(searchField)
        }
    }

    private struct Hint: Equatable {
        var keys: String
        var action: String
    }

    /// Moves the highlight, and sets the heading, notice and hints for the selected row's
    /// plugin and actions, and the preview in a plugin's view. Only touches them when they
    /// change, since even an identical `stringValue` redraws its label.
    private func selectionChanged(animated: Bool) {
        if isForm { return }
        let index = model.items.indices.contains(model.selection) ? model.selection : nil
        guard let item = model.selectedItem else {
            resultsList.select(nil, animated: false)
            resultsGrid.select(nil, animated: false)
            return
        }
        if isGrid, let view = model.openView {
            resultsGrid.select(index, animated: animated && isPresented)
            let detail = view.previewDetail(for: item.result) ?? ""
            if gridDetailLabel.stringValue != detail { gridDetailLabel.stringValue = detail }
        } else {
            resultsList.select(index, animated: animated && isPresented)
            if let view = model.openView {
                previewView.show(item.result.preview, detail: view.previewDetail(for: item.result))
            }
        }
        let label = model.openTitle ?? model.plugin(for: item)?.sectionTitle ?? ""
        var hints = zip(Self.actionKeys, item.result.actions)
            .filter { !$0.1.isDestructive }
            .map { Hint(keys: $0, action: $1.title) }
        var notice = model.notice ?? ""
        let pending = model.pendingDeletion == item
        if let destructive = item.result.actions.first(where: \.isDestructive) {
            hints.append(Hint(keys: Self.destructiveKey, action: pending ? "Confirm" : destructive.title))
            if pending { notice = "Press \(Self.destructiveKey) again to \(destructive.title.lowercased())" }
        }
        hints.append(Hint(keys: "esc", action: model.openView != nil ? "Back" : "Close"))
        showFooter(Footer(label: label, hints: hints, notice: notice, isWarning: pending))
    }

    private func showFooter(_ footer: Footer) {
        guard footer != lastFooter else { return }
        lastFooter = footer
        sectionLabel.stringValue = footer.label
        noticeLabel.stringValue = footer.notice
        noticeLabel.textColor = footer.isWarning ? .systemRed : .secondaryLabelColor
        hintsView.hints = footer.hints.map { ($0.keys, $0.action) }
        layOutHints()
        updateNoticeVisibility()
    }

    @objc private func clearQuery() {
        searchField.stringValue = ""
        model.userEdited("")  // also ends history browsing, so ↑ starts again from the newest
        if searchField.currentEditor() == nil {
            view.window?.makeFirstResponder(searchField)
        }
    }

    // MARK: - NSTextFieldDelegate

    // While an input method is composing, it consumes ↩/↑/↓/Esc itself, so these
    // commands only arrive when the text is plain.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // ⌃⌫ arrives as `deleteBackwardByDecomposingPreviousCharacter:`, so it's recognized by
        // its key: on a row with a destructive action it never edits the query or closes the
        // view. Elsewhere it edits the query as usual.
        if Self.isControlDelete(currentEvent()), model.performDestructive() {
            return true
        }
        if isGrid, let delta = gridStep(for: selector) {
            model.moveSelection(by: delta)
            return true
        }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            showHistoryText(model.moveDown())
        case #selector(NSResponder.moveUp(_:)):
            showHistoryText(model.moveUp())
        case #selector(NSResponder.insertNewline(_:)):
            model.performPrimary()
        case #selector(NSResponder.cancelOperation(_:)):
            if model.openView != nil { model.closeView() } else { model.onDismiss() }
        case #selector(NSResponder.deleteBackward(_:)) where model.openView != nil && textView.string.isEmpty:
            model.closeView()
        case NSSelectorFromString("noop:") where Self.isCommandReturn(currentEvent()):
            model.performSecondary()
        default:
            return false
        }
        return true
    }

    /// How far an arrow key moves the selection in a grid: a cell across, or a row up or down.
    private func gridStep(for selector: Selector) -> Int? {
        switch selector {
        case #selector(NSResponder.moveLeft(_:)): -1
        case #selector(NSResponder.moveRight(_:)): 1
        case #selector(NSResponder.moveUp(_:)): -resultsGrid.columns
        case #selector(NSResponder.moveDown(_:)): resultsGrid.columns
        default: nil
        }
    }

    /// Puts a search recalled from history in the field, caret at the end.
    private func showHistoryText(_ text: String?) {
        guard let text else { return }
        searchField.stringValue = text
        searchField.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    private static func isCommandReturn(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return event.modifierFlags.contains(.command)
            && (event.keyCode == 36 || event.keyCode == 76) // return, keypad enter
    }

    /// ⌃⌫: delete (backspace) with Control and no other modifier.
    static func isControlDelete(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode == 51 else { return false }  // kVK_Delete
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return flags == .control
    }
}

/// Keyboard hints drawn as key caps followed by their action, e.g. [↩] Open.
/// Drawn in one pass, with no subviews.
final class KeyHintsView: NSView {
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let capHeight: CGFloat = 18
    private static let capPadding: CGFloat = 5
    private static let gap: CGFloat = 5
    private static let spacing: CGFloat = 14

    var hints: [(keys: String, action: String)] {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    init(hints: [(keys: String, action: String)]) {
        self.hints = hints
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var intrinsicContentSize: NSSize {
        let width = hints.enumerated().reduce(CGFloat(0)) { total, item in
            total + (item.offset > 0 ? Self.spacing : 0) + Self.width(of: item.element)
        }
        return NSSize(width: ceil(width), height: Self.capHeight)
    }

    private static func width(of hint: (keys: String, action: String)) -> CGFloat {
        capWidth(hint.keys) + gap + ceil(hint.action.size(withAttributes: [.font: font]).width)
    }

    private static func capWidth(_ keys: String) -> CGFloat {
        max(ceil(keys.size(withAttributes: [.font: font]).width) + capPadding * 2, capHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let keyAttributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor]
        let actionAttributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor]
        let textHeight = ("A" as NSString).size(withAttributes: keyAttributes).height
        let textY = (bounds.height - textHeight) / 2
        var x: CGFloat = 0
        for hint in hints {
            let capWidth = Self.capWidth(hint.keys)
            let cap = NSRect(x: x, y: (bounds.height - Self.capHeight) / 2, width: capWidth, height: Self.capHeight)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
            let keysWidth = hint.keys.size(withAttributes: keyAttributes).width
            hint.keys.draw(at: NSPoint(x: cap.midX - keysWidth / 2, y: textY), withAttributes: keyAttributes)
            x = cap.maxX + Self.gap
            hint.action.draw(at: NSPoint(x: x, y: textY), withAttributes: actionAttributes)
            x += ceil(hint.action.size(withAttributes: actionAttributes).width) + Self.spacing
        }
    }
}

/// The selected row's preview in a plugin's view: text in a scrollable, selectable view, or an
/// image scaled to fit, with a grey detail line below.
///
/// Images are shrunk to the preview's size off the main thread and kept, since copied
/// screenshots can be megabytes, and decoding one at full size stalls each selection move.
/// The cache is limited by decoded bytes and emptied when the panel hides: Core Animation
/// keeps its own same-size copy of each image it has shown for as long as the image lives, so
/// 50 kept thumbnails held ~140 MB while the panel sat hidden.
final class PreviewView: NSView {
    private static let padding: CGFloat = 16
    private static let detailHeight: CGFloat = 16
    private let images: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 16 << 20  // decoded bytes: roughly 8–12 thumbnails
        return cache
    }()

    // Internal rather than private only so tests can inspect them.
    let textScroll = NSTextView.scrollableTextView()
    let imageView = NSImageView()
    let detailLabel = NSTextField(labelWithString: "")
    private(set) var shown: ResultPreview?
    /// The latest image decode, which tests await; the app never does.
    private(set) var imageLoad: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        let text = textView
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textColor = .labelColor
        text.textContainerInset = .zero
        textScroll.drawsBackground = false
        textScroll.autohidesScrollers = true
        imageView.imageScaling = .scaleProportionallyDown
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        for view in [textScroll, imageView, detailLabel] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    var textView: NSTextView { textScroll.documentView as! NSTextView }

    func show(_ preview: ResultPreview?, detail: String?) {
        detailLabel.stringValue = detail ?? ""
        guard preview != shown else { return }
        shown = preview
        switch preview {
        case .text(let string):
            textView.string = string
            textView.scrollToBeginningOfDocument(nil)
            imageView.image = nil
        case .image(let url):
            showImage(at: url)
            textView.string = ""
        case nil:
            imageView.image = nil
            textView.string = ""
        }
        textScroll.isHidden = if case .text = preview { false } else { true }
        imageView.isHidden = if case .image = preview { false } else { true }
    }

    /// Drops cached images. The one shown stays in the image view, so a quick reopen still
    /// shows it at once.
    func purgeCache() {
        images.removeAllObjects()
    }

    private func showImage(at url: URL) {
        if let image = images.object(forKey: url as NSURL) {
            imageView.image = image
            return
        }
        imageView.image = nil
        let scale = window?.backingScaleFactor ?? 2
        let maxPixels = Int(max(bounds.width, bounds.height, 400) * scale)
        imageLoad = Task { [weak self] in
            let thumbnail = await Task.detached(priority: .userInitiated) {
                Self.thumbnail(of: url, maxPixels: maxPixels)
            }.value
            guard let self, let thumbnail else { return }
            let image = NSImage(cgImage: thumbnail, size: NSSize(
                width: CGFloat(thumbnail.width) / scale, height: CGFloat(thumbnail.height) / scale))
            images.setObject(image, forKey: url as NSURL, cost: thumbnail.bytesPerRow * thumbnail.height)
            // The selection may have moved on while it was decoding.
            guard shown == .image(url) else { return }
            imageView.image = image
        }
    }

    /// The image at `url`, decoded at most `maxPixels` on its longer side.
    nonisolated private static func thumbnail(of url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    override func layout() {
        super.layout()
        let padding = Self.padding
        let content = NSRect(
            x: padding,
            y: padding + Self.detailHeight + 6,
            width: max(bounds.width - padding * 2, 0),
            height: max(bounds.height - padding * 2 - Self.detailHeight - 6, 0)
        )
        textScroll.frame = content
        imageView.frame = content
        detailLabel.frame = NSRect(x: padding, y: padding, width: content.width, height: Self.detailHeight)
    }
}
