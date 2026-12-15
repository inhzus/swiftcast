import AppKit
import SwiftCastPluginKit

/// A form subview's fields (`ViewLayout.form`), drawn in the launcher's card: a label above
/// each field and inline errors shown only when needed. One-line fields are 32pt text fields;
/// multi-line fields are 128pt text views. Vertical overflow scrolls inside the view.
///
/// Keys: Tab and ⇧Tab move between fields, ↩ in a one-line field is consumed without advancing
/// or submitting, ↩ in a multi-line field inserts a newline, ⌘↩ submits from any field, Esc
/// cancels. Like the search field's, these arrive only when no input method is composing, so
/// typing CJK works as usual.
@MainActor
final class FormView: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    /// ⌘↩ or `submit()`, with every field's text by field ID.
    var onSubmit: ([String: String]) -> Void = { _ in }
    /// Esc.
    var onCancel: () -> Void = {}
    /// Called when visible errors change the form's preferred height (not during `show(_:)`).
    var onHeightChange: () -> Void = {}

    private static let horizontalPadding: CGFloat = 20
    private static let verticalPadding: CGFloat = 16
    private static let labelHeight: CGFloat = 16
    private static let labelGap: CGFloat = 6
    private static let lineHeight: CGFloat = 32
    private static let multilineHeight: CGFloat = 128
    private static let errorGap: CGFloat = 4
    private static let errorHeight: CGFloat = 16
    private static let rowGap: CGFloat = 14
    private static let messageGap: CGFloat = 10
    private static let messageHeight: CGFloat = 16
    private static let cornerRadius: CGFloat = 8
    private static let font = NSFont.systemFont(ofSize: 13)

    private struct Row {
        let field: FormField
        let label: NSTextField
        let error: NSTextField
        /// The `NSTextField` of a one-line field, or the scroll view around a multi-line one.
        let container: NSView
        /// What takes focus: the text field, or the text view.
        let input: NSView
        /// Rounded backing behind the field.
        let background: NSBox
        /// A multi-line field's placeholder, which a text view doesn't draw.
        let placeholder: NSTextField?
    }

    private let scrollView = NSScrollView()
    private let contentView = FlippedContentView()
    private var rows: [Row] = []
    /// Errors that aren't about one field, below the fields.
    private let messageLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    /// Intrinsic desired body height (excluding footer) based on current fields and visible errors.
    var preferredHeight: CGFloat {
        var height = Self.verticalPadding * 2
        for (index, row) in rows.enumerated() {
            if index > 0 { height += Self.rowGap }
            height += Self.labelHeight + Self.labelGap
            height += row.field.kind == .line ? Self.lineHeight : Self.multilineHeight
            if !row.error.stringValue.isEmpty {
                height += Self.errorGap + Self.errorHeight
            }
        }
        if !messageLabel.stringValue.isEmpty {
            if !rows.isEmpty { height += Self.messageGap }
            height += Self.messageHeight
        }
        return height
    }

    init() {
        super.init(frame: .zero)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = contentView
        addSubview(scrollView)

        Self.styleError(messageLabel)
        messageLabel.isHidden = true
        contentView.addSubview(messageLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Replaces the fields with empty ones for `fields`.
    func show(_ fields: [FormField]) {
        endEditing()
        for row in rows {
            for view in [row.label, row.error, row.container, row.background] {
                view.removeFromSuperview()
            }
        }
        rows = fields.map(makeRow)
        messageLabel.stringValue = ""
        messageLabel.isHidden = true
        // Tab order, for anything that follows the key view loop.
        for (row, next) in zip(rows, rows.dropFirst() + rows.prefix(1)) {
            row.input.nextKeyView = next.input
        }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        needsLayout = true
    }

    /// Every field's text, by field ID.
    var values: [String: String] {
        Dictionary(uniqueKeysWithValues: rows.map { ($0.field.id, Self.text(of: $0.input)) })
    }

    /// Commits any input method composition and lets go of the keys, so no field editor or
    /// marked text outlives the fields it belongs to.
    func endEditing() {
        guard let window, let row = focusedRow else { return }
        if let text = row.input as? NSTextView {
            text.unmarkText()
        } else if let editor = (row.input as? NSTextField)?.currentEditor() as? NSTextView {
            editor.unmarkText()
        }
        if !window.makeFirstResponder(nil) { window.endEditing(for: nil) }
    }

    /// Submits the form (also callable from a mouse button in the footer).
    func submit() {
        if let focused = focusedRow, Self.isComposing(focused.input) { return }
        clearErrors()
        onSubmit(values)
    }

    /// Esc: back out of the form, whether or not a field has the keys.
    func cancel() {
        endEditing()
        onCancel()
    }

    /// Puts the caret in the first field.
    func focusFirstField() {
        guard let first = rows.first else { return }
        window?.makeFirstResponder(first.input)
        scrollRowToVisible(first)
    }

    /// Shows `message` under the field `fieldID` and moves the caret there, or below the
    /// fields when `fieldID` is `nil` or unknown. Clears any earlier error.
    func showError(fieldID: String?, message: String) {
        let oldHeight = preferredHeight
        clearErrors(notify: false)
        let targetRow = rows.first(where: { $0.field.id == fieldID })
        if let row = targetRow {
            row.error.stringValue = message
            row.error.isHidden = message.isEmpty
        } else {
            messageLabel.stringValue = message
            messageLabel.isHidden = message.isEmpty
        }
        if preferredHeight != oldHeight {
            onHeightChange()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let row = targetRow {
            window?.makeFirstResponder(row.input)
            scrollRowToVisible(row)
        } else if !message.isEmpty {
            contentView.scrollToVisible(messageLabel.frame.insetBy(dx: 0, dy: -Self.verticalPadding))
        }
    }

    private func clearErrors(notify: Bool = true) {
        let oldHeight = preferredHeight
        for row in rows where !row.error.stringValue.isEmpty {
            row.error.stringValue = ""
            row.error.isHidden = true
        }
        if !messageLabel.stringValue.isEmpty {
            messageLabel.stringValue = ""
            messageLabel.isHidden = true
        }
        if notify && preferredHeight != oldHeight {
            needsLayout = true
            onHeightChange()
        }
    }

    // MARK: - Building

    private func makeRow(_ field: FormField) -> Row {
        let label = NSTextField(labelWithString: "")
        label.attributedStringValue = Self.makeLabelString(for: field)
        let error = NSTextField(labelWithString: "")
        Self.styleError(error)
        error.isHidden = true
        contentView.addSubview(label)
        contentView.addSubview(error)

        let background = Self.makeFieldBackground()
        contentView.addSubview(background)

        switch field.kind {
        case .line:
            let input = FormTextField()
            input.font = Self.font
            input.textColor = .labelColor
            input.isBordered = false
            input.isBezeled = false
            input.drawsBackground = false
            input.focusRingType = .exterior
            input.placeholderAttributedString = NSAttributedString(
                string: field.placeholder,
                attributes: [
                    .font: Self.font,
                    .foregroundColor: NSColor.placeholderTextColor,
                ])
            input.usesSingleLineMode = true
            input.cell?.isScrollable = true
            input.cell?.wraps = false
            input.delegate = self
            contentView.addSubview(input)
            return Row(field: field, label: label, error: error, container: input, input: input,
                       background: background, placeholder: nil)
        case .multiline:
            let scroll = FormScrollView()
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.focusRingType = .exterior
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            let text = PlaceholderTextView(frame: .zero)
            text.minSize = .zero
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            scroll.documentView = text
            Self.configurePlain(text)
            text.delegate = self
            contentView.addSubview(scroll)

            let placeholder = NSTextField(labelWithString: field.placeholder)
            placeholder.font = Self.font
            placeholder.textColor = .placeholderTextColor
            text.addSubview(placeholder)
            text.placeholder = placeholder
            return Row(field: field, label: label, error: error, container: scroll, input: text,
                       background: background, placeholder: placeholder)
        }
    }

    private static func makeLabelString(for field: FormField) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: field.label,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ])
        if !field.isRequired {
            result.append(NSAttributedString(
                string: " (optional)",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
        }
        return result
    }

    private static func makeFieldBackground() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = cornerRadius
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = NSColor.textBackgroundColor.withAlphaComponent(0.6)
        return box
    }

    /// Plain text, as typed: a snippet should paste back exactly what was entered.
    private static func configurePlain(_ text: NSTextView) {
        text.font = font
        text.textColor = .labelColor
        text.drawsBackground = false
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.isContinuousSpellCheckingEnabled = false
        text.isGrammarCheckingEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.smartInsertDeleteEnabled = false
    }

    private static func styleError(_ label: NSTextField) {
        label.font = .systemFont(ofSize: 11)
        label.textColor = .systemRed
        label.lineBreakMode = .byTruncatingTail
    }

    private static func text(of input: NSView) -> String {
        if let field = input as? NSTextField { return field.stringValue }
        if let text = input as? NSTextView { return text.string }
        return ""
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        if scrollView.frame != bounds {
            scrollView.frame = bounds
        }
        let contentWidth = scrollView.contentSize.width
        let desiredHeight = preferredHeight
        let documentHeight = max(desiredHeight, scrollView.contentSize.height)
        let targetSize = NSSize(width: contentWidth, height: documentHeight)
        if contentView.frame.size != targetSize {
            contentView.setFrameSize(targetSize)
        }

        let width = max(contentWidth - Self.horizontalPadding * 2, 0)
        var y = Self.verticalPadding
        for (index, row) in rows.enumerated() {
            if index > 0 { y += Self.rowGap }
            row.label.frame = NSRect(x: Self.horizontalPadding, y: y, width: width, height: Self.labelHeight)
            y += Self.labelHeight + Self.labelGap

            let height = row.field.kind == .line ? Self.lineHeight : Self.multilineHeight
            let frame = NSRect(x: Self.horizontalPadding, y: y, width: width, height: height)
            row.background.frame = frame
            row.container.frame = frame
            if let placeholder = row.placeholder, let text = row.input as? NSTextView,
               let scroll = row.container as? NSScrollView {
                // At least as tall as the box, so a click anywhere in it puts the caret in.
                let content = scroll.contentSize
                text.minSize = NSSize(width: 0, height: content.height)
                if text.frame.width != content.width || text.frame.height < content.height {
                    text.setFrameSize(NSSize(width: content.width, height: max(text.frame.height, content.height)))
                }
                let inset = text.textContainerInset
                let padding = text.textContainer?.lineFragmentPadding ?? 5
                placeholder.frame = NSRect(x: inset.width + padding, y: inset.height,
                                           width: max(width - (inset.width + padding) * 2, 0), height: 17)
                (text as? PlaceholderTextView)?.updatePlaceholder()
            }
            y += height

            if !row.error.stringValue.isEmpty {
                y += Self.errorGap
                row.error.frame = NSRect(x: Self.horizontalPadding, y: y, width: width, height: Self.errorHeight)
                row.error.isHidden = false
                y += Self.errorHeight
            } else {
                row.error.isHidden = true
            }
        }

        if !messageLabel.stringValue.isEmpty {
            if !rows.isEmpty { y += Self.messageGap }
            messageLabel.frame = NSRect(x: Self.horizontalPadding, y: y, width: width, height: Self.messageHeight)
            messageLabel.isHidden = false
        } else {
            messageLabel.isHidden = true
        }
    }

    private func scrollRowToVisible(_ row: Row) {
        var rect = row.label.frame.union(row.container.frame)
        if !row.error.isHidden {
            rect = rect.union(row.error.frame)
        }
        contentView.scrollToVisible(rect.insetBy(dx: 0, dy: -Self.verticalPadding))
    }

    // MARK: - Keys

    /// ⌘↩, caught as a key equivalent so it works the same in every field, unless an input
    /// method is composing there.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isHidden, Self.isCommandReturn(event), let focused = focusedRow,
              !Self.isComposing(focused.input) else {
            return super.performKeyEquivalent(with: event)
        }
        submit()
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let index = rows.firstIndex(where: { $0.input === control }) else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            return true
        default:
            return handle(selector, at: index)
        }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let index = rows.firstIndex(where: { $0.input === textView }) else { return false }
        return handle(selector, at: index)
    }

    /// Commands every kind of field shares.
    private func handle(_ selector: Selector, at index: Int) -> Bool {
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            focus(index + 1)
        case #selector(NSResponder.insertBacktab(_:)):
            focus(index - 1)
        // A text view turns Esc into `complete:` when nothing handles `cancelOperation:`.
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.complete(_:)):
            cancel()
        case NSSelectorFromString("noop:") where Self.isCommandReturn(NSApp.currentEvent):
            submit()
        default:
            return false
        }
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSView,
              let row = rows.first(where: { $0.input === field }) else { return }
        clearError(for: row)
    }

    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView,
              let row = rows.first(where: { $0.input === text }) else { return }
        (text as? PlaceholderTextView)?.updatePlaceholder()
        clearError(for: row)
    }

    private func clearError(for row: Row) {
        guard !row.error.stringValue.isEmpty else { return }
        let oldHeight = preferredHeight
        row.error.stringValue = ""
        row.error.isHidden = true
        if preferredHeight != oldHeight {
            needsLayout = true
            onHeightChange()
        }
    }

    /// Moves the caret to field `index`, wrapping around.
    private func focus(_ index: Int) {
        guard !rows.isEmpty else { return }
        let wrapped = (index % rows.count + rows.count) % rows.count
        let row = rows[wrapped]
        window?.makeFirstResponder(row.input)
        scrollRowToVisible(row)
    }

    /// The row being edited: a text field's field editor or a text view is first responder.
    private var focusedRow: Row? {
        guard let responder = window?.firstResponder else { return nil }
        return rows.first { row in
            row.input === responder
                || ((responder as? NSTextView)?.delegate as? NSTextField) === row.input
                || ((row.input as? NSTextField)?.currentEditor() === responder)
        }
    }

    private static func isComposing(_ input: NSView) -> Bool {
        if let text = input as? NSTextView { return text.hasMarkedText() }
        if let field = input as? NSTextField, let editor = field.currentEditor() as? NSTextView {
            return editor.hasMarkedText()
        }
        return false
    }

    static func isCommandReturn(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return flags == .command && (event.keyCode == 36 || event.keyCode == 76)  // return, keypad enter
    }
}

