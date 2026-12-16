import AppKit
import Testing
@testable import SwiftCast

/// Checks that every `LauncherScene` reaches the state it names and renders stably with flat
/// glass, so snapshot tests can compare its images. Also that the fixture keeps the app's
/// native glass unless asked.
@MainActor
@Suite("Launcher fixture", .serialized)
struct LauncherFixtureTests {
    private static let scale: CGFloat = 2

    @Test("Each scene reaches its state and renders identically twice", arguments: LauncherScene.allCases)
    func scene(_ scene: LauncherScene) async {
        let f = await LauncherFixture.make(scene, glass: .flat)
        #expect(f.controller.cardState == Self.expectedCardState(scene))
        switch scene {
        case .selection: #expect(f.model.selection == 2)
        case .overflow: #expect(f.controller.scrollView.contentView.bounds.minY > 0)
        case .previewImage: #expect(f.controller.previewView.imageView.image != nil)
        case .previewMissing: #expect(f.controller.previewView.imageView.image == nil)
        case .confirmDelete: #expect(f.notice == "Press ⌃⌫ again to delete")
        case .notice: #expect(f.notice == "Saved")
        case .grid: #expect(f.model.selection == 1)
        case .formInvalid: #expect(f.formErrors == ["Name is required"])
        default: break
        }

        let first = f.host.render(scale: Self.scale)
        let second = f.host.render(scale: Self.scale)
        #expect(first.pixelBytes == second.pixelBytes)

        // Flat surfaces are opaque: the capsule always, the card when it's showing.
        #expect(Self.alpha(in: first, at: Self.capsuleSamplePoint, host: f.host) > 0)
        let card = f.controller.card
        let cardSample = card.isHidden
            ? NSPoint(x: LauncherViewController.margin + 3, y: Self.capsuleSamplePoint.y - 60)
            : card.convert(NSPoint(x: 3, y: card.bounds.midY), to: f.host.container)
        let cardAlpha = Self.alpha(in: first, at: cardSample, host: f.host)
        if scene == .idle { #expect(cardAlpha == 0) } else { #expect(cardAlpha > 0) }
        f.host.expectNeverPresented()
    }

    @Test("Glass is native by default and flat only when asked")
    func glassStyle() {
        let native = LauncherFixture()
        #expect(native.controller.view.firstDescendant(ofType: NSGlassEffectView.self) != nil)
        #expect(native.controller.view.firstDescendant(ofType: NSGlassEffectContainerView.self) != nil)

        let flat = LauncherFixture(glass: .flat)
        #expect(flat.controller.view.firstDescendant(ofType: NSGlassEffectView.self) == nil)
        #expect(flat.controller.view.firstDescendant(ofType: NSGlassEffectContainerView.self) == nil)
        native.host.expectNeverPresented()
        flat.host.expectNeverPresented()
    }

    @Test("Flat glass follows the appearance")
    func appearance() async {
        let light = await LauncherFixture.make(.results, glass: .flat, appearance: .aqua)
        let dark = await LauncherFixture.make(.results, glass: .flat, appearance: .darkAqua)
        let lightPixel = Self.color(in: light.host.render(scale: Self.scale), at: Self.capsuleSamplePoint, host: light.host)
        let darkPixel = Self.color(in: dark.host.render(scale: Self.scale), at: Self.capsuleSamplePoint, host: dark.host)
        #expect(lightPixel.r + lightPixel.g + lightPixel.b > darkPixel.r + darkPixel.g + darkPixel.b)
    }

    // MARK: Helpers

    private static func expectedCardState(_ scene: LauncherScene) -> LauncherViewController.CardState {
        switch scene {
        case .idle: .hidden
        case .results, .selection, .overflow: .results(rows: 13)
        case .noResults, .emptyView: .empty
        case .previewText, .previewImage, .previewMissing, .confirmDelete, .notice: .view(preview: true)
        case .grid: .grid
        case .form, .formInvalid: .form
        }
    }

    /// Inside the capsule, left of its icon, in container points.
    private static var capsuleSamplePoint: NSPoint {
        let size = LauncherViewController.windowSize
        return NSPoint(
            x: LauncherViewController.margin + 10,
            y: size.height - LauncherViewController.margin - LauncherViewController.capsuleHeight / 2)
    }

    private static func color(in bitmap: NSBitmapImageRep, at point: NSPoint, host: OffscreenHost) -> RGBA {
        let height = host.container.bounds.height
        return bitmap.rgba(x: Int(point.x * scale), y: Int((height - point.y) * scale))
    }

    private static func alpha(in bitmap: NSBitmapImageRep, at point: NSPoint, host: OffscreenHost) -> Int {
        color(in: bitmap, at: point, host: host).a
    }
}
