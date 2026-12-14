import AppKit
import SwiftCastPluginKit

/// A form subview's fields (`ViewLayout.form`), drawn in the launcher's card: a label above
/// each field and room for an error below it. One-line fields are text fields; a multi-line
/// field is a text view and takes the height the others leave.
///
/// Keys: Tab and ⇧Tab move between fields, ↩ in a one-line field moves to the next one (and
/// submits from the last), ⌘↩ submits from any field, Esc cancels. Like the search field's,
/// these arrive only when no input method is composing, so typing CJK works as usual.
@MainActor
final class FormView: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    /// ⌘↩, or ↩ in the last field, with every field's text by field ID.
    var onSubmit: ([String: String]) -> Void = { _ in }
    /// Esc.
    var onCancel: () -> Void = {}

    private static let padding: CGFloat = 20
    private static let labelHeight: CGFloat = 16
    private static let labelGap: CGFloat = 4
    private static let lineHeight: CGFloat = 24
    private static let errorHeight: CGFloat = 16
    private static let rowGap: CGFloat = 6
    private static let messageHeight: CGFloat = 16
    private static let minMultilineHeight: CGFloat = 48
    private static let font = NSFont.systemFont(ofSize: 13)

    private struct Row {
        let field: FormField
        let label: NSTextField
        let error: NSTextField
        /// The `NSTextField` of a one-line field, or the scroll view around a multi-line one.
        let container: NSView
        /// What takes focus: the text field, or the text view.
        let input: NSView
        /// A multi-line field's backing and placeholder, which a text view doesn't draw.
        let background: NSBox?
        let placeholder: NSTextField?
    }

    private var rows: [Row] = []
    /// Errors that aren't about one field, below the fields.
    private let messageLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        Self.styleError(messageLabel)
        addSubview(messageLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Replaces the fields with empty ones for `fields`.
    func show(_ fields: [FormField]) {
        endEditing()
        for row in rows {
            let views: [NSView?] = [row.label, row.error, row.container, row.background]
            for view in views { view?.removeFromSuperview() }
        }
        rows = fields.map(makeRow)
        messageLabel.stringValue = ""
        // Tab order, for anything that follows the key view loop.
        for (row, next) in zip(rows, rows.dropFirst() + rows.prefix(1)) {
            row.input.nextKeyView = next.input
        }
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

    /// Esc: back out of the form, whether or not a field has the keys.
    func cancel() {
        endEditing()
        onCancel()
    }

    /// Puts the caret in the first field.
    func focusFirstField() {
        guard let first = rows.first else { return }
        window?.makeFirstResponder(first.input)
    }

    /// Shows `message` under the field `fieldID` and moves the caret there, or below the
    /// fields when `fieldID` is `nil` or unknown. Clears any earlier error.
    func showError(fieldID: String?, message: String) {
        clearErrors()
        if let row = rows.first(where: { $0.field.id == fieldID }) {
            row.error.stringValue = message
            window?.makeFirstResponder(row.input)
        } else {
            messageLabel.stringValue = message
        }
    }

    private func clearErrors() {
        for row in rows where !row.error.stringValue.isEmpty { row.error.stringValue = "" }
        if !messageLabel.stringValue.isEmpty { messageLabel.stringValue = "" }
    }

    // MARK: - Building

    private func makeRow(_ field: FormField) -> Row {
        let label = NSTextField(labelWithString: field.isRequired ? field.label : "\(field.label) (optional)")
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        let error = NSTextField(labelWithString: "")
        Self.styleError(error)
        addSubview(label)
        addSubview(error)

        switch field.kind {
        case .line:
            let input = NSTextField()
            input.font = Self.font
            input.bezelStyle = .roundedBezel
            input.placeholderString = field.placeholder
            input.usesSingleLineMode = true
            input.cell?.isScrollable = true
            input.cell?.wraps = false
            input.delegate = self
            addSubview(input)
            return Row(field: field, label: label, error: error, container: input, input: input,
                       background: nil, placeholder: nil)
        case .multiline:
            let background = NSBox()
            background.boxType = .custom
            background.cornerRadius = 6
            background.borderWidth = 1
            background.borderColor = .separatorColor
            background.fillColor = NSColor.textBackgroundColor.withAlphaComponent(0.6)
            addSubview(background)

            let scroll = NSScrollView()
            scroll.drawsBackground = false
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
            addSubview(scroll)

            let placeholder = NSTextField(labelWithString: field.placeholder)
            placeholder.font = Self.font
            placeholder.textColor = .placeholderTextColor
            text.addSubview(placeholder)
            text.placeholder = placeholder
            return Row(field: field, label: label, error: error, container: scroll, input: text,
                       background: background, placeholder: placeholder)
        }
    }

    /// Plain text, as typed: a snippet should paste back exactly what was entered.
    private static func configurePlain(_ text: NSTextView) {
        text.font = font
        text.textColor = .labelColor
        text.drawsBackground = false
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.textContainerInset = NSSize(width: 4, height: 5)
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
        let width = max(bounds.width - Self.padding * 2, 0)
        let fixed = rows.reduce(CGFloat(0)) { total, row in
            total + Self.labelHeight + Self.labelGap + Self.errorHeight + Self.rowGap
                + (row.field.kind == .line ? Self.lineHeight : 0)
        }
        let multilineCount = CGFloat(rows.filter { $0.field.kind == .multiline }.count)
        let spare = bounds.height - Self.padding * 2 - Self.messageHeight - fixed
        let multilineHeight = multilineCount > 0 ? max(spare / multilineCount, Self.minMultilineHeight) : 0

        var y = Self.padding
        for row in rows {
            row.label.frame = NSRect(x: Self.padding, y: y, width: width, height: Self.labelHeight)
            y += Self.labelHeight + Self.labelGap
            let height = row.field.kind == .line ? Self.lineHeight : multilineHeight
            let frame = NSRect(x: Self.padding, y: y, width: width, height: height)
            row.container.frame = frame
            row.background?.frame = frame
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
            row.error.frame = NSRect(x: Self.padding, y: y + 1, width: width, height: Self.errorHeight)
            y += Self.errorHeight + Self.rowGap
        }
        messageLabel.frame = NSRect(x: Self.padding, y: y, width: width, height: Self.messageHeight)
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
            if index == rows.count - 1 { submit() } else { focus(index + 1) }
        default:
            return handle(selector, at: index)
        }
        return true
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
        if !row.error.stringValue.isEmpty { row.error.stringValue = "" }
    }

    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView,
              let row = rows.first(where: { $0.input === text }) else { return }
        (text as? PlaceholderTextView)?.updatePlaceholder()
        if !row.error.stringValue.isEmpty { row.error.stringValue = "" }
    }

    private func submit() {
        clearErrors()
        onSubmit(values)
    }

    /// Moves the caret to field `index`, wrapping around.
    private func focus(_ index: Int) {
        guard !rows.isEmpty else { return }
        let wrapped = (index % rows.count + rows.count) % rows.count
        window?.makeFirstResponder(rows[wrapped].input)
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
