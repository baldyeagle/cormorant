import AppKit
import CormorantBlocking
import CormorantBrowser
import CormorantCore
import SwiftUI

/// The window's controls, the address, the Space's tiles and pinned list, New Tab and its other tabs
/// newest first, then the Library and the Spaces along the bottom.
struct Sidebar: View {
    let store: BrowserStore
    let commands: WindowCommands
    /// The top row shares the title bar's height, so its buttons line up with the window's.
    let titleBarHeight: CGFloat
    /// On screen and still, so a Space editor can hang off its bottom row.
    let presentsSpaceEditor: Bool
    /// How far a two-finger swipe has carried the Space's address and tabs, the next Space's
    /// following them in (left, negative: the next Space).
    let swipe: CGFloat
    @AppStorage(SidebarDensity.key) private var density = SidebarDensity.standard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls
                .frame(height: titleBarHeight)
                .padding(.horizontal, 10)
            SpacePages(store: store, commands: commands, swipe: swipe)
                .padding(.top, 6)
            // Ends the tabs above the bottom row, in line with the lines between them.
            SidebarLine()
                .padding(.horizontal, 10)
            footer
                .padding(.horizontal, 10)
        }
        .padding(.bottom, 10)
        .environment(\.sidebarRow, density.row)
    }

    private var controls: some View {
        let session = store.activeSession
        return HStack(spacing: 0) {
            Spacer()
            IconButton(commands.showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left") {
                commands.showsSidebar.toggle()
            }
            IconButton("Back", systemImage: "chevron.left") { session?.goBack() }
                .disabled(session?.canGoBack != true)
            IconButton("Forward", systemImage: "chevron.right") { session?.goForward() }
                .disabled(session?.canGoForward != true)
            IconButton(session?.isLoading == true ? "Stop" : "Reload",
                       systemImage: session?.isLoading == true ? "xmark" : "arrow.clockwise") { session?.reloadOrStop() }
                .disabled(session == nil)
        }
    }

    private var footer: some View {
        HStack(spacing: 2) {
            LibraryButton(store: store)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Array(store.state.shownSpaces.enumerated()), id: \.element.id) { index, space in
                    SpaceButton(space: space, index: index, store: store, commands: commands,
                                presentsEditor: presentsSpaceEditor)
                }
            }
            Spacer()
            NewSpaceButton(store: store, commands: commands, presentsEditor: presentsSpaceEditor)
        }
        .frame(height: 32)
    }
}

/// The active Space's address and tabs, with its neighbours' beside it for a swipe to bring in.
private struct SpacePages: View {
    let store: BrowserStore
    let commands: WindowCommands
    let swipe: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let spaces = store.state.shownSpaces
            let index = spaces.firstIndex { $0.id == store.state.activeSpaceID }
            ZStack(alignment: .topLeading) {
                // By Space, so a page keeps its own scroll position as it becomes the active one.
                ForEach(neighbours(of: index, in: spaces), id: \.space.id) { step, space in
                    SpacePage(spaceID: space.id, store: store, commands: commands)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .offset(x: CGFloat(step) * proxy.size.width + swipe)
                }
                if index == nil {
                    SpacePage(spaceID: store.state.activeSpaceID, store: store, commands: commands)
                }
            }
        }
        .clipped()
    }
}

private func neighbours(of index: Int?, in spaces: [Space]) -> [(step: Int, space: Space)] {
    guard let index else { return [] }
    return (-1...1).compactMap { step in spaces.indices.contains(index + step) ? (step, spaces[index + step]) : nil }
}

