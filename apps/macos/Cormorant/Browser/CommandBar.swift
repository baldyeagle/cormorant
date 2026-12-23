import AppKit
import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI

/// ⌘T's new tab, centered over the page; Open Command Bar's the same over this tab, its address in the
/// field, as Arc's command bar; or a click on the sidebar's address, a smaller edit of it out of there:
/// a field with what it would open listed under it, ↑↓ to choose, ↩ to open, ⌘↩ in the background.
/// ⌘T lists the Space's pins, pinned folders and live folders first; a folder opens in place (→, ↩ or
/// a click) to list its tabs or pull requests under it, and closes again with ←.
struct CommandBar: View {
    enum Mode {
        case newTab
        /// Over the page as ⌘T's, but on this tab: what's chosen opens here, not in a new tab.
        case command
        /// The drop-down from the sidebar's address.
        case editAddress
    }

    let mode: Mode
    let store: BrowserStore
    let dismiss: () -> Void

    @State private var text = ""
    @State private var initialText = ""
    @State private var selection: TextSelection?
    @State private var completion: InlineCompletion?
    @State private var completionHosts: [String] = []
    @State private var lookup = AddressPanel.Lookup()
    /// This site's pages, for the sidebar's drop-down before anything's typed.
    @State private var sitePages: [HistoryEntry] = []
    @State private var selectedIndex = 0
    /// Where the pointer was when hovering last chose a row (or the bar opened): a row that comes up
    /// or slides under a pointer that hasn't moved isn't chosen, or ↩ would open it, not what's typed.
    @State private var pointerWhenChosen = NSEvent.mouseLocation
    /// The pinned folder or live folder open in the list, its tabs or pull requests under it.
    @State private var openFolderID: UUID?
    @FocusState private var fieldFocused: Bool
    @Environment(LiveFolders.self) private var liveFolders: LiveFolders?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let sections = self.sections
        let rows = sections.flatMap(\.rows)
        VStack(spacing: 0) {
            field(rows: rows)
            if !rows.isEmpty {
                Divider().opacity(0.5)
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(sections) { section in
                                if let title = section.title {
                                    Text(title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 18)
                                        .padding(.top, 10)
                                        .padding(.bottom, 4)
                                }
                                ForEach(section.rows) { row in
                                    let index = rows.firstIndex { $0.id == row.id } ?? 0
                                    rowView(row, isSelected: index == selectedIndex)
                                        .padding(.leading, row.isInFolder ? 28 : 0)
                                        .id(row.id)
                                        .onTapGesture { open(row, inBackground: NSEvent.modifierFlags.contains(.command)) }
                                        .onHover { if $0 { hoverSelect(index) } }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 420)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selectedIndex) { _, index in
                        if rows.indices.contains(index) { scroller.scrollTo(rows[index].id) }
                    }
                }
            }
            Divider().opacity(0.5)
            footer
        }
        // Nearly opaque, so whatever page is under it never sets its color; the blur only softens.
        .background {
            RoundedRectangle(cornerRadius: 16).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 16).fill(surface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.12), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.25), radius: 40, y: 15)
        .onAppear(perform: start)
        .onChange(of: store.addressFocusRequest) { fieldFocused = true }
        .onChange(of: text) { old, new in textDidChange(from: old, to: new) }
        .onChange(of: query) {
            selectedIndex = firstSelection
            // Rows coming up under a still pointer aren't chosen by it.
            pointerWhenChosen = NSEvent.mouseLocation
            // An open folder the text no longer finds closes, so it isn't left on screen unseen.
            if let openFolderID, !sections.flatMap(\.rows).contains(where: { $0.folderID == openFolderID }) { self.openFolderID = nil }
        }
        .task { completionHosts = await store.browsingHistory?.completionHosts(profile: store.activeProfileID) ?? [] }
        .task(id: query) { await lookUp() }
        // An open live folder counts as on screen, so an old list refreshes while it's open here.
        .onChange(of: openFolderID) { old, new in
            pointerWhenChosen = NSEvent.mouseLocation
            if let old, store.state.liveFolder(old) != nil { liveFolders?.setOnScreen(old, false) }
            if let new, store.state.liveFolder(new) != nil { liveFolders?.setOnScreen(new, true) }
        }
        .onDisappear {
            if let openFolderID, store.state.liveFolder(openFolderID) != nil { liveFolders?.setOnScreen(openFolderID, false) }
        }
    }

    private var surface: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.129).opacity(0.94)
            : Color(red: 0.988, green: 0.988, blue: 0.992).opacity(0.94)
    }

    // MARK: Field

    private func field(rows: [Row]) -> some View {
        HStack(spacing: 12) {
            if isLarge {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            TextField(isLarge ? "Search or enter address" : "Address", text: $text, selection: $selection)
                .textFieldStyle(.plain)
                .font(.system(size: isLarge ? 22 : 15))
                .focused($fieldFocused)
                .onKeyPress(.downArrow) {
                    selectedIndex = min(selectedIndex + 1, rows.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selectedIndex = max(selectedIndex - 1, firstSelection)
                    return .handled
                }
                // Only with nothing typed, where there's no caret to move; typed, ↩ or a click opens one.
                .onKeyPress(.rightArrow) {
                    guard query == nil, rows.indices.contains(selectedIndex), let folderID = rows[selectedIndex].folderID,
                          openFolderID != folderID else { return .ignored }
                    toggleFolder(folderID)
                    return .handled
                }
                .onKeyPress(.leftArrow) {
                    guard query == nil, let openFolderID, rows.indices.contains(selectedIndex),
                          rows[selectedIndex].folderID == openFolderID || rows[selectedIndex].isInFolder else { return .ignored }
                    toggleFolder(openFolderID)
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { press in
                    if rows.indices.contains(selectedIndex) {
                        open(rows[selectedIndex], inBackground: press.modifiers.contains(.command))
                    } else {
                        store.submit(text)
                        dismiss()
                    }
                    return .handled
                }
                .onExitCommand(perform: dismiss)
        }
        .padding(.horizontal, 18)
        .frame(height: isLarge ? 60 : 48)
    }

    /// ⌘T's size, over the page, rather than the sidebar's drop-down.
    private var isLarge: Bool { mode != .editAddress }

    /// On this tab, its address in the field to start.
    private var editsAddress: Bool { mode != .newTab }

    private var footer: some View {
        HStack(spacing: 16) {
            switch mode {
            case .newTab, .command:
                hint("↩", "Open")
                hint("⌘↩", "Background tab")
                Spacer()
                Text("Searching with \(store.settings.searchEngine.name)")
                    .foregroundStyle(.secondary)
            case .editAddress:
                if let key = store.settings.keybindings.symbols(for: .copyLink) { hint(key, PageCommand.copyURL.title) }
                hint("esc", "Cancel")
                Spacer()
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .frame(height: 40)
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 5)
                .frame(minWidth: 20, minHeight: 20)
                .background(.primary.opacity(0.07), in: .rect(cornerRadius: 5))
            Text(label)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    enum Row: Identifiable {
        case open(URL)
        case pasteAndGo
        /// Copy URL or Copy Raw URL: the page on screen's link.
        case command(PageCommand)
        case tab(CormorantCore.Tab)
        /// A pinned folder, with its tabs; open, they follow it as `folderTab`s.
        case folder(Folder, tabs: [CormorantCore.Tab])
        case folderTab(CormorantCore.Tab)
        case liveFolder(LiveFolder)
        /// A live folder's row: under its open folder (`inFolder`), or found by the typed text.
        case pullRequest(GitHubPullRequest, LiveFolder, inFolder: Bool)
        /// A stack in an open live folder, its pull requests after it; ↩ opens GitHub's page for it.
        case stack(LiveFolderStack, LiveFolder)
        /// Under an open live folder with no rows: why (`signIn`: it needs a sign-in, which ↩ starts).
        case liveFolderNote(LiveFolder, String, signIn: Bool)
        case page(HistoryEntry)
        case closed(ArchivedTab)
        case search(SearchSuggestion)

        var id: String {
            switch self {
            case .open(let url): "open:\(url.absoluteString)"
            case .pasteAndGo: "paste"
            case .command(let command): "command:\(command.rawValue)"
            case .tab(let tab): "tab:\(tab.id)"
            case .folder(let folder, _): "folder:\(folder.id)"
            case .folderTab(let tab): "folderTab:\(tab.id)"
            case .liveFolder(let folder): "liveFolder:\(folder.id)"
            case .pullRequest(let pullRequest, let folder, _): "pullRequest:\(folder.id):\(pullRequest.id)"
            case .stack(let stack, let folder): "stack:\(folder.id):\(stack.id)"
            case .liveFolderNote(let folder, _, _): "liveFolderNote:\(folder.id)"
            case .page(let entry): "page:\(entry.key)"
            case .closed(let entry): "closed:\(entry.id)"
            case .search(let suggestion): "search:\(suggestion.query)"
            }
        }

        /// The folder a folder row opens.
        var folderID: UUID? {
            switch self {
            case .folder(let folder, _): folder.id
            case .liveFolder(let folder): folder.id
            default: nil
            }
        }

        /// Listed under its open folder, indented.
        var isInFolder: Bool {
            switch self {
            case .folderTab, .liveFolderNote, .stack: true
            case .pullRequest(_, _, let inFolder): inFolder
            default: false
            }
        }
    }

    struct Section: Identifiable {
        let title: String?
        let rows: [Row]
        var id: String { title ?? "top" }
    }

    private var sections: [Section] {
        if mode == .editAddress, query == nil {
            let host = store.activeTab?.url?.host().map { $0.replacing(/^www\./, with: "") }
            let here = store.activeTab?.url.flatMap(BrowsingHistory.key(for:))
            let site = sitePages.filter { $0.key != here }.prefix(6).map(Row.page)
            return [Section(title: nil, rows: pageActions), Section(title: host, rows: Array(site))].filter { !$0.rows.isEmpty }
        }
        let shown = AddressPanel.shown(for: query, lookup: lookup, in: store, liveFolders: liveFolders, tabsFromEverySpace: true)
        var top: [Row] = []
        // Typed, the folders it finds have their own section; untyped, they follow the pins.
        let folders = query == nil ? [] : pinRows(shown)
        // What an open folder lists isn't listed again under Tabs or Pull Requests.
        let inOpenFolder = Set(folders.filter(\.isInFolder).map(\.id))
        let tabsInOpenFolder = AddressPanel.tabsInOpenFolder(openFolderID, shown: shown, in: store, liveFolders: liveFolders)
        var tabs = (query == nil ? pinRows(shown) : [])
            + shown.openTabs.filter { !tabsInOpenFolder.contains($0.id) }.map(Row.tab)
        let pullRequests = shown.pullRequests.map { Row.pullRequest($0.pullRequest, $0.folder, inFolder: false) }
            .filter { !inOpenFolder.contains($0.id) }
        var searches = shown.searches
        // What the text itself does comes first, so ↩ always does it.
        switch query == nil ? nil : AddressResolver.resolve(text, engine: store.settings.searchEngine) {
        case .navigate(let url):
            // ↩ goes there as asked: ⌘T in a new tab (⌘↩ one in the background), ⌘L in this one. A tab
            // already on the page is next, to switch to instead (not the one in front: that's where
            // ⌘T came from). A blank pane (Add Split View) takes that tab first: it's what it's for.
            let open = AddressPanel.openTab(on: url, in: store, tabsFromEverySpace: true)
                .flatMap { $0.id == store.state.activeTabID ? nil : $0 }
            if let open {
                top = store.activeBlankPane == nil ? [.open(url), .tab(open)] : [.tab(open), .open(url)]
                tabs.removeAll { $0.id == Row.tab(open).id }
            } else {
                top = [.open(url)]
            }
        case .search:
            if let typed = searches.first(where: { $0.source == .typed }) {
                top = [.search(typed)]
                searches.removeAll { $0 == typed }
            }
        case nil:
            break
        }
        // After what the text itself does, so ↩ still does that. On this tab with nothing typed, Paste
        // and Go and the copies first.
        let commands = query == nil && mode == .command ? pageActions
            : hasPageToCopy ? PageCommand.matching(query).map(Row.command) : []
        return [
            Section(title: nil, rows: top + commands),
            Section(title: "Folders", rows: folders),
            Section(title: "Tabs", rows: tabs),
            Section(title: "Pull Requests", rows: pullRequests),
            Section(title: "History", rows: shown.pages.map(Row.page)),
            Section(title: "Recently closed", rows: shown.closed.map(Row.closed)),
            Section(title: "Search", rows: searches.map(Row.search)),
        ].filter { !$0.rows.isEmpty }
    }

    /// With this tab's address untouched: Paste and Go, then copying its link (under it, so Open
    /// Command Bar ↓ ↩ reaches Paste and Go).
    private var pageActions: [Row] {
        let paste = NSPasteboard.general.availableType(from: [.URL, .string]) == nil ? [] : [Row.pasteAndGo]
        return paste + (hasPageToCopy ? PageCommand.allCases.map(Row.command) : [])
    }

    /// A page is on screen to copy the link of.
    private var hasPageToCopy: Bool { store.activeTab?.url != nil }

    /// The Space's pins and pinned folders, then its live folders, each open folder's tabs or pull
    /// requests after it.
    private func pinRows(_ shown: AddressPanel.Shown) -> [Row] {
        var rows: [Row] = []
        for item in shown.pinItems {
            switch item {
            case .tab(let tab):
                rows.append(.tab(tab))
            case .folder(let folder, let tabs):
                rows.append(.folder(folder, tabs: tabs))
                if openFolderID == folder.id { rows += tabs.map(Row.folderTab) }
            case .split(_, let tabs):
                rows += tabs.map(Row.tab)
            }
        }
        for folder in shown.liveFolders {
            rows.append(.liveFolder(folder))
            if openFolderID == folder.id, let liveFolders {
                let pullRequests = liveFolders.isSignedIn ? liveFolders.rows(folder) : []
                if !liveFolders.isSignedIn {
                    rows.append(.liveFolderNote(folder, "Sign In to GitHub", signIn: true))
                } else if pullRequests.isEmpty, let note = LiveFolderWording.emptyNote(
                    liveFolders.status(folder.id), isRefreshing: liveFolders.refreshing.contains(folder.id)) {
                    rows.append(.liveFolderNote(folder, note, signIn: false))
                }
                for item in liveFolders.isSignedIn ? liveFolders.items(folder) : [] {
                    switch item {
                    case .pullRequest(let pullRequest):
                        rows.append(.pullRequest(pullRequest, folder, inFolder: true))
                    case .stack(let stack):
                        rows.append(.stack(stack, folder))
                        rows += stack.pullRequests.map { .pullRequest($0, folder, inFolder: true) }
                    }
                }
            }
        }
        return rows
    }

    /// Opens or closes the folder in place, keeping it the chosen row: opening one closes another
    /// above it, which moves every row under that one up.
    private func toggleFolder(_ folderID: UUID) {
        withAnimation(.snappy(duration: 0.2)) {
            openFolderID = openFolderID == folderID ? nil : folderID
        }
        if let index = sections.flatMap(\.rows).firstIndex(where: { $0.folderID == folderID }) { selectedIndex = index }
    }

    @ViewBuilder
    private func rowView(_ row: Row, isSelected: Bool) -> some View {
        HStack(spacing: 12) {
            icon(for: row)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 7))
            label(for: row)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing(for: row, isSelected: isSelected)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(isSelected ? store.state.activeSpace.color.color.opacity(colorScheme == .dark ? 0.3 : 0.18) : .clear,
                    in: .rect(cornerRadius: 9))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func icon(for row: Row) -> some View {
        switch row {
        case .open: Image(systemName: "globe").foregroundStyle(.secondary)
        case .pasteAndGo: Image(systemName: "arrow.right").foregroundStyle(.secondary)
        case .command: Image(systemName: "link").foregroundStyle(.secondary)
        case .tab(let tab): favicon(tab.url)
        case .folderTab(let tab): favicon(tab.pinnedURL ?? tab.url)
        case .folder(let folder, _):
            FolderDrawing(isOpen: openFolderID == folder.id, tint: tint) { FolderSymbol(icon: folder.icon) }
                .animation(.snappy(duration: 0.2), value: openFolderID)
        case .liveFolder(let folder):
            FolderDrawing(isOpen: openFolderID == folder.id, tint: tint) {
                if let icon = folder.icon { FolderSymbol(icon: icon) } else { Octicon.markGitHub.image(size: 8).foregroundStyle(.white) }
            }
            .animation(.snappy(duration: 0.2), value: openFolderID)
        case .pullRequest(let pullRequest, _, _):
            GitHubColor.kind(pullRequest).octicon.image(size: 14)
                .foregroundStyle(GitHubColor.kind(pullRequest).color)
        case .stack:
            Octicon.stack.image(size: 14).foregroundStyle(.secondary)
        case .liveFolderNote(_, _, let signIn):
            Image(systemName: signIn ? "person.crop.circle.badge.plus" : "info.circle").foregroundStyle(.secondary)
        case .page: Image(systemName: "clock").foregroundStyle(.secondary)
        case .closed: Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondary)
        case .search: Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func favicon(_ url: URL?) -> some View {
        if let image = store.favicons.icon(for: url, pixels: Int((18 * displayScale).rounded())) {
            Image(decorative: image, scale: displayScale).resizable().frame(width: 18, height: 18).clipShape(.rect(cornerRadius: 4))
        } else {
            Image(systemName: "globe").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func label(for row: Row) -> some View {
        switch row {
        case .open(let url):
            Text(Self.shortAddress(url)).fontWeight(.semibold)
        case .pasteAndGo:
            Text("Paste and Go")
        case .command(let command):
            Text(command.title)
        case .tab(let tab):
            titled(tab.displayTitle, tab.url.map(Self.shortAddress))
        case .folderTab(let tab):
            titled(tab.pinName, (tab.pinnedURL ?? tab.url).map(Self.shortAddress))
        case .folder(let folder, _):
            Text(folder.name)
        case .liveFolder(let folder):
            Text(verbatim: folder.name)
        case .pullRequest(let pullRequest, _, _):
            // Written by whoever opened the pull request: never read as Markdown.
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: pullRequest.title)
                    .foregroundStyle(pullRequest.isDraft ? .secondary : .primary)
                Text(verbatim: LiveFolderWording.subtitle(pullRequest))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .stack(let stack, _):
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: stack.name)
                Text(verbatim: LiveFolderWording.stackSubtitle(stack))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .liveFolderNote(_, let note, let signIn):
            Text(note).foregroundStyle(signIn ? .primary : .secondary)
        case .page(let entry):
            titled(entry.displayTitle, Self.shortAddress(entry.url))
        case .closed(let entry):
            titled(entry.displayTitle, Self.shortAddress(entry.url))
        case .search(let suggestion):
            Text(suggestion.query)
        }
    }

    private func titled(_ title: String, _ address: String?) -> some View {
        HStack(spacing: 8) {
            Text(title)
            if let address, address != title {
                Text(address).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func trailing(for row: Row, isSelected: Bool) -> some View {
        switch row {
        case .tab(let tab) where tab.spaceID != store.state.activeSpaceID:
            if let space = store.state.space(tab.spaceID) {
                HStack(spacing: 6) {
                    SpaceBadge(space: space, side: 18)
                    Text("in \(space.name)")
                }
                .foregroundStyle(.secondary)
            }
        case .tab(let tab) where tab.id != store.state.activeTabID:
            Text("Switch to Tab").foregroundStyle(.secondary)
        case .pasteAndGo:
            if let key = store.settings.keybindings.symbols(for: .pasteAndGo) {
                Text(key).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        case .command(.copyURL):
            if let key = store.settings.keybindings.symbols(for: .copyLink) {
                Text(key).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        case .folder(let folder, let tabs):
            HStack(spacing: 6) {
                Text(tabs.count == 1 ? "1 tab" : "\(tabs.count) tabs")
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(openFolderID == folder.id ? 90 : 0))
            }
            .foregroundStyle(.secondary)
        case .liveFolder(let folder):
            HStack(spacing: 6) {
                if let liveFolders {
                    Text(liveFolders.isSignedIn ? LiveFolderWording.updated(liveFolders.status(folder.id).lastSuccessAt, now: .now)
                         : "Not signed in")
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(openFolderID == folder.id ? 90 : 0))
            }
            .foregroundStyle(.secondary)
        case .pullRequest(let pullRequest, _, _):
            PullRequestMarks(pullRequest: pullRequest)
        case .stack(let stack, _):
            StackMarks(stack: stack)
        default:
            if isSelected { Text("↩").foregroundStyle(.secondary) }
        }
    }

    /// The address without its scheme, `www.` or a lone trailing slash, as the sidebar shows hosts.
    static func shortAddress(_ url: URL) -> String {
        var address = url.absoluteString
        for prefix in ["https://", "http://"] where address.hasPrefix(prefix) { address.removeFirst(prefix.count) }
        if address.hasPrefix("www.") { address.removeFirst(4) }
        if address.hasSuffix("/"), address.dropLast().contains("/") == false { address.removeLast() }
        return address
    }

    // MARK: Typing

    /// The typed text, without any completion, once the user has typed; nil for the untouched address.
    private var query: String? {
        let typed = completion?.typed ?? text
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || typed == initialText ? nil : trimmed
    }

    /// A tab's address before anything's typed has no row chosen, so ↩ goes to the address in the field.
    private var firstSelection: Int { editsAddress && query == nil ? -1 : 0 }

    private func hoverSelect(_ index: Int) {
        let pointer = NSEvent.mouseLocation
        guard pointer != pointerWhenChosen else { return }
        pointerWhenChosen = pointer
        selectedIndex = index
    }

    private func start() {
        pointerWhenChosen = NSEvent.mouseLocation
        if editsAddress {
            text = store.activeTab?.url?.absoluteString ?? ""
            initialText = text
        }
        selectedIndex = firstSelection
        fieldFocused = true
        // After the field has the text, or setting it moves the caret to the end.
        Task { selection = text.isEmpty ? nil : TextSelection(range: text.startIndex..<text.endIndex) }
    }

    private func lookUp() async {
        guard !store.searchesPrivately else { return }
        guard let query else {
            lookup = AddressPanel.Lookup()
            if mode == .editAddress, let host = store.activeTab?.url?.host() {
                sitePages = await AddressPanel.historyLookup(for: host, in: store).pages
            }
            return
        }
        await AddressPanel.lookUp(query, after: lookup, in: store) { lookup = $0 }
    }

    /// Completes the field to a visited site while typing at its end; never on a deletion, so
    /// backspace takes the completion away and leaves it away. As the iPhone's search panel does.
    private func textDidChange(from old: String, to new: String) {
        if let completion, new == completion.text { return }
        let previous = completion
        completion = nil
        // The first key over the selected address replaces all of it, even its own first letter.
        let replacesAddress = old == initialText && new.count == 1
        let isDeletion: Bool
        if let previous {
            // Backspace over the selected completion leaves what was typed; backspace after it was
            // accepted leaves all but its last letter, told from typing its next letter by length.
            isDeletion = previous.typed.hasPrefix(new)
                || (previous.text.hasPrefix(new) && new.count == previous.text.count - 1
                    && new.count != previous.typed.count + 1)
        } else {
            isDeletion = old.hasPrefix(new) && new.count < old.count && !replacesAddress
        }
        guard !isDeletion, !store.searchesPrivately, new != initialText, new.allSatisfy(\.isASCII),
              previous != nil || replacesAddress || caretIsAtEnd(of: new),
              let found = InlineCompletion(completing: new, from: completionHosts) else { return }
        completion = found
        text = found.text
        let start = found.text.index(found.text.startIndex, offsetBy: found.typed.count)
        selection = TextSelection(range: start..<found.text.endIndex)
    }

    /// No selection known, or a caret at the end of `text` (the selection can lag it by a key).
    private func caretIsAtEnd(of text: String) -> Bool {
        guard !text.isEmpty, case .selection(let range)? = selection?.indices else { return true }
        return range.isEmpty && range.lowerBound >= text.index(before: text.endIndex)
    }

    // MARK: Opening

    private func open(_ row: Row, inBackground: Bool) {
        switch row {
        case .open(let url):
            if inBackground {
                openInBackground(url)
            } else {
                store.submit(text)
            }
        case .pasteAndGo:
            if let pasted = NSPasteboard.general.string(forType: .string) { store.submit(pasted) }
        case .command(let command):
            store.copyActivePageLink(raw: command == .copyRawURL)
        case .tab(let tab), .folderTab(let tab):
            // A blank pane (Add Split View) takes the tab chosen for it, where it can.
            if let blank = store.activeBlankPane, store.fillBlankPane(blank, with: tab.id) { break }
            store.activate(tab.id)
        case .folder(let folder, _):
            // Opens or closes in place; the bar stays.
            return toggleFolder(folder.id)
        case .liveFolder(let folder):
            return toggleFolder(folder.id)
        case .pullRequest(let pullRequest, let folder, _):
            guard pullRequest.hasGitHubURL else { return }
            store.openLiveFolderItem(pullRequest.url, item: pullRequest.id, inLiveFolder: folder.id)
        case .stack(let stack, let folder):
            guard let url = stack.url else { return }
            store.openLiveFolderItem(url, item: stack.id, inLiveFolder: folder.id)
        case .liveFolderNote(_, _, let signIn):
            guard signIn else { return }
            openWindow(id: GitHubSignInView.windowID)
        case .page(let entry):
            if inBackground { openInBackground(entry.url) } else { store.open(historyPage: entry.url) }
        case .closed(let entry):
            store.restore(entry.id)
        case .search(let suggestion):
            if inBackground, let url = store.settings.searchEngine.url(for: suggestion.query) {
                openInBackground(url)
            } else {
                store.search(suggestion.query)
            }
        }
        dismiss()
    }

    private var tint: Color { store.state.activeSpace.color.color }

    private func openInBackground(_ url: URL) {
        _ = store.openLink(url, inBackground: true, inSpace: nil, from: nil, handoff: nil)
    }
}
