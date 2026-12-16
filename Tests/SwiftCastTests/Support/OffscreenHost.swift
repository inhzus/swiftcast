import AppKit
import SwiftUI
import Testing

/// A window that is never put on screen. Anything that tries to order it in or make it key is
/// counted in `presentationAttempts` and ignored, so code under test can't show it.
final class OffscreenWindow: NSWindow {
    private(set) var presentationAttempts = 0

    init(contentSize: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    // Never key or main: those need the window on screen and would let AppKit route
    // `NSApp.sendAction(_:to:nil)` through the real app state.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        guard place == .out else {
            presentationAttempts += 1
            return
        }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFront(_ sender: Any?) { presentationAttempts += 1 }
    override func orderFrontRegardless() { presentationAttempts += 1 }
    override func makeKeyAndOrderFront(_ sender: Any?) { presentationAttempts += 1 }
    override func makeKey() { presentationAttempts += 1 }
    override func makeMain() { presentationAttempts += 1 }
}

/// Hosts an AppKit or SwiftUI view in an `OffscreenWindow` for tests: lays it out, renders it
/// into a bitmap at a fixed scale, gives it first responder and feeds it synthetic events.
/// Never shows a window or activates the app.
@MainActor
final class OffscreenHost {
    let window: OffscreenWindow
    /// A plain fixed-size container, so a hosted view can't resize the window.
    let container: NSView

    init(size: NSSize, appearance: NSAppearance.Name = .aqua) {
        _ = NSApplication.shared  // AppKit needs the app object; this doesn't activate it.
        window = OffscreenWindow(contentSize: size)
        window.appearance = NSAppearance(named: appearance)
        container = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = container
    }

    // MARK: Hosting

    /// Fills the window with `view`.
    @discardableResult
    func host<V: NSView>(_ view: V) -> V {
        container.subviews.forEach { $0.removeFromSuperview() }
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        settle()
        return view
    }

    /// Fills the window with `rootView` in an `NSHostingView` whose size the host controls.
    @discardableResult
    func host<Content: View>(rootView: Content) -> NSHostingView<Content> {
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        return host(hosting)
    }

    /// Brings layout and drawing up to date. SwiftUI applies some updates (bindings, state
    /// changes) on a later run-loop pass, so this also runs the main run loop `runLoopTurns`
    /// times without waiting.
    func settle(runLoopTurns: Int = 1) {
        for _ in 0..<max(runLoopTurns, 0) {
            _ = RunLoop.main.run(mode: .default, before: .now)
        }
        container.layoutSubtreeIfNeeded()
        container.displayIfNeeded()
        CATransaction.flush()
    }

    // MARK: Rendering

    /// The window's content at `scale` pixels per point, in sRGB, whatever the screen's scale.
    func render(scale: CGFloat = 2) -> NSBitmapImageRep {
        settle()
        return OffscreenRenderer.bitmap(of: container, scale: scale)
    }

    /// `render(scale:)` as an image sized in points, the form image snapshots compare.
    func renderImage(scale: CGFloat = 2) -> NSImage {
        let bitmap = render(scale: scale)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return image
    }

    // MARK: Responders and events

    /// Makes `responder` first responder; for a text field the field editor then holds it.
    @discardableResult
    func focus(_ responder: NSResponder) -> Bool {
        window.makeFirstResponder(responder)
    }

    enum Delivery {
        /// Through `NSWindow.sendEvent(_:)`, as AppKit delivers a real event to its window, so
        /// window overrides (e.g. `LauncherPanel.sendEvent`) see it too.
        case window
        /// Straight to the window's first responder's `keyDown`/`keyUp`.
        case firstResponder
    }

    /// Sends a key down and up. `NSApp.currentEvent` isn't set by either delivery, so code that
    /// reads it (e.g. ⌃⌫ and ⌘↩ detection in `LauncherViewController`) won't see these events.
    func press(_ key: Key, modifiers: NSEvent.ModifierFlags = [], via delivery: Delivery = .window) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers.union(key.implicitModifiers),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: key.characters,
                charactersIgnoringModifiers: key.characters,
                isARepeat: false,
                keyCode: key.keyCode
            ) else {
                Issue.record("Couldn't create a \(type) event for \(key)")
                return
            }
            switch delivery {
            case .window:
                window.sendEvent(event)
            case .firstResponder:
                if type == .keyDown { window.firstResponder?.keyDown(with: event) }
                else { window.firstResponder?.keyUp(with: event) }
            }
        }
    }

    /// Types `text` one key at a time.
    func type(_ text: String, via delivery: Delivery = .window) {
        for character in text {
            press(.character(character), via: delivery)
        }
    }

    /// Clicks the view under `point` (container coordinates) by calling its `mouseDown` and
    /// `mouseUp` directly, returning that view. Routing a click through the window could make it
    /// key or activate the app. Not for `NSControl`s: their `mouseDown` runs a tracking loop that
    /// waits for real events; use `performClick(_:)` for those.
    @discardableResult
    func click(at point: NSPoint) -> NSView? {
        guard let target = container.hitTest(point) else { return nil }
        let location = container.convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) else {
                Issue.record("Couldn't create a \(type) event")
                return nil
            }
            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
        }
        return target
    }

    // MARK: Guard

    /// Records an issue if anything showed the window, made it key, or activated the app.
    func expectNeverPresented(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(window.presentationAttempts == 0, "something tried to show the offscreen window",
                sourceLocation: sourceLocation)
        #expect(!window.isVisible, sourceLocation: sourceLocation)
        #expect(!window.isKeyWindow, sourceLocation: sourceLocation)
        #expect(!NSApp.isActive, "the test activated the app", sourceLocation: sourceLocation)
    }
}

