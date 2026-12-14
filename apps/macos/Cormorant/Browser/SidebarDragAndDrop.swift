import AppKit
import CormorantBrowser
import CormorantCore
import os
import SwiftUI
import UniformTypeIdentifiers

// Dragging tabs and folders in the sidebar: reordering, pinning (up into the tiles or the pinned
// list), unpinning (down among the other tabs), into and out of folders. Where a drag lands is
// CormorantCore's (`SidebarDropLayout`, `BrowserState.drop`); here are the rows' frames, the drop
// delegate over a Space's list, and the line that shows where it'll go. Only this app's own drags.

extension UTType {
    /// A tab or folder dragged in the sidebar; never leaves the app (declared in Info.plist).
    static let cormorantSidebarItem = UTType(exportedAs: "dev.baldyeagle.cormorant.sidebar-item")
}

/// A Space page's drag in progress: the rows' frames, what's dragged, where it would land, and
/// whether one is over it.
@Observable
final class SidebarDropState {
    /// The ID the latest sidebar drag started with, as SwiftUI asked the row for its drag.
    static var started: UUID?
    /// Where in a window (AppKit's, from its bottom-left) the mouse last went down, and which window:
    /// a drag starts where it went down, so the row there is what's dragged.
    static var lastPress: (point: CGPoint, window: Int)?
    /// Counts mouse-downs: a drag is one press's, whatever it passes over.
    static var presses = 0
    /// Keeps `lastPress`; made the first time a sidebar shows.
    static let pressMonitor: Any? = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
        let press = (point: event.locationInWindow, window: event.windowNumber)
        MainActor.assumeIsolated {
            lastPress = press
            presses += 1
            started = nil
        }
        return event
    }

    /// `lastPress` from the top-left of its window's content, as SwiftUI's frames are.
    static var pressInWindow: CGPoint? {
        guard let press = lastPress, let content = NSApp.window(withWindowNumber: press.window)?.contentView else { return nil }
        return CGPoint(x: press.point.x, y: content.bounds.height - press.point.y)
    }

    /// The coordinate space of a Space page's list (its scroll view), rows' frames and the pointer.
    nonisolated static let space = "SidebarDrop"
    static let log = Logger(subsystem: "dev.baldyeagle.cormorant", category: "SidebarDrop")

    /// What the drag over the list carries; kept as it leaves the list and comes back.
    var dragging: SidebarDrag?
    /// The press (`presses`) `dragging` was found for: a later one is another drag.
    @ObservationIgnored var draggingPress: Int?
    /// Where the pointer was last over the list.
    @ObservationIgnored var location: CGPoint = .zero
    /// Where the pointer is over the list while a drag is: what's dragged is drawn there
    /// (`SidebarDragGhost`), not by the system, so it can take a tile's shape over the tiles.
    var pointer: CGPoint?
    /// A tile's size as the grid draws them.
    @ObservationIgnored var tileSize = CGSize(width: 70, height: 40)
    /// The list's frame in the window, for the dev bridge to drop at a window point.
    @ObservationIgnored var listFrame: CGRect = .zero

    #if DEBUG
    /// Each Space page's drop state, for the dev bridge.
    static var pages: [UUID: SidebarDropState] = [:]
    #endif
    /// Where the drag over the list would land, and how that shows.
    var plan: SidebarDropPlan?
    /// A drag of this app's is over the list: empty places show, for it to land in.
    var isOver = false

    /// Each drawn row's frame by the row's identity (a folder's stays put as it opens or closes), from
    /// each view drawing it: a row moving to another section (a tab pinned, a tile into the list) is
    /// drawn anew there while the old one goes, and the newest one counts. Not observed: it changes as
    /// the list scrolls.
    @ObservationIgnored private var frames: [SidebarDropRow.Key: [UUID: (order: Int, frame: CGRect)]] = [:]
    @ObservationIgnored private var appearances = 0
    /// When the last tick on the trackpad was.
    @ObservationIgnored var lastTick: ContinuousClock.Instant?
    /// Where the pointer was as the drop target was last worked out.
    @ObservationIgnored var lastLocation: CGPoint?
    /// Opens a closed folder held under the drag.
    @ObservationIgnored private var springing: (folderID: UUID, task: Task<Void, Never>)?
    /// Closed folders shown open while the drag is in them (sprung open), never opened for good
    /// (that's saved and synced) unless the drag lands in one.
    var springOpen: Set<UUID> = []

    /// The tab or folder as the list shows it during the drag: a folder sprung open, open.
    func showing(_ item: SidebarItem) -> SidebarItem {
        guard case .folder(var folder, let tabs) = item, !folder.isOpen, springOpen.contains(folder.id) else { return item }
        folder.isOpen = true
        return .folder(folder, tabs: tabs)
    }

    func showing(_ entry: PinnedEntry) -> PinnedEntry {
        if case .item(let item) = entry { .item(showing(item)) } else { entry }
    }

    /// The tab, folder or live folder whose row or tile is at `point` in the list, the innermost if
    /// more than one (a live folder's whole section holds its header).
    func item(at point: CGPoint) -> UUID? {
        var found: (id: UUID, area: CGFloat)?
        for key in frames.keys {
            guard case .id(let id) = key, let frame = frame(of: key), frame.contains(point) else { continue }
            let area = frame.width * frame.height
            if found.map({ area < $0.area }) ?? true { found = (id, area) }
        }
        return found?.id
    }

    func frame(of key: SidebarDropRow.Key) -> CGRect? {
        frames[key]?.values.filter { !$0.frame.isNull }.max { $0.order < $1.order }?.frame
    }

    /// A view drawing the row has come: it counts over any before it once it has a frame.
    func appear(_ key: SidebarDropRow.Key, view: UUID) {
        appearances += 1
        frames[key, default: [:]][view] = (appearances, frames[key]?[view]?.frame ?? .null)
    }

    func report(_ key: SidebarDropRow.Key, view: UUID, frame: CGRect) {
        let order = frames[key]?[view]?.order ?? {
            appearances += 1
            return appearances
        }()
        frames[key, default: [:]][view] = (order, frame)
    }

    func disappear(_ key: SidebarDropRow.Key, view: UUID) {
        frames[key]?[view] = nil
        if frames[key]?.isEmpty == true { frames[key] = nil }
    }

    /// The drag has left the list (it may come back): nothing shows; the folders it opened close.
    func leave() {
        pointer = nil
        lastTick = nil
        lastLocation = nil
        plan = nil
        isOver = false
        springing?.task.cancel()
        springing = nil
        closeSprung(keeping: [])
    }

    /// The drag is over: dropped (`into`: the folder it went in, which stays open), or let go.
    func end(store: BrowserStore? = nil, into folderID: UUID? = nil) {
        if let folderID, springOpen.contains(folderID) { store?.setFolderOpen(folderID, true) }
        leave()
        dragging = nil
        draggingPress = nil
    }

    /// Closes the folders sprung open but those.
    func closeSprung(keeping kept: Set<UUID>) {
        let open = springOpen.intersection(kept)
        guard open != springOpen else { return }
        withAnimation(.snappy(duration: 0.22)) { springOpen = open }
    }

    /// Opens the folder if the drag stays on it for a moment.
    func springLoad(_ folderID: UUID?, store: BrowserStore) {
        guard springing?.folderID != folderID else { return }
        springing?.task.cancel()
        springing = nil
        guard let folderID else { return }
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, plan?.springLoads == folderID else { return }
            _ = withAnimation(.snappy(duration: 0.22)) { springOpen.insert(folderID) }
        }
        springing = (folderID, task)
    }
}

