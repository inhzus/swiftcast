import AppKit
import SwiftCastPluginKit

extension ResultIcon.Tint {
    var color: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .mint: .systemMint
        case .teal: .systemTeal
        case .cyan: .systemCyan
        case .blue: .systemBlue
        case .indigo: .systemIndigo
        case .purple: .systemPurple
        case .pink: .systemPink
        case .gray: .systemGray
        }
    }
}

/// Draws `ResultIcon.tile` for the results list: a white symbol on a rounded square with a
/// top-lit gradient and a soft shadow, inset in its canvas like an app icon so it lines up
/// with the app rows around it.
enum TileIcon {
    static func image(symbol name: String, tint: ResultIcon.Tint, size: CGFloat = 32) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size * 0.52, weight: .semibold))
        else { return nil }
        // Drawn on demand so the system color follows the view's light or dark appearance.
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let tile = rect.insetBy(dx: size * 0.09, dy: size * 0.09)
            let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.23, yRadius: tile.width * 0.23)
            let base = tint.color

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: -size * 0.02)
            shadow.shadowBlurRadius = size * 0.05
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
            shadow.set()
            base.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()

            let top = base.blended(withFraction: 0.3, of: .white) ?? base
            let bottom = base.blended(withFraction: 0.08, of: .black) ?? base
            NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -90)

            // Tint the template symbol white in its own layer, so cut-outs (such as a face's
            // eyes) stay see-through to the tile.
            let glyph = symbol.size
            let glyphRect = NSRect(x: tile.midX - glyph.width / 2, y: tile.midY - glyph.height / 2,
                                   width: glyph.width, height: glyph.height)
            let context = NSGraphicsContext.current?.cgContext
            context?.beginTransparencyLayer(auxiliaryInfo: nil)
            symbol.draw(in: glyphRect)
            NSColor.white.setFill()
            glyphRect.fill(using: .sourceAtop)
            context?.endTransparencyLayer()
            return true
        }
    }
}