/// A Space's address, tiles, pinned list and tabs, as switching to it would show them; only the
/// active Space's respond. A line under the tiles starts the pinned list, and one above New Tab ends it.
private struct SpacePage: View {
    let spaceID: UUID
    let store: BrowserStore
    let commands: WindowCommands
    @State private var editor = SidebarEditor()
    @State private var drops = SidebarDropState()
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.sidebarRow) private var row

    var body: some View {
        let isActive = spaceID == store.state.activeSpaceID
        let front = isActive ? store.activeTab : store.state.tabToShow(onSwitchingTo: spaceID).flatMap(store.state.tab)
        let composing = isActive && store.isComposingNewTab
        let context = SidebarContext(store: store, editor: editor, drops: drops, shownTabID: composing ? nil : front?.id)
        let tiles = store.state.tilePins(inSpace: spaceID)
        // Live folders among the pinned list, while the source's switch is on.
        // A folder sprung open during a drag shows open.
        let pinned = store.pinnedEntries(inSpace: spaceID, shown: liveFolders).map(drops.showing)
        let listed = store.listedItems(inSpace: spaceID).map(drops.showing)
        // While a drag is over the list, a place for the first tile and room for the pinned list's
        // first row show if it can go there.
        let drag = drops.isOver ? drops.dragging : nil
        let emptyTiles = tiles.isEmpty && drag.map { store.state.canDrop($0, at: .tiles(before: nil)) } == true
        let emptyPinnedList = pinned.isEmpty && drag.map { store.state.canDrop($0, at: .pinnedList(before: nil)) } == true
        let showsTiles = !tiles.isEmpty || emptyTiles
        let showsPinnedList = !pinned.isEmpty || emptyPinnedList
        VStack(alignment: .leading, spacing: 0) {
            HostField(store: store, commands: commands, tab: front, isActive: isActive)
            ScrollView {
                VStack(spacing: 2) {
                    if !tiles.isEmpty {
                        TileGrid(tiles: tiles, context: context)
                            .padding(.bottom, showsPinnedList ? 4 : 0)
                    } else if emptyTiles {
                        EmptyTileSlot(drag: drag, context: context)
                            .padding(.bottom, showsPinnedList ? 4 : 0)
                    }
                    if showsTiles && showsPinnedList { SidebarLine() }
                    if emptyPinnedList {
                        // Room for the line between the two lines.
                        Color.clear
                            .frame(height: 14)
                            .sidebarDropRow(.emptyPinnedList, in: drops)
                    }
                    ForEach(pinned) { entry in
                        switch entry {
                        case .liveFolder(let folder):
                            LiveFolderSection(folder: folder, context: context, isActivePage: isActive)
                                .sidebarDropRow(.pinned(folder.id, isFolder: false, isOpen: false), in: drops)
                        case .item(let item):
                            SidebarItemRows(item: item, pinned: true, context: context)
                        }
                    }
                    if showsTiles || showsPinnedList { SidebarLine() }
                    NewTabRow(store: store, isComposing: composing)
                        .sidebarDropRow(.newTab, in: drops)
                    ForEach(listed) { item in
                        SidebarItemRows(item: item, pinned: false, context: context)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
                .padding(.top, 12)
                .animation(.snappy(duration: 0.2), value: rowKey(tiles: tiles, pinned: pinned, listed: listed))
                .animation(.snappy(duration: 0.2), value: drops.isOver)
            }
            .scrollIndicators(.never)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drops.listFrame = $0 }
            .coordinateSpace(.named(SidebarDropState.space))
            .overlay {
                if drops.isOver, let indicator = drops.plan?.indicator {
                    SidebarDropIndicator(indicator: indicator)
                        .allowsHitTesting(false)
                }
                SidebarDragGhost(drops: drops, store: store)
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.cormorantSidebarItem], delegate: SidebarDropDelegate(store: store, spaceID: spaceID, drops: drops,
                                                                                 liveFolders: liveFolders, indent: row.indent))
        }
        .padding(.horizontal, 10)
        .environment(\.spaceTint, (store.state.space(spaceID)?.color ?? .teal).color)
        // The rows are tap gestures, which by default let the click that brings the window forward
        // (from another app, or from another of this app's windows) only do that. As with the buttons
        // around them, that first click also acts: picks the tab, opens the folder, edits the address.
        .allowsWindowActivationEvents()
        .onAppear {
            _ = SidebarDropState.pressMonitor
            #if DEBUG
            SidebarDropState.pages[spaceID] = drops
            #endif
        }
        .allowsHitTesting(isActive)
        .accessibilityHidden(!isActive)
    }

    /// Changes when a row comes, goes or moves, or a folder opens or closes.
    private func rowKey(tiles: [CormorantCore.Tab], pinned: [PinnedEntry], listed: [SidebarItem]) -> [UUID] {
        let items = pinned.compactMap { entry -> SidebarItem? in if case .item(let item) = entry { item } else { nil } }
        return tiles.map(\.id) + pinned.map(\.id) + (items + listed).flatMap { item -> [UUID] in
            guard case .folder(let folder, let tabs) = item else { return [item.id] }
            return [folder.id] + (folder.isOpen ? tabs.map(\.id) : [])
        }
    }
}

/// Divides the tiles, the pinned list and the other tabs.
private struct SidebarLine: View {
    var body: some View {
        Rectangle()
            .fill(.primary.opacity(0.1))
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }
}

/// The page's host; a click edits the whole address in the command bar.
private struct HostField: View {
    let store: BrowserStore
    let commands: WindowCommands
    let tab: CormorantCore.Tab?
    let isActive: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 7) {
            Text(host ?? "Search or enter address")
                .foregroundStyle(host == nil ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if isActive, let host { PageMenu(store: store, host: host) }
        }
        .font(.system(size: 13.5))
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .frame(height: 36)
        .background(colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.055), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .onTapGesture { commands.editAddress(in: store) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(host.map { "Address, \($0)" } ?? "Search or enter address")
        .accessibilityAction { commands.editAddress(in: store) }
    }

    private var host: String? {
        tab?.url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    }
}

