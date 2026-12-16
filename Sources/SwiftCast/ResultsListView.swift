import AppKit
import SwiftCastPluginKit

/// The results list: a small pool of row views, created up front and reused.
///
/// The list is sized for every item, but only the rows in (or near) the visible part of the
/// scroll view have views: item `i` is drawn by pool row `i % pool.count`, so as the list
/// scrolls, rows that stay on screen keep their content and only the rows coming into view
/// are set. Plugins cap their search results (`LauncherPlugin.resultLimit`), so search shows
/// every item with the rows the pool starts with; a plugin's view can list hundreds of items
/// and still sets only about a screenful of rows. No views are created or torn down while
/// the user types. One highlight view behind the rows marks the selection, and slides when the
/// selection moves.
final class ResultsListView: NSView {
    static let rowHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 2
    static let inset: CGFloat = 8
    /// Rows set beyond each edge of the visible part, so a short scroll shows rows already set.
    private static let overscan = 2
    /// Height assumed visible before the scroll view has been laid out at its final size.
    private static let fallbackVisibleHeight: CGFloat = 800

    /// A row's content: the plugin's item, and the global shortcut that does the same as ↩
    /// on it, if any, shown at the trailing edge.
    struct Row: Hashable {
        var result: ResultItem
        var shortcut: String?
    }

    var onClick: (Int) -> Void = { _ in }
    /// Called when the mouse moves onto a row. Only real movement reports, so a resting
    /// pointer doesn't take the selection from the keyboard as rows change under it.
    var onHover: (Int) -> Void = { _ in }

    /// Height of a list showing `rows` rows.
    static func height(forRows rows: Int) -> CGFloat {
        inset * 2 + CGFloat(rows) * rowHeight + CGFloat(max(rows - 1, 0)) * rowSpacing
    }

    private var pool: [ResultRowView] = []
    private var items: [Row] = []
    let highlight = SelectionHighlight()
    private(set) var selectedIndex: Int?

    /// The row views on show, by item index; for tests.
    var shownRows: [Int: ResultRowView] {
        Dictionary(uniqueKeysWithValues: pool.filter { !$0.isHidden }.map { ($0.index, $0) })
    }

    /// Row views created so far: the pool grows only when a screenful needs more.
    var poolSize: Int { pool.count }
    /// The items that have row views now.
    private var tiled: Range<Int> = 0..<0

    init(capacity: Int) {
        super.init(frame: .zero)
        highlight.isHidden = true
        addSubview(highlight)
        addRows(capacity)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    private func addRows(_ count: Int) {
        for _ in 0..<count {
            let row = ResultRowView()
            row.isHidden = true
            row.onClick = { [unowned self, unowned row] in onClick(row.index) }
            pool.append(row)
            addSubview(row)
        }
    }

    /// Shows `items`, touching only rows whose content changed.
    func update(_ items: [Row]) {
        self.items = items
        let height = Self.height(forRows: items.count)
        if frame.height != height {
            setFrameSize(NSSize(width: frame.width, height: height))
        }
        tile(force: true)
    }

    // MARK: - Tiling

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibleAreaChanged), name: name, object: clip)
        }
    }

    @objc private func visibleAreaChanged() {
        tile(force: false)
    }

    /// The items in or near the visible part of the list.
    private func visibleItems() -> Range<Int> {
        guard !items.isEmpty else { return 0..<0 }
        let visible = (superview as? NSClipView)?.bounds ?? bounds
        let top = visible.minY
        let bottom = top + max(visible.height, Self.fallbackVisibleHeight)
        let stride = Self.rowHeight + Self.rowSpacing
        let first = max(Int(floor((top - Self.inset) / stride)) - Self.overscan, 0)
        let last = min(Int(ceil((bottom - Self.inset) / stride)) + Self.overscan, items.count)
        return first..<max(first, last)
    }

    /// Gives the visible items row views, and hides the rest of the pool. `force` sets every
    /// visible row (the items changed); otherwise only rows that came into view (a scroll).
    private func tile(force: Bool) {
        let range = visibleItems()
        guard force || range != tiled else { return }
        if range.count > pool.count { addRows(range.count - pool.count) }
        var used = Set<Int>()
        for index in range {
            let slot = index % pool.count
            used.insert(slot)
            let row = pool[slot]
            if force || row.index != index || row.isHidden {
                row.index = index
                row.configure(with: items[index])
                let frame = rowFrame(at: index)
                if row.frame != frame { row.frame = frame }
                if row.isHidden { row.isHidden = false }
            }
        }
        for (slot, row) in pool.enumerated() where !used.contains(slot) && !row.isHidden {
            row.isHidden = true
        }
        tiled = range
    }

    /// Highlights row `index`, sliding the highlight there when `animated` (the selection
    /// moved) or jumping when not (new results replaced the rows).
    func select(_ index: Int?, animated: Bool) {
        let index = index.flatMap { $0 < items.count ? $0 : nil }
        guard let index else {
            highlight.isHidden = true
            selectedIndex = nil
            return
        }
        let target = rowFrame(at: index)
        if animated && !highlight.isHidden && highlight.frame != target {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                highlight.animator().frame = target
            }
        } else {
            highlight.layer?.removeAllAnimations()
            highlight.frame = target
        }
        highlight.isHidden = false
        selectedIndex = index
        reveal(target.insetBy(dx: 0, dy: -Self.inset))
    }

    /// Scrolls the minimum distance to show `rect`, immediately. `scrollToVisible` animates,
    /// and key repeat outpaces the animation, so queued scrolls overshoot the selection.
    private func reveal(_ rect: NSRect) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        let visibleHeight = clip.bounds.height
        var y = clip.bounds.origin.y
        if rect.minY < y {
            y = rect.minY
        } else if rect.maxY > y + visibleHeight {
            y = rect.maxY - visibleHeight
        }
        y = max(0, min(y, bounds.height - visibleHeight))
        guard y != clip.bounds.origin.y else { return }
        clip.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let stride = Self.rowHeight + Self.rowSpacing
        let index = Int(floor((point.y - Self.inset) / stride))
        if items.indices.contains(index), rowFrame(at: index).contains(point) {
            onHover(index)
        }
    }

    // Rows are positioned whenever the list is resized, rather than in `layout()`, which a
    // frame-based document view isn't guaranteed to receive.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { layoutRows() }
    }

    private func layoutRows() {
        for row in pool where !row.isHidden {
            row.frame = rowFrame(at: row.index)
        }
        if let selectedIndex { highlight.frame = rowFrame(at: selectedIndex) }
    }

    private func rowFrame(at index: Int) -> NSRect {
        NSRect(
            x: Self.inset,
            y: Self.inset + CGFloat(index) * (Self.rowHeight + Self.rowSpacing),
            width: max(bounds.width - Self.inset * 2, 0),
            height: Self.rowHeight
        )
    }
}

