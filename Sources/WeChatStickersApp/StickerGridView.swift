import AppKit

/// Flipped grid container hosting `StickerTileView` cells. Kept as a plain
/// view (no NSCollectionView) for minimal overhead.
final class StickerGridView: NSView {
    static let columns = 4
    static let tileSize: CGFloat = 88
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 15

    /// Returns a configured tile for `index`, or nil if out of range.
    var tileProvider: ((Int) -> StickerTileView?)?

    private(set) var tiles: [StickerTileView] = []

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: - Layout math

    static func rowHeight() -> CGFloat {
        tileSize + spacing
    }

    static func contentHeight(for count: Int) -> CGFloat {
        guard count > 0 else { return inset * 2 }
        let rows = (count + columns - 1) / columns
        return inset * 2 + CGFloat(rows) * tileSize + CGFloat(rows - 1) * spacing
    }

    func frameForItem(at index: Int) -> NSRect {
        let column = index % Self.columns
        let row = index / Self.columns
        let x = Self.inset + CGFloat(column) * (Self.tileSize + Self.spacing)
        let y = Self.inset + CGFloat(row) * (Self.tileSize + Self.spacing)
        return NSRect(x: x, y: y, width: Self.tileSize, height: Self.tileSize)
    }

    /// 1-based display index of the item at `index`.
    func displayPosition(for index: Int) -> Int {
        index + 1
    }

    // MARK: - Tile management

    /// Removes all tiles and creates fresh ones for `count` items.
    func reloadTiles(count: Int) {
        for tile in tiles {
            tile.resetHover()
            tile.removeFromSuperview()
        }
        tiles.removeAll()
        guard count > 0, let provider = tileProvider else {
            invalidateIntrinsicContentSize()
            needsLayout = true
            return
        }
        tiles.reserveCapacity(count)
        for index in 0..<count {
            guard let tile = provider(index) else { break }
            tile.frame = frameForItem(at: index)
            addSubview(tile)
            tiles.append(tile)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// Creates tiles for indices `oldCount..<newCount` without disturbing
    /// existing tiles (used by "show more").
    func appendTiles(upTo newCount: Int) {
        guard let provider = tileProvider else { return }
        if newCount < tiles.count {
            reloadTiles(count: newCount)
            return
        }
        guard tiles.count < newCount else { return }
        tiles.reserveCapacity(newCount)
        for index in tiles.count..<newCount {
            guard let tile = provider(index) else { break }
            tile.frame = frameForItem(at: index)
            addSubview(tile)
            tiles.append(tile)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func tile(at index: Int) -> StickerTileView? {
        guard index >= 0, index < tiles.count else { return nil }
        return tiles[index]
    }

    override func layout() {
        super.layout()
        for (index, tile) in tiles.enumerated() {
            let frame = frameForItem(at: index)
            if tile.frame != frame {
                tile.frame = frame
            }
        }
    }

    /// Indices of items intersecting `rect` (in grid coordinates), including
    /// one row of overscan above and below.
    func indices(intersecting rect: NSRect) -> ClosedRange<Int>? {
        guard !tiles.isEmpty else { return nil }
        let overscan: CGFloat = Self.tileSize + Self.spacing
        let expanded = rect.insetBy(dx: 0, dy: -overscan)
        let rowHeight = Self.rowHeight()
        let minRow = max(0, Int(floor((expanded.minY - Self.inset) / rowHeight)))
        let maxRow = max(0, Int(floor((expanded.maxY - Self.inset) / rowHeight)))
        let first = minRow * Self.columns
        let last = min(tiles.count - 1, (maxRow + 1) * Self.columns - 1)
        guard first <= last, first < tiles.count else { return nil }
        return first...last
    }
}