/// Where a drag over a Space's list lands, worked out afresh as it moves.
struct SidebarDropDelegate: DropDelegate {
    let store: BrowserStore
    let spaceID: UUID
    let drops: SidebarDropState
    let liveFolders: LiveFolders
    /// How far a folder's rows are set in, at the sidebar's density.
    let indent: CGFloat

    func validateDrop(info: DropInfo) -> Bool {
        return info.hasItemsConforming(to: [.cormorantSidebarItem])
    }

    func dropEntered(info: DropInfo) {
        drops.isOver = true
        drops.location = info.location
        drops.pointer = info.location
        // Found once a drag: coming back to the list, the rows may have moved from under where it
        // started (a folder sprang open, the list scrolled).
        if drops.dragging == nil || drops.draggingPress != SidebarDropState.presses {
            drops.dragging = pressedItem().flatMap(drag(for:)) ?? SidebarDropState.started.flatMap(drag(for:))
            drops.draggingPress = SidebarDropState.presses
        }
        #if DEBUG
        SidebarDropState.log.notice("Drag over the list: \(String(describing: drops.dragging), privacy: .public) (pressed \(String(describing: pressedItem()), privacy: .public), started \(String(describing: SidebarDropState.started), privacy: .public))")
        #endif
        update()
    }

    /// What's under where the mouse went down in this list, if it did.
    private func pressedItem() -> UUID? {
        guard let press = SidebarDropState.pressInWindow, drops.listFrame.contains(press) else { return nil }
        return drops.item(at: CGPoint(x: press.x - drops.listFrame.minX, y: press.y - drops.listFrame.minY))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        drops.location = info.location
        drops.pointer = info.location
        update()
        return DropProposal(operation: drops.plan == nil ? .forbidden : .move)
    }

