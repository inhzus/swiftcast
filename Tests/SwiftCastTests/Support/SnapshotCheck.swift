import AppKit
import SnapshotTesting
import Testing

/// Shared image-snapshot check for rendered views.
///
/// - Always (CI included): the bitmap must have the expected pixel size and real content.
/// - `CI=true`: stops there; references are never compared or written.
/// - Otherwise, only on `SnapshotCheck.referenceOSMajor`: compares against the approved PNG in
///   `Tests/SwiftCastTests/__Snapshots__/<TestFile>/`, after checking the reference's recorded
///   rendering settings match this Mac. Other macOS versions skip the comparison.
/// - `SNAPSHOT_TESTING_RECORD=all` (and only that) writes the PNG and its metadata; every other
///   value, or none, never writes.
@MainActor
enum SnapshotCheck {
    static let referenceOSMajor = 27
    static let precision: Float = 0.99
    static let perceptualPrecision: Float = 0.98

    /// Checks `bitmap`, which should be `pointSize` at `scale` pixels per point.
    static func verify(
        _ bitmap: NSBitmapImageRep,
        named name: String,
        pointSize: NSSize,
        scale: CGFloat = 2,
        minimumDistinctColors: Int = 3,
        minimumInkedFraction: Double = 0.01,
        filePath: StaticString = #filePath,
        testName: String = #function,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard checkContent(bitmap, pointSize: pointSize, scale: scale,
                           minimumDistinctColors: minimumDistinctColors,
                           minimumInkedFraction: minimumInkedFraction,
                           sourceLocation: sourceLocation)
        else { return }

        let environment = ProcessInfo.processInfo.environment
        if environment["CI"]?.lowercased() == "true" { return }

        let recording = environment["SNAPSHOT_TESTING_RECORD"] == "all"
        let current = SnapshotMetadata.current(scale: scale)
        guard current.osMajor == referenceOSMajor else {
            let message = "Snapshot '\(name)' not compared: references are for macOS \(referenceOSMajor), this is macOS \(current.osMajor)."
            if recording {
                Issue.record("\(message) Record on macOS \(referenceOSMajor).", sourceLocation: sourceLocation)
            } else {
                print("SnapshotCheck: \(message) (\(sourceLocation))")
            }
            return
        }

        let directory = snapshotDirectory(for: filePath)
        let metadataURL = directory.appending(path: "\(sanitized(testName)).\(sanitized(name)).metadata.json")

