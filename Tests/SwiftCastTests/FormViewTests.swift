import AppKit
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("FormView")
struct FormViewTests {
    private let sampleFields: [FormField] = [
        FormField(id: "name", label: "Name", placeholder: "Greeting", kind: .line, isRequired: true),
        FormField(id: "body", label: "Body", placeholder: "Hello", kind: .multiline, isRequired: true),
    ]

    @Test("preferredHeight reflects line vs multiline sizing")
    func preferredHeightSizing() {
        let form = FormView()

        form.show([FormField(id: "a", label: "A", kind: .line)])
        let oneLine = form.preferredHeight

        form.show([FormField(id: "a", label: "A", kind: .multiline)])
        let oneMultiline = form.preferredHeight

        // Multiline preferred height (128pt) vs single-line height (32pt).
        #expect(oneMultiline - oneLine == 96)

        form.show([
            FormField(id: "a", label: "A", kind: .line),
            FormField(id: "b", label: "B", kind: .line),
        ])
        let twoLines = form.preferredHeight
        // Adding a second line field adds at least its 32pt control, 6pt label gap, and 14pt field gap.
        #expect(twoLines > oneLine + 52)
    }

    @Test("errors grow preferredHeight and reset on submit or show")
    func errorGrowthAndReset() {
        let form = FormView()
        var heightChanges = 0
        form.onHeightChange = { heightChanges += 1 }

        form.show(sampleFields)
        #expect(heightChanges == 0)
        let baseline = form.preferredHeight

        form.showError(fieldID: "name", message: "Required")
        let withFieldError = form.preferredHeight
        #expect(withFieldError > baseline)
        #expect(heightChanges == 1)

        form.showError(fieldID: nil, message: "Couldn't save")
        let withFormError = form.preferredHeight
        #expect(withFormError > baseline)
        #expect(heightChanges == 2)

        var submitted: [String: String]?
        form.onSubmit = { submitted = $0 }
        form.submit()

        #expect(submitted == ["name": "", "body": ""])
        #expect(form.preferredHeight == baseline)
        #expect(heightChanges == 3)

        // Calling show() resets errors without firing onHeightChange.
        form.showError(fieldID: "name", message: "Required")
        #expect(heightChanges == 4)
        form.show(sampleFields)
        #expect(form.preferredHeight == baseline)
        #expect(heightChanges == 4)
    }

    @Test("bounded height overflows into NSScrollView documentView")
    func scrollOverflow() {
        let form = FormView()
        form.show(sampleFields)

        let boundedHeight: CGFloat = 120
        #expect(form.preferredHeight > boundedHeight)

        form.frame = NSRect(x: 0, y: 0, width: 480, height: boundedHeight)
        form.layoutSubtreeIfNeeded()

        let scrollView = form.subviews.compactMap { $0 as? NSScrollView }.first
        #expect(scrollView != nil)
        if let documentView = scrollView?.documentView, let scrollView {
            #expect(documentView.frame.height >= form.preferredHeight)
            #expect(documentView.frame.height > scrollView.contentView.bounds.height)
        }
    }

    @Test("cancel invokes onCancel")
    func cancelCallback() {
        let form = FormView()
        form.show(sampleFields)
        var cancelled = false
        form.onCancel = { cancelled = true }

        form.cancel()
        #expect(cancelled)
    }

    @Test("insertNewline is consumed on single-line fields without submitting and unhandled on multiline")
    func insertNewlineDelegateBehavior() throws {
        let form = FormView()
        var submitCount = 0
        form.onSubmit = { _ in submitCount += 1 }

        form.show([
            FormField(id: "first", label: "First", kind: .line),
            FormField(id: "last", label: "Last", kind: .line),
        ])
        let lineFields = singleLineFields(in: form)
        let lastField = try #require(lineFields.last)
        #expect(lineFields.count == 2)

        let dummyEditor = NSTextView()
        for field in lineFields {
            let consumed = form.control(field, textView: dummyEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            #expect(consumed)
        }
        let lastConsumed = form.control(lastField, textView: dummyEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(lastConsumed)
        #expect(submitCount == 0)

        form.show(sampleFields)
        let textView = try #require(multilineTextViews(in: form).first)
        let multilineConsumed = form.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(!multilineConsumed)
        #expect(submitCount == 0)
    }

    @Test("multiline marked Chinese text hides placeholder and preserves draft across unmarkText")
    func multilineMarkedTextAndPlaceholder() throws {
        let form = FormView()
        form.show(sampleFields)

        let textView = try #require(multilineTextViews(in: form).first)
        let placeholder = try #require(textView.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(!placeholder.isHidden)

        textView.setMarkedText(
            "你好",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText())
        #expect(placeholder.isHidden)
        #expect(form.values["body"] == "你好")

        textView.unmarkText()
        #expect(!textView.hasMarkedText())
        #expect(placeholder.isHidden)
        #expect(textView.string == "你好")
        #expect(form.values["body"] == "你好")
    }

    @Test("single-line field disables vibrancy and uses semantic placeholder color separate from text color")
    func singleLinePlaceholderStyling() throws {
        let form = FormView()
        form.show(sampleFields)

        let field = try #require(singleLineFields(in: form).first)
        #expect(!field.allowsVibrancy)

        let placeholder = try #require(field.placeholderAttributedString)
        #expect(placeholder.string == "Greeting")
        let placeholderColor = placeholder.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(placeholderColor == .placeholderTextColor)

        #expect(field.textColor == .labelColor)
        #expect(field.textColor != placeholderColor)
    }

    private func singleLineFields(in form: FormView) -> [NSTextField] {
        guard let documentView = form.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView else {
            return []
        }
        return documentView.subviews.compactMap { $0 as? NSTextField }.filter { $0.delegate === form }
    }

    private func multilineTextViews(in form: FormView) -> [NSTextView] {
        guard let documentView = form.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView else {
            return []
        }
        return documentView.subviews
            .compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
            .filter { $0.delegate === form }
    }
}