    func dropExited(info: DropInfo) {
        #if DEBUG
        SidebarDropState.log.notice("Drag left the list at \(info.location.y, privacy: .public)")
        #endif
        drops.leave()
    }

    func performDrop(info: DropInfo) -> Bool {
        let into: UUID? = if case .folder(let folderID, _) = drops.plan?.drop { folderID } else { nil }
        defer { drops.end(store: store, into: into) }
        guard let drag = drops.dragging, let plan = drops.plan else { return false }
        let moved = store.drop(drag, at: plan.drop)
        // Dropped onto a tab to split with it: the split comes up, with what was dragged focused.
        if moved, case .split = plan.drop, case .tab(let tabID) = drag { store.activate(tabID) }
        #if DEBUG
        SidebarDropState.log.notice("Dropped \(String(describing: drag), privacy: .public) at \(String(describing: plan.drop), privacy: .public): \(moved)")
        #endif
        // Where it can go, even where it already is (nothing moves): taken, so it doesn't slide back.
        return true
    }

    func drag(for id: UUID) -> SidebarDrag? { Self.drag(for: id, store: store, spaceID: spaceID) }

    #if DEBUG
    /// For the dev bridge: a drag of `id` held at `location` (the list's points), as `dropEntered`
    /// and `dropUpdated` would see it; then, if `perform`, let go there, or if `hold`, keep it held (for
    /// a look at the list) until the next probe. Returns where it lands.
    func probe(_ id: UUID?, at location: CGPoint, perform: Bool, hold: Bool = false) async -> (plan: SidebarDropPlan?, moved: Bool?, dragged: SidebarDrag?) {
        SidebarDropState.started = id
        drops.isOver = true
        drops.location = location
        drops.pointer = location
        // No ID: what's where the mouse last went down, as a real drag would find it.
        drops.dragging = id.flatMap(drag(for:)) ?? pressedItem().flatMap(drag(for:))
        let dragged = drops.dragging
        update()
        // Empty places come up as a drag arrives: let them draw, then look again.
        try? await Task.sleep(for: .milliseconds(400))
        update()
        let plan = drops.plan
        if hold { return (plan, nil, dragged) }
        guard perform else {
            drops.end()
            return (plan, nil, dragged)
        }
        guard let drag = drops.dragging, let plan else {
            drops.end()
            return (plan, false, dragged)
        }
        drops.end()
        return (plan, store.drop(drag, at: plan.drop), dragged)
    }
    #endif

    /// The tab, folder or live folder with this ID, if it's of this Space (a drag can outlast a switch of Spaces).
    private static func drag(for id: UUID, store: BrowserStore, spaceID: UUID) -> SidebarDrag? {
        let state = store.state
        let drag: SidebarDrag? = if state.tab(id) != nil { .tab(id) }
            else if state.folder(id) != nil { .folder(id) }
            else if state.liveFolder(id) != nil { .liveFolder(id) }
            else if state.split(id) != nil { .split(id) }
            else { nil }
        return drag.flatMap { state.spaceID(of: $0) == spaceID ? $0 : nil }
    }

