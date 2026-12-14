import CoreGraphics
import Foundation

/// A row of a list of a Space's tabs as it's drawn, for `SidebarDropLayout` to find where a drag
/// over it lands.
public enum SidebarDropRow: Hashable, Sendable {
    case tile(UUID)
    /// Where a tab dragged among the tiles will go, drawn as a tile there while the drag is.
    case tileSlot
    /// A tab, folder or live folder of the pinned list, not one in a folder. `isOpen`: a folder showing
    /// its tabs. A live folder is one row with its own rows, never dropped into.
    case pinned(UUID, isFolder: Bool, isOpen: Bool)
    /// New Tab, between the pinned list and the other tabs.
    case newTab
    /// One of the other tabs or their folders, not one in a folder.
    case listed(UUID, isFolder: Bool, isOpen: Bool)
    /// A tab in an open folder.
    case inFolder(UUID, folder: UUID)
    /// Where tiles go while there are none, shown during a drag.
    case emptyTiles
    /// Where the pinned list goes while it's empty, shown during a drag.
    case emptyPinnedList

    /// What a row's frame is kept under: the same while it's the same row, open or closed.
    public enum Key: Hashable, Sendable {
        case id(UUID)
        case newTab, tileSlot, emptyTiles, emptyPinnedList
    }

    public var key: Key {
        switch self {
        case .tile(let id), .pinned(let id, _, _), .listed(let id, _, _), .inFolder(let id, _): .id(id)
        case .newTab: .newTab
        case .tileSlot: .tileSlot
        case .emptyTiles: .emptyTiles
        case .emptyPinnedList: .emptyPinnedList
        }
    }

    /// A Space's rows as the list draws them, in order: its tiles and the slot among them (else where
    /// they'd go), its pinned
    /// list with the live folders shown (else where it'd go), New Tab, its other tabs (`listed`).
    public static func rows(tiles: [Tab], pinned: [PinnedEntry], listed: [SidebarItem]) -> [SidebarDropRow] {
        var rows: [SidebarDropRow] = tiles.isEmpty ? [.emptyTiles] : tiles.map { .tile($0.id) } + [.tileSlot]
        if pinned.isEmpty { rows.append(.emptyPinnedList) }
        for entry in pinned {
            switch entry {
            case .item(let item): rows += Self.rows(of: item, pinned: true)
            case .liveFolder(let folder): rows.append(.pinned(folder.id, isFolder: false, isOpen: false))
            }
        }
        rows.append(.newTab)
        rows += listed.flatMap { Self.rows(of: $0, pinned: false) }
        return rows
    }

    /// The rows a tab or folder of the pinned list (`pinned`) or of the other tabs is drawn as: a
    /// folder's own, then its tabs' while it's open.
    public static func rows(of item: SidebarItem, pinned: Bool) -> [SidebarDropRow] {
        switch item {
        case .tab(let tab):
            return [pinned ? .pinned(tab.id, isFolder: false, isOpen: false) : .listed(tab.id, isFolder: false, isOpen: false)]
        case .folder(let folder, let tabs):
            let own: SidebarDropRow = pinned ? .pinned(folder.id, isFolder: true, isOpen: folder.isOpen)
                : .listed(folder.id, isFolder: true, isOpen: folder.isOpen)
            return [own] + (folder.isOpen ? tabs.map { .inFolder($0.id, folder: folder.id) } : [])
        case .split(let split, _):
            // One row, its panes side by side in it.
            return [pinned ? .pinned(split.id, isFolder: false, isOpen: false) : .listed(split.id, isFolder: false, isOpen: false)]
        }
    }
}

/// Where a drag lands and how the list shows it.
public struct SidebarDropPlan: Equatable, Sendable {
    public enum Indicator: Equatable, Sendable {
        /// A line across the list between rows, from `minX` to `maxX`.
        case line(y: CGFloat, minX: CGFloat, maxX: CGFloat)
        /// The grid as it'll be: the slot where it goes (`SidebarDropRow.tileSlot`), the dragged tile out
        /// of its own place.
        case tileSlot
        /// The row it goes into, lit: a folder, or an empty place.
        case into(CGRect)
        /// The tab or split it's dropped onto shows the split it'll make, a place for it on the drop's
        /// side (`SidebarDrop.split(with:side:)`): drawn by that row.
        case splitSlot
    }

    public let drop: SidebarDrop
    public let indicator: Indicator
    /// A closed folder held over, to open if the drag stays.
    public let springLoads: UUID?

