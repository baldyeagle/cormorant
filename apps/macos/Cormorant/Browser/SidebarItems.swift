import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI

/// What the sidebar is renaming or choosing an icon for, one at a time.
@Observable
final class SidebarEditor {
    /// A tab or folder whose name is being edited.
    var renaming: UUID?
    /// A folder whose icon is being chosen.
    var pickingIcon: UUID?
}

/// What a sidebar row needs to know about the Space it's in.
struct SidebarContext {
    let store: BrowserStore
    let editor: SidebarEditor
    let drops: SidebarDropState
    /// The tab the Space shows, highlighted, unless a new tab is being composed.
    let shownTabID: UUID?
}

/// The tile pins, three to a row.
struct TileGrid: View {
    let tiles: [CormorantCore.Tab]
    let context: SidebarContext

    var body: some View {
        let cells = Self.cells(tiles: tiles, drops: context.drops)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) {
            ForEach(cells) { cell in
                switch cell {
                case .tile(let tab):
                    Tile(tab: tab, context: context)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { context.drops.tileSize = $0 }
                        .sidebarDropRow(.tile(tab.id), in: context.drops)
                        .sidebarDrag(.tab(tab.id))
                case .slot:
                    // A gap where it goes, as Arc leaves; what's dragged floats over it.
                    Color.clear
                        .frame(height: 40)
                        .sidebarDropRow(.tileSlot, in: context.drops)
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: cells.map(\.id))
    }

    enum Cell: Identifiable {
        case tile(CormorantCore.Tab)
        /// Where the dragged tab goes, under its own ID: a tile moving in the grid becomes the slot.
        case slot(SidebarDrag)

        var id: UUID {
            switch self {
            case .tile(let tab): tab.id
            case .slot(let drag): drag.id
            }
        }
    }

    /// The tiles as they'll be while a tab dragged over the list would land among them: the slot
    /// where it goes, and the dragged tile out of its place.
    static func cells(tiles: [CormorantCore.Tab], drops: SidebarDropState) -> [Cell] {
        guard drops.isOver, let drag = drops.dragging, case .tiles(let before) = drops.plan?.drop else {
            return tiles.map(Cell.tile)
        }
        var cells = tiles.filter { $0.id != drag.id }.map(Cell.tile)
        let at = before.flatMap { before in cells.firstIndex { $0.id == before } } ?? cells.endIndex
        cells.insert(.slot(drag), at: at)
        return cells
    }
}

private struct Tile: View {
    let tab: CormorantCore.Tab
    let context: SidebarContext
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        let store = context.store
        let isShown = tab.id == context.shownTabID
        let url = tab.pinnedURL ?? tab.url
        // Only the tile on screen takes its icon's colours, as Arc's does.
        let look = isShown ? store.favicons.look(for: url) : nil
        Favicon(url: url, store: store, size: 20)
            .checksBadge(url: tab.url, side: 20)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(background(isShown: isShown))
                    if let colors = look?.colors {
                        IconTint(colors: colors).clipShape(.rect(cornerRadius: 10))
                    }
                }
            }
            .shadow(color: isShown && colorScheme == .light ? .black.opacity(0.12) : .clear, radius: 1.5, y: 1)
            .overlay { border(look) }
            .overlay(alignment: .topTrailing) {
                if tab.isAwayFromPin {
                    Text("/")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                        .padding(.trailing, 6)
                }
            }
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .onTapGesture { store.activate(tab.id) }
            .help(tab.pinName)
            .accessibilityElement()
            .accessibilityLabel(tab.pinName)
            .accessibilityValue(liveFolders.tabMark(forTabAt: tab.url)?.label ?? "")
            .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
            .popover(isPresented: context.editor.binding(renaming: tab.id), arrowEdge: .bottom) {
                NameField(name: tab.pinName) { store.rename(tab.id, to: $0) } done: { context.editor.renaming = nil }
                    .padding(10)
                    .frame(width: 220)
            }
            .contextMenu { TabMenu(tab: tab, context: context) }
    }

    /// The icon's colours round the edge; white round an icon drawn white (a dark mark in dark mode).
    @ViewBuilder
    private func border(_ look: IconLook?) -> some View {
        let edge = RoundedRectangle(cornerRadius: 10).strokeBorder(lineWidth: 1.5)
        if let colors = look?.borderColors(dark: colorScheme == .dark) {
            IconColorsFill(colors: colors).mask(edge).opacity(0.9)
        } else if look?.isDarkGlyph == true, colorScheme == .dark {
            edge.foregroundStyle(.white.opacity(0.85))
        }
    }

    private func background(isShown: Bool) -> Color {
        let dark = colorScheme == .dark
        if isShown { return dark ? .white.opacity(0.16) : .white }
        return dark ? .white.opacity(hovering ? 0.1 : 0.06) : .white.opacity(hovering ? 0.75 : 0.5)
    }
}