    private func update() {
        guard drops.isOver, let drag = drops.dragging else {
            if drops.plan != nil { drops.plan = nil }
            return
        }
        let plan = plan(for: drag, at: drops.location)
        // A tick on the trackpad each time where it'd land moves, as Arc gives: the line to another
        // gap, the tiles' gap to another place, a folder lit. Only for the pointer's own moves (not the
        // list reflowing under it, as the tiles' gap closes) and not closer than 70 ms, which the
        // trackpad gives as one buzz: crossing a folder fast passes three places in as many frames.
        let moved = drops.lastLocation != drops.location
        drops.lastLocation = drops.location
        if let drop = plan?.drop, drop != drops.plan?.drop, moved {
            let now = ContinuousClock.now
            if drops.lastTick.map({ now - $0 >= .milliseconds(70) }) ?? true {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                drops.lastTick = now
                #if DEBUG
                SidebarDropState.log.notice("Tick: \(String(describing: drop), privacy: .public) at \(drops.location.y, privacy: .public)")
                #endif
            }
        }
        // A folder sprung open closes once the drag's gone from it.
        drops.closeSprung(keeping: Set(drops.springOpen.filter { id in
            if plan?.springLoads == id { return true }
            if case .folder(id, _) = plan?.drop { return true }
            return false
        }))
        if drops.plan != plan { drops.plan = plan }
        drops.springLoad(plan?.springLoads, store: store)
    }

    private func plan(for drag: SidebarDrag, at location: CGPoint) -> SidebarDropPlan? {
        let state = store.state
        guard let plan = SidebarDropLayout.plan(at: location, rows: rows(), dragging: drag, indent: indent,
                                                canSplitOnto: { state.canDrop(drag, at: .split(with: $0, side: $1)) }),
              state.canDrop(drag, at: plan.drop) else { return nil }
        return plan
    }

    /// The Space's rows as drawn now, in order, with their frames.
    private func rows() -> [(row: SidebarDropRow, frame: CGRect)] {
        let rows = SidebarDropRow.rows(tiles: store.state.tilePins(inSpace: spaceID),
                                       pinned: store.pinnedEntries(inSpace: spaceID, shown: liveFolders).map(drops.showing),
                                       listed: store.listedItems(inSpace: spaceID).map(drops.showing))
        // Rows not drawn (an empty place while it doesn't show) have no frame.
        return rows.compactMap { row in drops.frame(of: row.key).map { (row, $0) } }
    }
}

extension View {
    /// Reports the row's frame for working out where a drag over the list lands.
    func sidebarDropRow(_ row: SidebarDropRow, in drops: SidebarDropState) -> some View {
        modifier(SidebarDropRowFrame(key: row.key, drops: drops))
    }

    /// Lets the tab or folder be dragged within the sidebar. The system draws nothing under the
    /// pointer: the list draws what's dragged (`SidebarDragGhost`).
    func sidebarDrag(_ drag: SidebarDrag) -> some View {
        onDrag {
            SidebarDropState.started = drag.id
            #if DEBUG
            SidebarDropState.log.notice("Drag started: \(String(describing: drag), privacy: .public)")
            #endif
            let provider = NSItemProvider()
            let id = Data(drag.id.uuidString.utf8)
            provider.registerDataRepresentation(for: .cormorantSidebarItem, visibility: .ownProcess) { done in
                done(id, nil)
                return nil
            }
            return provider
        } preview: {
            Color.clear.frame(width: 1, height: 1)
        }
    }
}

/// Tells the drop state where this view draws its row.
private struct SidebarDropRowFrame: ViewModifier {
    let key: SidebarDropRow.Key
    let drops: SidebarDropState
    @State private var view = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDropState.space)) } action: {
                drops.report(key, view: view, frame: $0)
            }
            .onAppear { drops.appear(key, view: view) }
            .onDisappear { drops.disappear(key, view: view) }
    }
}

extension BrowserStore {
    /// The Space's pinned list with the live folders whose source's switch is on.
    func pinnedEntries(inSpace spaceID: UUID, shown liveFolders: LiveFolders) -> [PinnedEntry] {
        state.pinnedEntries(inSpace: spaceID).filter { entry in
            if case .liveFolder(let folder) = entry { liveFolders.isEnabled(folder) } else { true }
        }
    }
}