    public init(drop: SidebarDrop, indicator: Indicator, springLoads: UUID? = nil) {
        self.drop = drop
        self.indicator = indicator
        self.springLoads = springLoads
    }
}

/// Finds where a drag lands from the pointer and the rows as drawn (in display order, each with its
/// frame). Level with the tiles, before the tile whose left half it's on, or after the one whose right
/// half it's on; over the slot, where the slot is. Over a row, before it in its top
/// half, after it in its bottom half; over a folder's middle half (a tab dragged), into the folder; over
/// the middle half of one of the other tabs or a split that `canSplitOnto` allows (a tab dragged), onto it
/// to split, on the side of it the pointer's on.
/// A dragged folder or live folder treats any folder with its tabs as one row. Above or between rows, the nearest
/// one's edge; in the space under the list, last among the other tabs.
public enum SidebarDropLayout {
    public static func plan(at point: CGPoint, rows: [(row: SidebarDropRow, frame: CGRect)], dragging: SidebarDrag,
                            indent: CGFloat, canSplitOnto: (UUID, SplitSide) -> Bool = { _, _ in false }) -> SidebarDropPlan? {
        let cells = rows.filter(\.row.isTileCell)
        if let first = cells.first {
            let grid = cells.dropFirst().reduce(first.frame) { $0.union($1.frame) }
            // Anywhere across, past the last tile too, and above (the list's top padding).
            if point.y <= grid.maxY + 4 {
                return tilePlan(at: point, cells: cells, dragging: dragging)
            }
        }
        let list = listRows(rows.filter { !$0.row.isTileCell }, dragging: dragging)
        guard let index = nearest(to: point.y, in: list.map(\.frame)) else { return nil }
        let (row, frame) = list[index]
        // In the space under the list (the other tabs are always last): last among them, out of any folder.
        if index == list.count - 1, point.y > frame.maxY + 4 {
            return SidebarDropPlan(drop: .tabs(before: nil), indicator: .line(y: frame.maxY + 1, minX: frame.minX + 4, maxX: frame.maxX - 4))
        }
        let fraction = (point.y - frame.minY) / max(frame.height, 1)
        let lower = fraction >= 0.5
        let lineX = (minX: frame.minX + 4, maxX: frame.maxX - 4)
        func line(_ y: CGFloat, indented: Bool = false) -> SidebarDropPlan.Indicator {
            .line(y: y, minX: lineX.minX + (indented ? indent : 0), maxX: lineX.maxX)
        }
        let above = line(frame.minY - 1), below = line(frame.maxY + 1)

        switch row {
        case .tile, .tileSlot:
            return nil
        case .emptyTiles:
            return SidebarDropPlan(drop: .tiles(before: nil), indicator: .into(frame))
        case .emptyPinnedList:
            return SidebarDropPlan(drop: .pinnedList(before: nil), indicator: line(frame.midY))
        case .newTab:
            return lower
                ? SidebarDropPlan(drop: .tabs(before: next(after: index, in: list, section: .listed)), indicator: below)
                // Drawn under the row before it, above the line that ends the pinned list.
                : SidebarDropPlan(drop: .pinnedList(before: nil),
                                  indicator: index > 0 ? line(list[index - 1].frame.maxY + 1) : above)
        case .pinned(let id, let isFolder, let isOpen), .listed(let id, let isFolder, let isOpen):
            let section: Section = if case .pinned = row { .pinned } else { .listed }
            func before(_ anchor: UUID?) -> SidebarDrop {
                section == .pinned ? .pinnedList(before: anchor) : .tabs(before: anchor)
            }
            if isFolder, case .tab = dragging {
                if fraction < 0.25 { return SidebarDropPlan(drop: before(id), indicator: above) }
                if fraction < 0.75 {
                    return SidebarDropPlan(drop: .folder(id, before: nil), indicator: .into(frame),
                                           springLoads: isOpen ? nil : id)
                }
                if isOpen, index + 1 < list.count, case .inFolder(let first, let folder) = list[index + 1].row, folder == id {
                    return SidebarDropPlan(drop: .folder(id, before: first), indicator: line(frame.maxY + 1, indented: true))
                }
                return SidebarDropPlan(drop: before(next(after: index, in: list, section: section)), indicator: below)
            }
            let side: SplitSide = point.x < frame.midX ? .before : .after
            if section == .listed, !isFolder, case .tab = dragging, fraction >= 0.25, fraction < 0.75, canSplitOnto(id, side) {
                return SidebarDropPlan(drop: .split(with: id, side: side), indicator: .splitSlot)
            }
            return lower
                ? SidebarDropPlan(drop: before(next(after: index, in: list, section: section)), indicator: below)
                : SidebarDropPlan(drop: before(id), indicator: above)
        case .inFolder(let id, let folder):
            guard lower else {
                return SidebarDropPlan(drop: .folder(folder, before: id), indicator: line(frame.minY - 1, indented: true))
            }
            var after: UUID?
            if index + 1 < list.count, case .inFolder(let nextID, let nextFolder) = list[index + 1].row, nextFolder == folder {
                after = nextID
            }
            return SidebarDropPlan(drop: .folder(folder, before: after), indicator: line(frame.maxY + 1, indented: true))
        }
    }