/// Icon and title, with the highlighted characters (such as the letters that matched the
/// query) in bold, plus grey detail text, an optional grey subtitle line below the title and,
/// at the trailing edge, a shortcut. Laid out with
/// frames, which is cheaper than constraints for a view this simple.
final class ResultRowView: NSView {
    private static let nameFont = NSFont.systemFont(ofSize: 14)
    private static let matchFont = NSFont.systemFont(ofSize: 14, weight: .bold)

    var onClick: () -> Void = {}
    /// The item this row shows.
    var index = 0

    private let icon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")
    /// What the row shows; readable for tests.
    private(set) var row: ResultsListView.Row?

    init() {
        super.init(frame: .zero)
        nameLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        shortcutLabel.font = .systemFont(ofSize: 12)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.alignment = .right
        for view in [icon, nameLabel, detailLabel, subtitleLabel, shortcutLabel] { addSubview(view) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func configure(with row: ResultsListView.Row) {
        guard row != self.row else { return }
        let item = row.result
        if self.row?.result.icon != item.icon {
            icon.image = Self.image(for: item.icon)
        }
        self.row = row
        nameLabel.attributedStringValue = Self.name(item.title, bolding: item.highlightedIndices)
        detailLabel.stringValue = item.detail ?? ""
        detailLabel.isHidden = item.detail == nil
        subtitleLabel.stringValue = item.subtitle ?? ""
        subtitleLabel.isHidden = item.subtitle == nil
        shortcutLabel.stringValue = row.shortcut ?? ""
        shortcutLabel.isHidden = row.shortcut == nil
        needsLayout = true
    }

    private static func image(for icon: ResultIcon) -> NSImage? {
        switch icon {
        case .file(let path):
            IconCache.shared.icon(for: path)
        case .symbol(let name):
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 22, weight: .regular))
        case .tile(let name, let tint):
            TileIcon.image(symbol: name, tint: tint)
        }
    }

    /// `name` with the characters at `indices` (Character offsets) in bold.
    private static func name(_ name: String, bolding indices: [Int]) -> NSAttributedString {
        let text = NSMutableAttributedString(string: name, attributes: [
            .font: nameFont,
            .foregroundColor: NSColor.labelColor,
        ])
        guard !indices.isEmpty else { return text }
        let matched = Set(indices)
        var offset = 0
        for (index, character) in name.enumerated() {
            let length = character.utf16.count
            if matched.contains(index) {
                text.addAttribute(.font, value: matchFont, range: NSRange(location: offset, length: length))
            }
            offset += length
        }
        return text
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }

    override func layout() {
        super.layout()
        let textX: CGFloat = 54
        var maxX = bounds.width - 12
        let centerY = (bounds.height - 18) / 2
        // With a subtitle, the title line moves up and the subtitle sits below it.
        let y = subtitleLabel.isHidden ? centerY : centerY + 8
        if !shortcutLabel.isHidden {
            let width = ceil(shortcutLabel.intrinsicContentSize.width) + 4
            shortcutLabel.frame = NSRect(x: maxX - width, y: centerY, width: width, height: 17)
            maxX -= width + 12
        }
        icon.frame = NSRect(x: 10, y: (bounds.height - 32) / 2, width: 32, height: 32)
        var nameWidth = max(maxX - textX, 0)
        if !detailLabel.isHidden {
            nameWidth = min(ceil(nameLabel.attributedStringValue.size().width) + 4, nameWidth * 0.6)
            let detailX = textX + nameWidth + 6
            detailLabel.frame = NSRect(x: detailX, y: y, width: max(maxX - detailX, 0), height: 17)
        }
        nameLabel.frame = NSRect(x: textX, y: y, width: nameWidth, height: 18)
        if !subtitleLabel.isHidden {
            subtitleLabel.frame = NSRect(x: textX, y: y - 16, width: max(maxX - textX, 0), height: 14)
        }
    }
}

/// The rounded highlight behind the selected row or cell.
final class SelectionHighlight: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var wantsUpdateLayer: Bool { true }

    // Runs with the view's appearance current, so the color follows light and dark.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
    }
}