/// What's dragged, under the pointer while it's over the list: a tile over the tiles (the gap it'll
/// fill opened under it), else a row. Drawn here rather than by the system, which can't change its
/// shape partway.
struct SidebarDragGhost: View {
    let drops: SidebarDropState
    let store: BrowserStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sidebarRow) private var sidebarRow

    var body: some View {
        if let pointer = drops.pointer, let drag = drops.dragging {
            let isTile = if case .tiles = drops.plan?.drop, case .tab = drag { true } else { false }
            // Over a tab or split to split with, just its icon, so the place it'd go shows.
            let isOntoSplit = if case .split = drops.plan?.drop { true } else { false }
            let size = isTile ? drops.tileSize
                : isOntoSplit ? CGSize(width: 34, height: 26) : CGSize(width: 220, height: sidebarRow.height)
            ZStack {
                if isTile || isOntoSplit, case .tab(let tabID) = drag, let tab = store.state.tab(tabID) {
                    Favicon(url: tab.pinnedURL ?? tab.url, store: store, size: isTile ? 20 : 14)
                        .transition(.opacity)
                } else {
                    row(for: drag)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
            }
            .animation(.snappy(duration: 0.18)) { content in
                content
                    .frame(width: size.width, height: size.height)
                    .background(fill(isTile: isTile), in: .rect(cornerRadius: isTile ? 10 : 8))
                    .clipShape(.rect(cornerRadius: isTile ? 10 : 8))
            }
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .position(pointer)
        }
    }

    private func fill(isTile: Bool) -> Color {
        if colorScheme == .dark { Color(white: isTile ? 0.55 : 0.3, opacity: isTile ? 0.55 : 0.85) }
        else { Color(white: 1, opacity: 0.9) }
    }

    @ViewBuilder
    private func row(for drag: SidebarDrag) -> some View {
        let state = store.state
        HStack(spacing: sidebarRow.spacing) {
            switch drag {
            case .tab(let id):
                if let tab = state.tab(id) {
                    Favicon(url: tab.url, store: store, size: sidebarRow.favicon)
                    Text(tab.isPinned ? tab.pinName : tab.displayTitle)
                }
            case .folder(let id):
                if let folder = state.folder(id) {
                    FolderGlyph(icon: folder.icon, isOpen: false)
                    Text(folder.name).fontWeight(sidebarRow.folderWeight)
                }
            case .liveFolder(let id):
                if let folder = state.liveFolder(id) {
                    LiveFolderGlyph(icon: folder.icon, isOpen: false)
                    Text(folder.name).fontWeight(sidebarRow.folderWeight)
                }
            case .split(let id):
                let tabs = state.tabs(inSplit: id)
                HStack(spacing: 4) {
                    ForEach(tabs) { Favicon(url: $0.url, store: store) }
                }
                Text(tabs.map(\.displayTitle).joined(separator: " · "))
            }
        }
        .lineLimit(1)
        .font(.system(size: sidebarRow.fontSize))
    }
}

/// Where a drag over the list would land: a line between rows, or the row it goes into lit. Among the
/// tiles the grid shows it itself (`TileGrid`).
struct SidebarDropIndicator: View {
    let indicator: SidebarDropPlan.Indicator
    @Environment(\.spaceTint) private var tint

    var body: some View {
        switch indicator {
        case .line(let y, let minX, let maxX):
            HStack(spacing: 0) {
                Circle().strokeBorder(tint, lineWidth: 2).frame(width: 8, height: 8)
                Capsule().fill(tint).frame(height: 2)
            }
            .frame(width: maxX - minX + 4)
            .position(x: (minX + maxX) / 2 - 2, y: y)
        case .tileSlot, .splitSlot:
            EmptyView()
        case .into(let frame):
            RoundedRectangle(cornerRadius: 8)
                .fill(tint.opacity(0.14))
                .strokeBorder(tint, lineWidth: 1.5)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
        }
    }
}

/// Where the first tile goes while there are none, shown while a drag that can go there is over the
/// list: a tile's place in the grid, with the dragged tab's icon faint in it.
struct EmptyTileSlot: View {
    let drag: SidebarDrag?
    let context: SidebarContext

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) {
            TileSlot(drag: drag, context: context)
                .sidebarDropRow(.emptyTiles, in: context.drops)
        }
        .transition(.opacity)
    }
}

/// A tile's place for a dragged tab, with its icon faint in it.
struct TileSlot: View {
    let drag: SidebarDrag?
    let context: SidebarContext
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(colorScheme == .dark ? .white.opacity(0.06) : .white.opacity(0.5))
            .frame(height: 40)
            .overlay {
                if case .tab(let tabID) = drag, let tab = context.store.state.tab(tabID) {
                    Favicon(url: tab.pinnedURL ?? tab.url, store: context.store, size: 20).opacity(0.5)
                }
            }
    }
}