    private enum Section { case pinned, listed }

    /// The tab or folder after the row at `index` in its section, not one in a folder; nil when it's last there.
    private static func next(after index: Int, in list: [(row: SidebarDropRow, frame: CGRect)], section: Section) -> UUID? {
        for (row, _) in list[(index + 1)...] {
            switch (row, section) {
            case (.inFolder, _): continue
            case (.pinned(let id, _, _), .pinned), (.listed(let id, _, _), .listed): return id
            default: return nil
            }
        }
        return nil
    }

    /// For a dragged folder or live folder, each folder and its tabs as one row (neither goes into one).
    private static func listRows(_ rows: [(row: SidebarDropRow, frame: CGRect)],
                                 dragging: SidebarDrag) -> [(row: SidebarDropRow, frame: CGRect)] {
        if case .tab = dragging { return rows }
        var merged: [(row: SidebarDropRow, frame: CGRect)] = []
        for entry in rows {
            if case .inFolder = entry.row, let last = merged.last {
                merged[merged.count - 1].frame = last.frame.union(entry.frame)
            } else {
                merged.append(entry)
            }
        }
        return merged
    }

    /// The frame `y` is in, else the nearest one by its top or bottom edge.
    private static func nearest(to y: CGFloat, in frames: [CGRect]) -> Int? {
        if let inside = frames.firstIndex(where: { $0.minY <= y && y < $0.maxY }) { return inside }
        return frames.indices.min { distance(y, frames[$0]) < distance(y, frames[$1]) }
    }

    private static func distance(_ y: CGFloat, _ frame: CGRect) -> CGFloat {
        y < frame.minY ? frame.minY - y : y - frame.maxY
    }

    /// The grid's cells (tiles and the slot) by where they're drawn, a line at a time. Over a tile's left
    /// half, before it; over its right half or past its line's end, before the tile after it (nil after
    /// the last); over the slot, where the slot is. Never before the dragged tile itself (drawn until the
    /// slot takes its place): before the one after it, which leaves it where it is.
    private static func tilePlan(at point: CGPoint, cells: [(row: SidebarDropRow, frame: CGRect)],
                                 dragging: SidebarDrag) -> SidebarDropPlan {
        let ordered = cells.sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
        var lines: [[Int]] = []
        for index in ordered.indices {
            if let last = lines.last?.last, abs(ordered[last].frame.minY - ordered[index].frame.minY) < 1 {
                lines[lines.count - 1].append(index)
            } else {
                lines.append([index])
            }
        }
        let frames = lines.map { line in line.dropFirst().reduce(ordered[line[0]].frame) { $0.union(ordered[$1].frame) } }
        let line = lines[nearest(to: point.y, in: frames)!]
        // The cell the pointer's on, nearest across its line; past the line's end, after its last.
        let at = line.firstIndex { point.x < ordered[$0].frame.maxX + 3.5 } ?? line.count - 1
        let cell = line[at]
        let isPastEnd = point.x >= ordered[cell].frame.maxX + 3.5
        // Before the first tile from `start` on that isn't the dragged one.
        func before(from start: Int) -> SidebarDropPlan {
            let anchor = ordered[start...].lazy.compactMap { entry -> UUID? in
                guard case .tile(let id) = entry.row, id != dragging.id else { return nil }
                return id
            }.first
            return SidebarDropPlan(drop: .tiles(before: anchor), indicator: .tileSlot)
        }
        if case .tileSlot = ordered[cell].row { return before(from: cell + 1) }
        return !isPastEnd && point.x < ordered[cell].frame.midX ? before(from: cell) : before(from: cell + 1)
    }
}

extension SidebarDropRow {
    /// A tile or the slot among them: a cell of the grid.
    var isTileCell: Bool {
        switch self {
        case .tile, .tileSlot: true
        default: false
        }
    }
}
