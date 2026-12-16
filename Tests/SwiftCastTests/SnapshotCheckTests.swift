import AppKit
import SnapshotTesting
import Testing
@testable import SwiftCast

/// Checks `SnapshotCheck` itself. Comparisons use a unique temporary directory, never the
/// repo's `__Snapshots__`.
@MainActor
@Suite("Snapshot check", .serialized)
struct SnapshotCheckTests {
    private static let size = NSSize(width: 60, height: 30)
    private static let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private static let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

    @Test("Library comparison records true 2x, matches itself and flags a different render")
    func comparisonDetectsChange() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "SnapshotCheckTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let original = render(Self.red)
        let changed = render(Self.blue)
        #expect(original.pixelBytes != changed.pixelBytes)
        #expect(SnapshotCheck.checkContent(original, pointSize: Self.size, scale: 2))
        #expect(SnapshotCheck.checkContent(changed, pointSize: Self.size, scale: 2))

        func compare(_ bitmap: NSBitmapImageRep, recording: Bool) -> String? {
            SnapshotCheck.compare(bitmap, named: "swatch", in: directory, recording: recording,
                                  filePath: #filePath, testName: #function, line: #line)
        }

        // Recording writes the reference yet still returns a message.
        #expect(compare(original, recording: true) != nil)
        let pngs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
        #expect(pngs.count == 1)
        let reference = try #require(pngs.first)
        let referenceData = try Data(contentsOf: reference)
        let stored = try #require(NSBitmapImageRep(data: referenceData))
        #expect(stored.pixelsWide == 120)
        #expect(stored.pixelsHigh == 60)

        #expect(compare(original, recording: false) == nil)

        #expect(compare(changed, recording: false) != nil)
        #expect(try Data(contentsOf: reference) == referenceData, "comparing must not rewrite the reference")

        let diff = try #require(SnapshotCheck.strategy.diffing.diffV2(image(original), image(changed)))
        #expect(!diff.0.isEmpty)
        #expect(diff.1.count == 3, "expected reference/failure/difference attachments")
    }

    @Test("Distinct colors stop counting at the limit; inked pixels don't")
    func pixelStatsLimit() throws {
        let bitmap = render(Self.red)
        let capped = try #require(PixelStats(bitmap, distinctColorLimit: 2))
        let full = try #require(PixelStats(bitmap, distinctColorLimit: 100))
        #expect(capped.distinctColors == 2)
        #expect(full.distinctColors == 3)  // red, black, clear
        #expect(capped.inked == full.inked)
        #expect(full.inked == 120 * 60 / 2)
    }

    @Test("A blank render has no inked pixels and one color")
    func blankPixelStats() throws {
        let blank = OffscreenRenderer.bitmap(of: NSView(frame: NSRect(origin: .zero, size: Self.size)), scale: 2)
        #expect(blank.pixelsWide == 120)
        #expect(blank.pixelsHigh == 60)
        let stats = try #require(PixelStats(blank, distinctColorLimit: 3))
        #expect(stats.inked == 0)
        #expect(stats.distinctColors == 1)
    }

    // MARK: Helpers

    private func render(_ color: NSColor) -> NSBitmapImageRep {
        let host = OffscreenHost(size: Self.size)
        host.host(TwoToneView(color: color))
        let bitmap = host.render(scale: 2)
        host.expectNeverPresented()
        return bitmap
    }

    private func image(_ bitmap: NSBitmapImageRep) -> NSImage {
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return image
    }
}

/// Left half `color` with a black 10pt square, right half clear: three exact colors at 2x.
private final class TwoToneView: NSView {
    let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height).fill()
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1).setFill()
        NSRect(x: 10, y: 10, width: 10, height: 10).fill()
    }
}
