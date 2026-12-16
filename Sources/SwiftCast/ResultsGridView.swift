import AppKit
import SwiftCastPluginKit

/// A plugin's view drawn as a grid (`ViewLayout.grid`): each cell shows its row's title large,
/// such as an emoji.
///
/// Works like `ResultsListView`: the grid is sized for every item, but only the cells in or
/// near the visible part of the scroll view have views, taken from a pool that grows to a
/// screenful and is then reused, and one highlight slides to the selected cell.
final class ResultsGridView: NSView {
    static let cellHeight: CGFloat = 52
    /// Narrowest a cell gets; the columns share the width left over.
    static let minCellWidth: CGFloat = 56
    static let inset: CGFloat = 8
    /// Rows of cells set beyond each edge of the visible part.
    private static let overscan = 1
    private static let fallbackVisibleHeight: CGFloat = 800

    var onClick: (Int) -> Void = { _ in }
    /// Called when the mouse moves onto a cell; only real movement reports.
    var onHover: (Int) -> Void = { _ in }

    /// Cells per row at the current width.
    private(set) var columns = 1

    private var pool: [GridCellView] = []
    private var items: [ResultItem] = []
    let highlight = SelectionHighlight()
    private(set) var selectedIndex: Int?

    /// The cell views on show, by item index; for tests.
    var shownCells: [Int: GridCellView] {
        Dictionary(uniqueKeysWithValues: pool.filter { !$0.isHidden }.map { ($0.index, $0) })
    }

    init() {
        super.init(frame: .zero)
        highlight.isHidden = true
        addSubview(highlight)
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

    private var cellWidth: CGFloat {
        max(bounds.width - Self.inset * 2, 0) / CGFloat(columns)
    }

    private var rowCount: Int {
        (items.count + columns - 1) / columns
    }

    private func height() -> CGFloat {
        Self.inset * 2 + CGFloat(rowCount) * Self.cellHeight
    }

    /// Shows `items`, touching only cells whose content changed.
    func update(_ items: [ResultItem]) {
        self.items = items
        let height = height()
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

    private var tiled: Range<Int> = 0..<0

    /// The items in or near the visible rows.
    private func visibleItems() -> Range<Int> {
        guard !items.isEmpty else { return 0..<0 }
        let visible = (superview as? NSClipView)?.bounds ?? bounds
        let top = visible.minY
        let bottom = top + max(visible.height, Self.fallbackVisibleHeight)
        let firstRow = max(Int(floor((top - Self.inset) / Self.cellHeight)) - Self.overscan, 0)
        let lastRow = Int(ceil((bottom - Self.inset) / Self.cellHeight)) + Self.overscan
        let first = min(firstRow * columns, items.count)
        return first..<max(first, min(lastRow * columns, items.count))
    }

    /// Gives the visible items cell views and hides the rest of the pool. `force` sets every
    /// visible cell (the items changed); otherwise only cells that came into view.
    private func tile(force: Bool) {
        let range = visibleItems()
        guard force || range != tiled else { return }
        while pool.count < range.count {
            let cell = GridCellView()
            cell.isHidden = true
            cell.onClick = { [unowned self, unowned cell] in onClick(cell.index) }
            pool.append(cell)
            addSubview(cell)
        }
        var used = Set<Int>()
        for index in range {
            let slot = index % pool.count
            used.insert(slot)
            let cell = pool[slot]
            if force || cell.index != index || cell.isHidden {
                cell.index = index
                cell.configure(with: items[index])
                let frame = cellFrame(at: index)
                if cell.frame != frame { cell.frame = frame }
                if cell.isHidden { cell.isHidden = false }
            }
        }
        for (slot, cell) in pool.enumerated() where !used.contains(slot) && !cell.isHidden {
            cell.isHidden = true
        }
        tiled = range
    }

    /// Highlights cell `index`, sliding there when `animated`.
    func select(_ index: Int?, animated: Bool) {
        guard let index, index < items.count else {
            highlight.isHidden = true
            selectedIndex = nil
            return
        }
        let target = cellFrame(at: index)
        if animated && !highlight.isHidden && highlight.frame != target {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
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

    /// Scrolls the minimum distance to show `rect`, immediately (see `ResultsListView`).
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
        if let index = index(at: convert(event.locationInWindow, from: nil)) { onHover(index) }
    }

    private func index(at point: NSPoint) -> Int? {
        guard cellWidth > 0 else { return nil }
        let column = Int(floor((point.x - Self.inset) / cellWidth))
        let row = Int(floor((point.y - Self.inset) / Self.cellHeight))
        guard (0..<columns).contains(column), row >= 0 else { return nil }
        let index = row * columns + column
        return items.indices.contains(index) ? index : nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        guard widthChanged else { return }
        columns = max(Int((newSize.width - Self.inset * 2) / Self.minCellWidth), 1)
        let height = height()
        if frame.height != height { super.setFrameSize(NSSize(width: newSize.width, height: height)) }
        tile(force: true)
        if let selectedIndex { highlight.frame = cellFrame(at: selectedIndex) }
    }

    private func cellFrame(at index: Int) -> NSRect {
        NSRect(
            x: Self.inset + CGFloat(index % columns) * cellWidth,
            y: Self.inset + CGFloat(index / columns) * Self.cellHeight,
            width: cellWidth,
            height: Self.cellHeight
        )
    }
}

/// One cell of the grid: its row's title, large and centered.
final class GridCellView: NSView {
    private static let font = NSFont.systemFont(ofSize: 30)

    var onClick: () -> Void = {}
    /// The item this cell shows.
    var index = 0

    private let label = NSTextField(labelWithString: "")
    /// What the cell shows; readable for tests.
    private(set) var title: String?

    init() {
        super.init(frame: .zero)
        label.font = Self.font
        label.alignment = .center
        label.lineBreakMode = .byClipping
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func configure(with item: ResultItem) {
        guard item.title != title else { return }
        title = item.title
        label.stringValue = item.title
        label.setAccessibilityLabel(item.subtitle ?? item.title)
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }

    // Frame-based: positioned whenever the grid sizes the cell.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let height: CGFloat = 38
        label.frame = NSRect(x: 0, y: (newSize.height - height) / 2, width: newSize.width, height: height)
    }
}