/// Flipped document view inside `FormView`'s vertical scroll view.
@MainActor
private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

/// Single-line text field with vertically centered text and an 8pt rounded native focus ring.
@MainActor
private final class FormTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { FormTextFieldCell.self }
        set {}
    }

    override var allowsVibrancy: Bool { false }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

/// Vertically centers single-line text and insets it horizontally to match the rounded container.
private final class FormTextFieldCell: NSTextFieldCell {
    private static let horizontalInset: CGFloat = 10

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let inset = rect.insetBy(dx: Self.horizontalInset, dy: 0)
        let textHeight = cellSize(forBounds: inset).height
        let yOffset = max((inset.height - textHeight) / 2, 0)
        return NSRect(x: inset.origin.x, y: inset.origin.y + yOffset, width: inset.width, height: textHeight)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj,
                   delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj,
                     delegate: delegate, start: selStart, length: selLength)
    }
}

/// Multi-line scroll view with an 8pt rounded native focus ring.
@MainActor
private final class FormScrollView: NSScrollView {
    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

/// A multi-line field's text view, which hides its placeholder as soon as there's any text,
/// including an input method's marked text: composing doesn't post `textDidChange`, so
/// without this the placeholder would sit under the first CJK characters until committed.
@MainActor
private final class PlaceholderTextView: NSTextView {
    weak var placeholder: NSTextField?

    func updatePlaceholder() {
        let hidden = !string.isEmpty || hasMarkedText()
        if placeholder?.isHidden != hidden { placeholder?.isHidden = hidden }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updatePlaceholder()
    }

    override func unmarkText() {
        super.unmarkText()
        updatePlaceholder()
    }

    override func didChangeText() {
        super.didChangeText()
        updatePlaceholder()
    }
}
