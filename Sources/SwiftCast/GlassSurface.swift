import AppKit

/// Liquid Glass surfaces for the launcher.
@MainActor
enum GlassSurface {
    /// How surfaces draw. The app always uses `.native`; `.flat` is for tests and snapshots,
    /// whose renders must not depend on what's behind the window or the system's glass.
    enum Style {
        /// System Liquid Glass (`NSGlassEffectView`).
        case native
        /// A plain rounded fill in a fixed, appearance-aware color.
        case flat
    }

    /// A surface with `cornerRadius`, and the view its content goes in. The content view
    /// always fills the surface.
    static func make(
        cornerRadius: CGFloat, content: NSView = NSView(), style: Style = .native
    ) -> (surface: NSView, content: NSView) {
        switch style {
        case .native:
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return (glass, content)
        case .flat:
            return (FlatSurfaceView(cornerRadius: cornerRadius, content: content), content)
        }
    }

    /// Groups surfaces so glass renders them together, and the view they go in. Spacing 0
    /// keeps the capsule and card from melting into each other.
    static func container(style: Style = .native) -> (container: NSView, content: NSView) {
        let content = NSView()
        switch style {
        case .native:
            let container = NSGlassEffectContainerView()
            container.spacing = 0
            container.contentView = content
            return (container, content)
        case .flat:
            return (FlatSurfaceView(cornerRadius: 0, content: content, fills: false), content)
        }
    }
}

/// `GlassSurface.Style.flat`: a rounded fill with its content view kept at its bounds.
private final class FlatSurfaceView: NSView {
    private let content: NSView
    private let fills: Bool

    init(cornerRadius: CGFloat, content: NSView, fills: Bool = true) {
        self.content = content
        self.fills = fills
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = fills
        content.frame = bounds
        addSubview(content)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fills ? NSColor.windowBackgroundColor.cgColor : nil
        layer?.borderWidth = fills ? 1 : 0
        layer?.borderColor = fills ? NSColor.separatorColor.cgColor : nil
    }

    // Synchronously, like `NSGlassEffectView`: the launcher lays out the card's content right
    // after setting the card's frame.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        content.frame = bounds
    }
}