        if recording {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try current.encoded().write(to: metadataURL, options: .atomic)
            } catch {
                Issue.record("Couldn't write snapshot metadata \(metadataURL.path): \(error)", sourceLocation: sourceLocation)
            }
        } else {
            guard let data = try? Data(contentsOf: metadataURL),
                  let recorded = try? JSONDecoder().decode(SnapshotMetadata.self, from: data)
            else {
                Issue.record("Missing snapshot metadata \(metadataURL.path); record with SNAPSHOT_TESTING_RECORD=all.",
                             sourceLocation: sourceLocation)
                return
            }
            let differences = recorded.differences(from: current)
            guard differences.isEmpty else {
                Issue.record("""
                    Snapshot '\(name)' was recorded under different rendering settings; not comparing.
                    \(differences.joined(separator: "\n"))
                    Match those settings or re-record with SNAPSHOT_TESTING_RECORD=all.
                    """, sourceLocation: sourceLocation)
                return
            }
        }

        // In record mode the library returns a message even after a successful write; reporting
        // it fails the run so recordings are never mistaken for passing comparisons.
        if let failure = compare(bitmap, named: name, in: directory, recording: recording,
                                 filePath: filePath, testName: testName, line: UInt(sourceLocation.line)) {
            Issue.record(Comment(rawValue: failure), sourceLocation: sourceLocation)
        }
    }

    /// The image strategy every comparison uses.
    static var strategy: Snapshotting<NSImage, NSImage> {
        .image(precision: precision, perceptualPrecision: perceptualPrecision)
    }

    /// Runs SnapshotTesting's comparison of `bitmap` against the reference in `directory`, writing
    /// it instead when `recording`. Returns the library's message, or nil on a match. Note that
    /// `recording` returns a message even when the write succeeded.
    static func compare(
        _ bitmap: NSBitmapImageRep,
        named name: String,
        in directory: URL,
        recording: Bool,
        filePath: StaticString,
        testName: String,
        line: UInt
    ) -> String? {
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return withSnapshotTesting(record: recording ? .all : .never) {
            verifySnapshot(
                of: image,
                as: strategy,
                named: sanitized(name),
                snapshotDirectory: directory.path,
                file: filePath,
                testName: testName,
                line: line
            )
        }
    }

    // MARK: Content

    /// Size and non-blank checks. Returns false if the bitmap isn't worth comparing.
    @discardableResult
    static func checkContent(
        _ bitmap: NSBitmapImageRep,
        pointSize: NSSize,
        scale: CGFloat,
        minimumDistinctColors: Int = 3,
        minimumInkedFraction: Double = 0.01,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> Bool {
        guard scale.isFinite, scale > 0, minimumDistinctColors >= 0,
              (0...1).contains(minimumInkedFraction)
        else {
            Issue.record("""
                Invalid snapshot check: scale \(scale), minimumDistinctColors \(minimumDistinctColors), \
                minimumInkedFraction \(minimumInkedFraction).
                """, sourceLocation: sourceLocation)
            return false
        }
        guard pointSize.width.isFinite, pointSize.height.isFinite,
              case let expectedWide = Int((pointSize.width * scale).rounded()),
              case let expectedHigh = Int((pointSize.height * scale).rounded()),
              expectedWide > 0, expectedHigh > 0
        else {
            Issue.record("Snapshot size \(pointSize) at scale \(scale) is empty", sourceLocation: sourceLocation)
            return false
        }
        guard bitmap.pixelsWide == expectedWide, bitmap.pixelsHigh == expectedHigh,
              bitmap.size == pointSize
        else {
            Issue.record("""
                Rendered \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) px at \(bitmap.size) pt; \
                expected \(expectedWide)x\(expectedHigh) px at \(pointSize) pt (scale \(scale)).
                """, sourceLocation: sourceLocation)
            return false
        }
        guard let stats = PixelStats(bitmap, distinctColorLimit: minimumDistinctColors) else {
            Issue.record("Unsupported bitmap layout (\(bitmap.bitsPerPixel) bpp, planar: \(bitmap.isPlanar))",
                         sourceLocation: sourceLocation)
            return false
        }
        let inkedFraction = Double(stats.inked) / Double(expectedWide * expectedHigh)
        guard inkedFraction >= minimumInkedFraction, stats.distinctColors >= minimumDistinctColors else {
            Issue.record("""
                Render looks blank: \(stats.distinctColors) distinct colors (need \(minimumDistinctColors)), \
                \(String(format: "%.2f", inkedFraction * 100))% inked (need \(minimumInkedFraction * 100)%).
                """, sourceLocation: sourceLocation)
            return false
        }
        return true
    }

    // MARK: Paths

    /// This file's absolute path (a default argument would give the caller's).
    private static let supportFilePath: String = #filePath

    /// `Tests/SwiftCastTests/__Snapshots__/<caller file name>`, absolute, from this file's path.
    static func snapshotDirectory(for callerFilePath: StaticString) -> URL {
        let stem = URL(filePath: "\(callerFilePath)").deletingPathExtension().lastPathComponent
        return URL(filePath: supportFilePath)
            .deletingLastPathComponent()  // Support
            .deletingLastPathComponent()  // SwiftCastTests
            .appending(path: "__Snapshots__", directoryHint: .isDirectory)
            .appending(path: stem, directoryHint: .isDirectory)
    }

    /// Like SnapshotTesting's own file-name sanitizing: runs of non-word characters become "-".
    static func sanitized(_ component: String) -> String {
        component
            .replacingOccurrences(of: "\\W+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

extension OffscreenHost {
    /// Renders the window's content and runs `SnapshotCheck.verify` on it.
    func expectSnapshot(
        named name: String,
        scale: CGFloat = 2,
        minimumDistinctColors: Int = 3,
        minimumInkedFraction: Double = 0.01,
        filePath: StaticString = #filePath,
        testName: String = #function,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        SnapshotCheck.verify(
            render(scale: scale), named: name, pointSize: container.bounds.size, scale: scale,
            minimumDistinctColors: minimumDistinctColors, minimumInkedFraction: minimumInkedFraction,
            filePath: filePath, testName: testName, sourceLocation: sourceLocation
        )
    }
}

/// The rendering settings a reference was recorded under. Stored next to the PNG.
struct SnapshotMetadata: Codable, Equatable {
    var osMajor: Int
    var scale: Double
    /// `controlAccentColor` in sRGB, e.g. "#007AFF".
    var accentColor: String
    var increaseContrast: Bool
    var reduceTransparency: Bool
    var differentiateWithoutColor: Bool
    var invertColors: Bool

    @MainActor
    static func current(scale: CGFloat) -> SnapshotMetadata {
        let workspace = NSWorkspace.shared
        return SnapshotMetadata(
            osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            scale: Double(scale),
            accentColor: accentHex(),
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            differentiateWithoutColor: workspace.accessibilityDisplayShouldDifferentiateWithoutColor,
            invertColors: workspace.accessibilityDisplayShouldInvertColors
        )
    }

    func differences(from current: SnapshotMetadata) -> [String] {
        var result: [String] = []
        func check<T: Equatable>(_ label: String, _ keyPath: KeyPath<SnapshotMetadata, T>) {
            if self[keyPath: keyPath] != current[keyPath: keyPath] {
                result.append("  \(label): recorded \(self[keyPath: keyPath]), now \(current[keyPath: keyPath])")
            }
        }
        check("macOS major", \.osMajor)
        check("scale", \.scale)
        check("accent color", \.accentColor)
        check("increase contrast", \.increaseContrast)
        check("reduce transparency", \.reduceTransparency)
        check("differentiate without color", \.differentiateWithoutColor)
        check("invert colors", \.invertColors)
        return result
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    @MainActor
    private static func accentHex() -> String {
        var hex = "unknown"
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            guard let color = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return }
            let components = [color.redComponent, color.greenComponent, color.blueComponent]
            hex = "#" + components.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        }
        return hex
    }
}

/// Inked-pixel and distinct-color counts from a non-planar 32-bit bitmap's raw bytes.
struct PixelStats {
    var inked = 0
    /// Distinct pixel values, counted only up to `distinctColorLimit`.
    var distinctColors = 0

    init?(_ bitmap: NSBitmapImageRep, distinctColorLimit: Int) {
        let wide = bitmap.pixelsWide, high = bitmap.pixelsHigh
        guard !bitmap.isPlanar, bitmap.bitsPerPixel == 32, bitmap.samplesPerPixel == 4,
              bitmap.hasAlpha, wide > 0, high > 0, bitmap.bytesPerRow >= wide * 4,
              let data = bitmap.bitmapData
        else { return nil }
        let limit = max(distinctColorLimit, 0)
        let alphaOffset = bitmap.bitmapFormat.contains(.alphaFirst) ? 0 : 3
        var colors = Set<UInt32>(minimumCapacity: limit)
        var previous: UInt32?
        for y in 0..<high {
            let row = data + y * bitmap.bytesPerRow
            for x in 0..<wide {
                if row[x * 4 + alphaOffset] > 0 { inked += 1 }
                // Once the limit is met, only the inked count is still needed.
                guard colors.count < limit else { continue }
                let pixel = UnsafeRawPointer(row).loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
                if pixel != previous {
                    colors.insert(pixel)
                    previous = pixel
                }
            }
        }
        distinctColors = colors.count
    }
}
