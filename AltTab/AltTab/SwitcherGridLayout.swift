import CoreGraphics

/// Where the switcher's cells go: a row-major grid that shows every window on open (07-07, old R10).
/// Pure value math, unit-tested; `SwitcherPanel` only applies it.
///
/// Rule: cells start at full size and shrink uniformly until the whole grid fits the available area
/// (about 85 % of the active screen). If even the minimum readable size does not fit, the grid keeps the
/// minimum size and scrolls vertically.
struct SwitcherGridLayout: Equatable {
    let columns: Int
    let rows: Int
    let cellSize: CGSize
    let spacing: CGFloat
    /// Size of the whole grid (may be taller than `visibleSize` when scrolling).
    let contentSize: CGSize
    /// Size of the area the panel shows: the content, clipped to the available height when scrolling.
    let visibleSize: CGSize
    /// True when the grid is taller than the available area at the minimum cell size.
    let scrolls: Bool

    /// Full-size cell (the phase-1 thumbnail size).
    static let fullCell = CGSize(width: 180, height: 160)
    /// Smallest readable cell: the labels keep their 50 points, the thumbnail keeps about 50.
    static let minimumScale: CGFloat = 0.65
    static let defaultSpacing: CGFloat = 12
    /// Shrink step between candidate scales.
    private static let step: CGFloat = 0.05

    /// Row and column of cell `index` (row-major).
    func position(of index: Int) -> (row: Int, column: Int) {
        (index / max(columns, 1), index % max(columns, 1))
    }

    /// Frame of cell `index` in a top-left-origin (flipped) content view.
    func frame(of index: Int) -> CGRect {
        let (row, column) = position(of: index)
        return CGRect(x: CGFloat(column) * (cellSize.width + spacing),
                      y: CGFloat(row) * (cellSize.height + spacing),
                      width: cellSize.width, height: cellSize.height)
    }

    /// Lays out `count` cells in `available` (content area, padding already removed).
    static func make(count: Int, available: CGSize, fullCell: CGSize = fullCell,
                     minimumScale: CGFloat = minimumScale, spacing: CGFloat = defaultSpacing) -> SwitcherGridLayout {
        guard count > 0 else {
            return SwitcherGridLayout(columns: 1, rows: 0, cellSize: fullCell, spacing: spacing,
                                      contentSize: .zero, visibleSize: .zero, scrolls: false)
        }
        var scale: CGFloat = 1
        while scale >= minimumScale - 0.0001 {
            let layout = grid(count: count, available: available, cell: scaled(fullCell, scale), spacing: spacing)
            if layout.contentSize.height <= available.height { return layout }
            scale -= step
        }
        // Even the minimum does not fit: keep it readable and scroll.
        let minimum = grid(count: count, available: available, cell: scaled(fullCell, minimumScale),
                           spacing: spacing)
        return SwitcherGridLayout(columns: minimum.columns, rows: minimum.rows, cellSize: minimum.cellSize,
                                  spacing: spacing, contentSize: minimum.contentSize,
                                  visibleSize: CGSize(width: minimum.contentSize.width, height: available.height),
                                  scrolls: true)
    }

    private static func scaled(_ size: CGSize, _ scale: CGFloat) -> CGSize {
        CGSize(width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down))
    }

    /// As many columns as fit the width (never more than `count`), then as many rows as needed.
    private static func grid(count: Int, available: CGSize, cell: CGSize, spacing: CGFloat) -> SwitcherGridLayout {
        let fitting = Int((available.width + spacing) / (cell.width + spacing))
        let columns = min(max(fitting, 1), count)
        let rows = (count + columns - 1) / columns
        let content = CGSize(width: CGFloat(columns) * cell.width + CGFloat(columns - 1) * spacing,
                             height: CGFloat(rows) * cell.height + CGFloat(rows - 1) * spacing)
        return SwitcherGridLayout(columns: columns, rows: rows, cellSize: cell, spacing: spacing,
                                  contentSize: content, visibleSize: content, scrolls: false)
    }
}