/// A key on a US layout, as `NSEvent` describes it.
struct Key: CustomStringConvertible {
    var characters: String
    var keyCode: UInt16
    var implicitModifiers: NSEvent.ModifierFlags = []

    var description: String { "Key(\(characters.debugDescription), keyCode: \(keyCode))" }

    static let returnKey = Key(characters: "\r", keyCode: 36)
    static let tab = Key(characters: "\t", keyCode: 48)
    static let escape = Key(characters: "\u{1B}", keyCode: 53)
    static let deleteBackward = Key(characters: "\u{7F}", keyCode: 51)
    static let upArrow = arrow(NSUpArrowFunctionKey, keyCode: 126)
    static let downArrow = arrow(NSDownArrowFunctionKey, keyCode: 125)
    static let leftArrow = arrow(NSLeftArrowFunctionKey, keyCode: 123)
    static let rightArrow = arrow(NSRightArrowFunctionKey, keyCode: 124)

    /// A printable character. Letters get their real key code, since input methods read it.
    static func character(_ character: Character) -> Key {
        let lower = Character(character.lowercased())
        return Key(characters: String(character), keyCode: letterKeyCodes[lower] ?? 0)
    }

    private static func arrow(_ functionKey: Int, keyCode: UInt16) -> Key {
        Key(
            characters: String(Character(UnicodeScalar(UInt16(functionKey))!)),
            keyCode: keyCode,
            implicitModifiers: [.numericPad, .function]
        )
    }

    private static let letterKeyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
        "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49,
    ]
}

@MainActor
enum OffscreenRenderer {
    /// Draws `view` into a new sRGB bitmap of `scale` pixels per point. `cacheDisplay` is the
    /// same path swift-snapshot-testing's `NSView` strategy uses, but that one takes the
    /// window's scale; a bitmap of our own keeps the scale fixed on any Mac or CI runner.
    static func bitmap(of view: NSView, scale: CGFloat) -> NSBitmapImageRep {
        let bounds = view.bounds
        let blank = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((bounds.width * scale).rounded()),
            pixelsHigh: Int((bounds.height * scale).rounded()),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let bitmap = blank.retagging(with: .sRGB) ?? blank
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        return bitmap
    }
}

/// An 8-bit pixel as stored (alpha premultiplied).
struct RGBA: Hashable, CustomStringConvertible {
    var r: Int, g: Int, b: Int, a: Int

    static let red = RGBA(r: 255, g: 0, b: 0, a: 255)
    static let blue = RGBA(r: 0, g: 0, b: 255, a: 255)

    func isClose(to other: RGBA, tolerance: Int = 8) -> Bool {
        abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance
            && abs(b - other.b) <= tolerance && abs(a - other.a) <= tolerance
    }

    var description: String { "RGBA(\(r), \(g), \(b), \(a))" }
}

extension NSBitmapImageRep {
    /// The pixel at (`x`, `y`) in pixels, from the top left.
    func rgba(x: Int, y: Int) -> RGBA {
        var samples = [Int](repeating: 0, count: max(samplesPerPixel, 4))
        getPixel(&samples, atX: x, y: y)
        return RGBA(r: samples[0], g: samples[1], b: samples[2], a: samples[3])
    }

    /// Pixels in `rect` (pixels, from the top left) with any alpha.
    func inkedPixelCount(in rect: NSRect) -> Int {
        pixels(in: rect).count { $0.a > 0 }
    }

    /// Distinct pixel values in `rect`; anti-aliased text has many, a flat fill one.
    func distinctColorCount(in rect: NSRect) -> Int {
        Set(pixels(in: rect)).count
    }

    /// The raw bytes, for comparing two renders exactly.
    var pixelBytes: Data {
        guard let bitmapData else { return Data() }
        return Data(bytes: bitmapData, count: bytesPerRow * pixelsHigh)
    }

    var pngData: Data? { representation(using: .png, properties: [:]) }

    private func pixels(in rect: NSRect) -> [RGBA] {
        let clipped = rect.intersection(NSRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        var result: [RGBA] = []
        for y in Int(clipped.minY)..<Int(clipped.maxY) {
            for x in Int(clipped.minX)..<Int(clipped.maxX) {
                result.append(rgba(x: x, y: y))
            }
        }
        return result
    }
}

extension NSView {
    /// The first view of type `T` below this one, depth first.
    func firstDescendant<T: NSView>(ofType type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T { return match }
            if let match = subview.firstDescendant(ofType: type) { return match }
        }
        return nil
    }
}