/// A tab, or a folder with its tabs under it when open, of the pinned list (`pinned`) or the other
/// tabs; each can be dragged.
struct SidebarItemRows: View {
    let item: SidebarItem
    let pinned: Bool
    let context: SidebarContext

    var body: some View {
        switch item {
        case .tab(let tab):
            // A tab dragged onto it shows the split it'd make.
            let slot = pinned ? nil : context.drops.splitSlot(onto: tab.id)
            TabRow(tab: tab, context: context, indented: false)
                .opacity(slot == nil ? 1 : 0)
                .overlay {
                    if let slot { SplitDropPreview(tab: tab, side: slot, context: context).transition(.opacity) }
                }
                .animation(.snappy(duration: 0.16), value: slot == nil)
                .sidebarDropRow(pinned ? .pinned(tab.id, isFolder: false, isOpen: false)
                    : .listed(tab.id, isFolder: false, isOpen: false), in: context.drops)
                .sidebarDrag(.tab(tab.id))
        case .folder(let folder, let tabs):
            FolderRow(folder: folder, tabs: tabs, context: context)
                .sidebarDropRow(pinned ? .pinned(folder.id, isFolder: true, isOpen: folder.isOpen)
                    : .listed(folder.id, isFolder: true, isOpen: folder.isOpen), in: context.drops)
                .sidebarDrag(.folder(folder.id))
            if folder.isOpen {
                ForEach(tabs) { tab in
                    TabRow(tab: tab, context: context, indented: true)
                        .sidebarDropRow(.inFolder(tab.id, folder: folder.id), in: context.drops)
                        .sidebarDrag(.tab(tab.id))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        case .split(let split, let tabs):
            SplitRow(split: split, tabs: tabs, context: context)
                .sidebarDropRow(pinned ? .pinned(split.id, isFolder: false, isOpen: false)
                    : .listed(split.id, isFolder: false, isOpen: false), in: context.drops)
                .sidebarDrag(.split(split.id))
        }
    }
}

private struct FolderRow: View {
    let folder: Folder
    let tabs: [CormorantCore.Tab]
    let context: SidebarContext
    @State private var hovering = false
    @Environment(\.sidebarRow) private var row

    var body: some View {
        let store = context.store
        let editor = context.editor
        // Closed on the tab on screen, the folder shows that it holds it.
        let holdsShown = !folder.isOpen && tabs.contains { $0.id == context.shownTabID }
        HStack(spacing: row.spacing) {
            FolderGlyph(icon: folder.icon, isOpen: folder.isOpen)
            if editor.renaming == folder.id {
                NameField(name: folder.name) { store.renameFolder(folder.id, to: $0) } done: { editor.renaming = nil }
                    .fontWeight(row.folderWeight)
            } else {
                Text(folder.name).lineLimit(1)
                    .fontWeight(row.folderWeight)
            }
            Spacer(minLength: 0)
        }
        .rowStyle(isActive: holdsShown, hovering: hovering)
        .onHover { hovering = $0 }
        .onTapGesture {
            guard editor.renaming != folder.id else { return }
            withAnimation(.snappy(duration: 0.22)) { store.setFolderOpen(folder.id, !folder.isOpen) }
        }
        .accessibilityElement(children: editor.renaming == folder.id ? .contain : .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(folder.isOpen ? "Open" : "Closed")
        .popover(isPresented: editor.binding(pickingIcon: folder.id), arrowEdge: .trailing) {
            IconPicker(selected: folder.icon) { icon in
                store.setFolderIcon(folder.id, icon)
                editor.pickingIcon = nil
            }
        }
        .contextMenu {
            Button("Rename…") { editor.renaming = folder.id }
            Button("Icon…") { editor.pickingIcon = folder.id }
            Divider()
            let pinned = store.state.isPinnedFolder(folder.id)
            Button(pinned ? "Unpin Folder" : "Pin Folder") {
                withAnimation(.snappy(duration: 0.22)) { store.moveFolder(folder.id, toPinned: !pinned) }
            }
            Button("Ungroup") { store.ungroupFolder(folder.id) }
            Divider()
            Button(tabs.count == 1 ? "Close Folder and Its Tab" : "Close Folder and Its \(tabs.count) Tabs") {
                store.closeFolder(folder.id)
            }
        }
    }
}

/// A folder, closed or open, as wide as the sidebar's density has it, with its symbol drawn on it
/// in the Space's color, or (`mark`, given the folder's width) any other mark on its face
/// (`FolderDrawing`).
struct FolderGlyph<Mark: View>: View {
    let isOpen: Bool
    let mark: (CGFloat) -> Mark
    @Environment(\.spaceTint) private var tint
    @Environment(\.sidebarRow) private var row

    init(isOpen: Bool, @ViewBuilder mark: @escaping (_ width: CGFloat) -> Mark) {
        self.isOpen = isOpen
        self.mark = mark
    }

    var body: some View {
        FolderDrawing(isOpen: isOpen, tint: tint, width: row.folderWidth) { mark(row.folderWidth) }
            .animation(.snappy(duration: 0.22), value: isOpen)
    }
}

extension FolderGlyph where Mark == FolderSymbol {
    init(icon: String?, isOpen: Bool) {
        self.init(isOpen: isOpen) { FolderSymbol(icon: icon, folderWidth: $0) }
    }
}

/// A folder's chosen SF Symbol, white on its face, sized for a folder `folderWidth` wide.
struct FolderSymbol: View {
    let icon: String?
    var folderWidth: CGFloat = 18

    var body: some View {
        if let icon {
            Image(systemName: icon)
                .font(.system(size: 7 * folderWidth / 18, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

/// The symbols a folder can wear, and none.
private struct IconPicker: View {
    let selected: String?
    let choose: (String?) -> Void
    @Environment(\.spaceTint) private var tint

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Icon").font(.headline)
                Spacer()
                Button("Plain Folder") { choose(nil) }
                    .buttonStyle(.link)
                    .disabled(selected == nil)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                ForEach(Folder.icons, id: \.self) { icon in
                    Button {
                        choose(icon)
                    } label: {
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                            .foregroundStyle(icon == selected ? tint : .primary)
                            .background(icon == selected ? tint.opacity(0.18) : .clear, in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(icon)
                }
            }
        }
        .padding(12)
    }
}

/// A name being edited in place: Return keeps it, Escape or clicking away leaves it as it was.
struct NameField: View {
    let name: String
    let save: (String) -> Void
    let done: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .onAppear {
                text = name
                // After the menu that asked for it has closed, or the focus doesn't take.
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit {
                save(text)
                done()
            }
            .onExitCommand { done() }
            .onChange(of: focused) { _, isFocused in if !isFocused { done() } }
    }
}

/// What can be done with a tab from its row or tile.
struct TabMenu: View {
    let tab: CormorantCore.Tab
    let context: SidebarContext

    var body: some View {
        let store = context.store
        if tab.isAwayFromPin {
            Button("Back to Pinned Page") { store.backToPinnedPage(tab.id) }
        }
        Button("Rename…") { context.editor.renaming = tab.id }
        Divider()
        if tab.isPinned {
            if tab.pinPlace == .tile {
                Button("Move to Pinned List") { store.movePin(tab.id, to: .list) }
            } else {
                Button("Move to Tiles") { store.movePin(tab.id, to: .tile) }
            }
            Button("Unpin") { store.unpin(tab.id) }
        } else if store.canPin(tab.id) {
            Button("Pin") { store.pin(tab.id, place: .list) }
            Button("Pin as Tile") { store.pin(tab.id, place: .tile) }
        }
        if tab.pinPlace != .tile || !tab.isPinned, !tab.isIncognito {
            Menu("Add to Folder") {
                ForEach(store.folders(for: tab.id)) { folder in
                    Button(folder.name) { withAnimation(.snappy(duration: 0.22)) { store.addToFolder(tab.id, folder.id) } }
                }
                if !store.folders(for: tab.id).isEmpty { Divider() }
                Button("New Folder…") {
                    if let folderID = store.newFolder(with: tab.id) { context.editor.renaming = folderID }
                }
            }
        }
        if tab.folderID != nil {
            Button("Remove from Folder") { withAnimation(.snappy(duration: 0.22)) { store.removeFromFolder(tab.id) } }
        }
        if store.state.shownSplit(of: tab.id) == nil, store.canAddPane(beside: tab.id) {
            // A blank pane beside it, with the command bar up to say what it shows.
            Button("Add Split View") {
                store.activate(tab.id)
                store.addPane(beside: tab.id)
            }
        }
        let destinations = store.moveDestinations(for: tab.id).filter { !$0.isCurrent }
        if !destinations.isEmpty {
            Menu("Move to Space") {
                ForEach(destinations) { destination in
                    Button {
                        store.moveTab(tab.id, toSpace: destination.space.id)
                    } label: {
                        Image(nsImage: SpaceBadge.menuImage(for: destination.space))
                        Text(destination.space.name)
                        Text(destination.subtitle)
                    }
                }
            }
        }
        Divider()
        if store.canDuplicate(tab.id) {
            Button("Duplicate Tab") { store.duplicate(tab.id) }
        }
        Button("Close Tab") { store.close(tab.id) }
    }
}

extension SidebarEditor {
    func binding(renaming id: UUID) -> Binding<Bool> {
        Binding(get: { self.renaming == id }, set: { if !$0, self.renaming == id { self.renaming = nil } })
    }

    func binding(pickingIcon id: UUID) -> Binding<Bool> {
        Binding(get: { self.pickingIcon == id }, set: { if !$0, self.pickingIcon == id { self.pickingIcon = nil } })
    }
}

/// The active Space's color, for what the sidebar draws in it.
extension EnvironmentValues {
    @Entry var spaceTint: Color = .accentColor
}
