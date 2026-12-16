import AppKit
import SwiftUI
import Testing
@testable import SwiftCast

/// Feasibility checks for `OffscreenHost`: can views be rendered, focused and driven by
/// synthetic events without ever showing a window? Later snapshot tests build on this.
@MainActor
@Suite("Offscreen harness", .serialized)
struct OffscreenHarnessTests {
    // MARK: Rendering

    @Test("AppKit drawing renders into a real 2x bitmap")
    func appKitBitmapAt2x() {
        let host = OffscreenHost(size: NSSize(width: 80, height: 40))
        host.host(SwatchView())

        let bitmap = host.render(scale: 2)
        #expect(bitmap.pixelsWide == 160)
        #expect(bitmap.pixelsHigh == 80)
        #expect(bitmap.size == NSSize(width: 80, height: 40))

        #expect(bitmap.rgba(x: 20, y: 40).isClose(to: .red))
        #expect(bitmap.rgba(x: 140, y: 40).a == 0)
        // The 0.5pt line at x = 60pt is exactly pixel column 120 at 2x; at 1x it would blur.
        #expect(bitmap.rgba(x: 120, y: 40).isClose(to: .blue))
        #expect(bitmap.rgba(x: 119, y: 40).a == 0)
        #expect(bitmap.rgba(x: 121, y: 40).a == 0)
        host.expectNeverPresented()
    }

    @Test("SwiftUI in NSHostingView renders fills and anti-aliased text")
    func swiftUIBitmap() {
        let host = OffscreenHost(size: NSSize(width: 120, height: 60))
        host.host(rootView: SwiftUISwatch())

        let bitmap = host.render(scale: 2)
        #expect(bitmap.pixelsWide == 240)
        #expect(bitmap.rgba(x: 40, y: 60).isClose(to: .red))
        // Text to the right of the 40pt fill: inked, with many tones from anti-aliasing.
        let textArea = NSRect(x: 80, y: 0, width: 160, height: 120)
        #expect(bitmap.inkedPixelCount(in: textArea) > 100)
        #expect(bitmap.distinctColorCount(in: textArea) > 8)
        host.expectNeverPresented()
    }

    @Test("SwiftUI layout honors half-point positions at 2x")
    func swiftUIHalfPointAt2x() {
        let host = OffscreenHost(size: NSSize(width: 120, height: 60))
        host.host(rootView: HairlineSwatch())

        let bitmap = host.render(scale: 2)
        let comment: Comment = "window backingScaleFactor \(host.window.backingScaleFactor)"
        #expect(bitmap.rgba(x: 160, y: 60).isClose(to: .blue), comment)
        #expect(bitmap.rgba(x: 159, y: 60).a == 0, comment)
        #expect(bitmap.rgba(x: 161, y: 60).a == 0, comment)
        host.expectNeverPresented()
    }

    @Test("Repeated renders are byte-identical")
    func deterministicRender() {
        let host = OffscreenHost(size: NSSize(width: 120, height: 60))
        host.host(rootView: SwiftUISwatch())

        let first = host.render(scale: 2)
        let second = host.render(scale: 2)
        #expect(first.pixelBytes == second.pixelBytes)
        #expect(first.pngData != nil)
        host.expectNeverPresented()
    }

    // MARK: First responder and events

    @Test("Window-delivered keys reach a plain first responder offscreen")
    func keyRoutingThroughWindow() {
        let host = OffscreenHost(size: NSSize(width: 40, height: 40))
        let view = host.host(KeyRecorderView())

        #expect(host.focus(view))
        #expect(host.window.firstResponder === view)
        host.press(.character("x"))
        #expect(view.keyDowns == ["x"])
        host.expectNeverPresented()
    }

    @Test("SearchField takes focus offscreen and typing reaches onQueryChange")
    func searchFieldTyping() throws {
        let host = OffscreenHost(size: NSSize(width: 400, height: 48))
        let field = SearchField()
        var queries: [String] = []
        field.onQueryChange = { queries.append($0) }
        host.host(field)

        #expect(host.focus(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(host.window.firstResponder === editor)

        host.type("abc")
        #expect(editor.string == "abc")
        #expect(field.stringValue == "abc")
        #expect(queries.last == "abc")
        host.expectNeverPresented()
    }

    @Test("Command keys in SearchField reach the delegate's doCommandBy")
    func searchFieldCommands() {
        let host = OffscreenHost(size: NSSize(width: 400, height: 48))
        let field = SearchField()
        let recorder = CommandRecorder()
        field.delegate = recorder
        host.host(field)
        #expect(host.focus(field))

        host.press(.downArrow)
        host.press(.upArrow)
        host.press(.returnKey)
        host.press(.escape)
        #expect(recorder.selectors == [
            #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.cancelOperation(_:)),
        ])
        host.expectNeverPresented()
    }

    @Test("SwiftUI TextField in NSHostingView takes focus and typing updates its binding")
    func swiftUITextFieldTyping() throws {
        let host = OffscreenHost(size: NSSize(width: 240, height: 40))
        let model = TextModel()
        let hosting = host.host(rootView: TextFieldSwatch(model: model))

        let field = try #require(hosting.firstDescendant(ofType: NSTextField.self))
        #expect(host.focus(field))
        #expect(field.currentEditor() != nil)

        host.type("hi")
        host.settle()
        #expect(model.text == "hi")
        host.expectNeverPresented()
    }

    @Test("Clicks reach the hit-tested view without showing the window")
    func clickDelivery() {
        let host = OffscreenHost(size: NSSize(width: 100, height: 100))
        let view = host.host(ClickRecorderView())

        let target = host.click(at: NSPoint(x: 50, y: 50))
        #expect(target === view)
        #expect(view.events == [.leftMouseDown, .leftMouseUp])
        host.expectNeverPresented()
    }
}

// MARK: - Fixtures

/// Red on the left 40pt, a 0.5pt blue line at x = 60pt, nothing elsewhere.
private final class SwatchView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 40, height: bounds.height).fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        NSRect(x: 60, y: 0, width: 0.5, height: bounds.height).fill()
    }
}

private struct SwiftUISwatch: View {
    var body: some View {
        HStack(spacing: 0) {
            Color(.sRGB, red: 1, green: 0, blue: 0).frame(width: 40)
            Text("Ag").font(.system(size: 28)).foregroundStyle(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 120, height: 60)
    }
}

/// A 0.5pt blue line from x = 80pt, laid out for a 2x display.
private struct HairlineSwatch: View {
    var body: some View {
        Color(.sRGB, red: 0, green: 0, blue: 1)
            .frame(width: 0.5, height: 60)
            .position(x: 80.25, y: 30)
            .frame(width: 120, height: 60)
            .environment(\.displayScale, 2)
    }
}

@MainActor
@Observable
private final class TextModel {
    var text = ""
}

private struct TextFieldSwatch: View {
    @Bindable var model: TextModel

    var body: some View {
        TextField("Name", text: $model.text).frame(width: 200)
    }
}

private final class KeyRecorderView: NSView {
    var keyDowns: [String] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { keyDowns.append(event.characters ?? "") }
}

private final class ClickRecorderView: NSView {
    var events: [NSEvent.EventType] = []
    override func mouseDown(with event: NSEvent) { events.append(event.type) }
    override func mouseUp(with event: NSEvent) { events.append(event.type) }
}

private final class CommandRecorder: NSObject, NSTextFieldDelegate {
    var selectors: [Selector] = []

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        selectors.append(commandSelector)
        return true
    }
}