/// What can be done with the page on screen.
private struct PageMenu: View {
    let store: BrowserStore
    let host: String

    var body: some View {
        Menu {
            // Not Incognito's: per-site choices aren't kept from it. Off for every site, there's no choice.
            if store.activeSession?.isIncognito == false {
                Toggle("Block Trackers on This Site", isOn: Binding(
                    get: { store.blocking.isBlocking(host: host) },
                    set: { _ in store.toggleBlockingForActiveSite() }))
                    .disabled(!store.blocking.preferences.isEnabled)
                Divider()
            }
            Button(PageCommand.copyURL.title) { store.copyActivePageLink() }
            Button(PageCommand.copyRawURL.title) { store.copyActivePageLink(raw: true) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Page Menu")
        .accessibilityLabel("Page Menu")
    }
}

private struct NewTabRow: View {
    let store: BrowserStore
    let isComposing: Bool
    @State private var hovering = false
    @Environment(\.sidebarRow) private var row

    var body: some View {
        HStack(spacing: row.spacing) {
            Image(systemName: "plus")
                .frame(width: row.favicon)
            Text("New Tab")
            Spacer()
            if let key = store.settings.keybindings.symbols(for: .newTab) {
                Text(key)
                    .font(.system(size: 11.5))
            }
        }
        .foregroundStyle(isComposing ? .primary : .secondary)
        .rowStyle(isActive: isComposing, hovering: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { store.newTab() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A tab: one of the pinned list's (named as its pin, a "/" before the name once it has left its page)
/// or one of the others; in a folder, set in under it.
struct TabRow: View {
    let tab: CormorantCore.Tab
    let context: SidebarContext
    let indented: Bool
    @State private var hovering = false
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.sidebarRow) private var row

    var body: some View {
        let store = context.store
        let isActive = tab.id == context.shownTabID
        HStack(spacing: row.spacing) {
            Favicon(url: tab.url, store: store, size: row.favicon)
                .checksBadge(url: tab.url, side: row.favicon)
            if context.editor.renaming == tab.id {
                NameField(name: title) { store.rename(tab.id, to: $0) } done: { context.editor.renaming = nil }
            } else {
                HStack(spacing: 4) {
                    if tab.isAwayFromPin { Text("/").foregroundStyle(.tertiary) }
                    Text(title)
                }
                .lineLimit(1)
                .fontWeight(isActive ? .medium : .regular)
            }
            Spacer(minLength: 0)
            if hovering, context.editor.renaming != tab.id {
                Button("Close Tab", systemImage: "xmark") { store.close(tab.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .rowStyle(isActive: isActive, hovering: hovering)
        .padding(.leading, indented ? row.indent : 0)
        .onHover { hovering = $0 }
        .onTapGesture {
            guard context.editor.renaming != tab.id else { return }
            store.activate(tab.id)
        }
        .accessibilityElement(children: context.editor.renaming == tab.id ? .contain : .combine)
        .accessibilityValue(liveFolders.tabMark(forTabAt: tab.url)?.label ?? "")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .contextMenu { TabMenu(tab: tab, context: context) }
    }

    private var title: String { tab.isPinned ? tab.pinName : tab.displayTitle }
}

/// A site's icon, or its initial on grey until one arrives. In dark mode a dark mark with nothing
/// behind it (GitHub's) is drawn white, or it would vanish into the sidebar.
struct Favicon: View {
    let url: URL?
    let store: BrowserStore
    var size: CGFloat = 16
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let icon = store.favicons.icon(for: url, pixels: Int((size * displayScale).rounded())) {
            let whitened = colorScheme == .dark && store.favicons.look(for: url)?.isDarkGlyph == true
            Image(decorative: icon, scale: displayScale)
                .renderingMode(whitened ? .template : .original)
                .resizable()
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .clipShape(.rect(cornerRadius: size / 4))
        } else {
            Text(url?.host()?.replacing(/^www\./, with: "").first.map { String($0).uppercased() } ?? "")
                .font(.system(size: size * 0.62, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(.gray, in: .rect(cornerRadius: size / 4))
        }
    }
}

/// Downloads and archived Spaces until the Library has its own panel.
private struct LibraryButton: View {
    let store: BrowserStore

    var body: some View {
        Menu {
            Section("Downloads") {
                if store.downloads.listed.isEmpty { Text("No Downloads") }
                ForEach(store.downloads.listed) { item in
                    Button(item.filename) { NSWorkspace.shared.activateFileViewerSelecting([item.fileURL]) }
                        .disabled(item.status != .finished)
                }
            }
            if !store.state.archivedSpaces.isEmpty {
                Section("Archived Spaces") {
                    ForEach(store.state.archivedSpaces) { space in
                        Button {
                            store.restoreSpace(space.id)
                            store.switchToSpace(space.id)
                        } label: {
                            Image(nsImage: SpaceBadge.menuImage(for: space))
                            Text(space.name)
                            Text(Space.restoreSubtitle(tabCount: store.state.tabCount(inSpace: space.id)))
                        }
                    }
                }
            }
        } label: {
            FooterGlyph(systemImage: "books.vertical")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .help("Library")
        .accessibilityLabel("Library")
    }
}

/// The bottom row's Library and + glyphs, drawn the same height whatever the symbol's shape.
struct FooterGlyph: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .frame(height: 16)
    }
}

struct IconButton: View {
    let title: String
    let systemImage: String
    let help: String
    let action: () -> Void

    init(_ title: String, systemImage: String, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.help = help ?? title
        self.action = action
    }

    var body: some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.system(size: 14, weight: .medium))
            .frame(width: 28, height: 28)
            .help(help)
    }
}

/// How roomy the sidebar's rows are, chosen in Settings › Tabs and kept on this Mac: Default's
/// larger text and icons and bold folders are Arc's; Compact is the sidebar as it was first drawn.
enum SidebarDensity: String, CaseIterable, Identifiable {
    case standard = "default"
    case compact

    /// Where the choice is kept (`@AppStorage`).
    static let key = "sidebarDensity"

    var id: Self { self }

    /// The density chosen, read outside a view (which reads it through `@AppStorage`).
    static var chosen: SidebarDensity {
        UserDefaults.standard.string(forKey: key).flatMap(SidebarDensity.init(rawValue:)) ?? .standard
    }

    var title: String {
        switch self {
        case .standard: "Default"
        case .compact: "Compact"
        }
    }

    var row: SidebarRow {
        switch self {
        case .standard:
            SidebarRow(height: 38, indent: 24, spacing: 10, fontSize: 14, subtitleSize: 11.5, folderWeight: .semibold,
                       favicon: 18, folderWidth: 20)
        case .compact:
            SidebarRow(height: 36, indent: 22, spacing: 9, fontSize: 13, subtitleSize: 11, folderWeight: .regular,
                       favicon: 16, folderWidth: 18)
        }
    }
}

/// The sidebar's measures at its density, shared by every kind of row so tabs, folders, tabs in
/// folders and a live folder's pull requests line up.
struct SidebarRow: Equatable {
    /// Inside a row's ends, before its icon and after its name or marks; the same at every density.
    static let padding: CGFloat = 8
    /// Every row's height: a tab, a folder, New Tab, and a live folder's two-line pull request.
    let height: CGFloat
    /// How far a folder's rows are set in under it.
    let indent: CGFloat
    /// Between a row's icon and its name.
    let spacing: CGFloat
    /// A row's name; a pull request's second line is `subtitleSize`.
    let fontSize: CGFloat
    let subtitleSize: CGFloat
    /// A folder's and a live folder's name.
    let folderWeight: Font.Weight
    /// A tab's icon, and New Tab's + in a column as wide.
    let favicon: CGFloat
    /// A folder's glyph, and a pull request's or sign-in row's icon in a column as wide.
    let folderWidth: CGFloat
}

extension EnvironmentValues {
    /// The sidebar's measures, set by `Sidebar` from the density chosen.
    @Entry var sidebarRow: SidebarRow = SidebarDensity.standard.row
}

extension View {
    func rowStyle(isActive: Bool, hovering: Bool) -> some View {
        modifier(RowStyle(isActive: isActive, hovering: hovering))
    }
}

/// A sidebar row: the tab on screen on white, a hovered one on a shade.
private struct RowStyle: ViewModifier {
    let isActive: Bool
    let hovering: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sidebarRow) private var row

    func body(content: Content) -> some View {
        content
            .font(.system(size: row.fontSize))
            .padding(.horizontal, SidebarRow.padding)
            .frame(height: row.height)
            .background(background, in: .rect(cornerRadius: 8))
            .shadow(color: isActive && colorScheme == .light ? .black.opacity(0.08) : .clear, radius: 1, y: 1)
            .contentShape(.rect)
    }

    private var background: Color {
        let dark = colorScheme == .dark
        if isActive { return dark ? .white.opacity(0.13) : .white.opacity(0.85) }
        if hovering { return dark ? .white.opacity(0.06) : .black.opacity(0.05) }
        return .clear
    }
}
