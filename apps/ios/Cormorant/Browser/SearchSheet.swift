import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI

/// The search panel: an in-place overlay (not a `.sheet`) that rides on the keyboard, with the
/// full URL selected in the field (empty for a new tab) and suggestions below it, grouped by kind.
/// It holds a set height while you type (rows scroll inside it); its handle drags it up to fill the
/// space above the keyboard.
///
/// Untouched, it lists open tabs and recently closed ones. Typing completes the field to a visited
/// site (the rest selected, so the next key replaces it) and lists matching open tabs, history,
/// closed tabs and searches (the typed text, earlier searches, and the engine's suggestions).
/// Composing a new tab, the tab it came from is listed first, to edit its address. Opened with
/// Search Tabs, a Tabs token limits it to open tabs.
///
/// Closes on submit, on choosing a row, on a tap outside, on a swipe down, on Escape, and when
/// the keyboard goes away; the owner does that by watching `isFocused`.
struct SearchSheet: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders: LiveFolders?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let url: URL?
    var isFocused: FocusState<Bool>.Binding
    /// VoiceOver's cursor, moved to the field when the Edit row fills it (the row itself goes away).
    @AccessibilityFocusState private var fieldHasVoiceOver: Bool
    let onDismiss: () -> Void
    /// False over the empty state: there's no page to dim, so the launch screen's background stays put.
    var dimsPage = true
    /// The panel's top edge in global coordinates, so the empty state can keep its mark above it.
    var onPanelTopChange: (CGFloat) -> Void = { _ in }

    @State private var text = ""
    @State private var selection: TextSelection?
    @State private var initialText = ""
    /// A suggestion `fill` put in the field, so the change isn't taken for typing and completed.
    @State private var filled: String?
    /// The handle's drag so far, down positive. Gesture state, so a drag the system cancels (the app
    /// leaving the foreground mid-drag) puts the panel back rather than leaving it pulled.
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var dragTranslation: CGFloat = 0
    /// Where a drag that closes the panel let go, so it leaves from there rather than springing back.
    @State private var releasedOffset: CGFloat = 0
    /// Dragged up to fill the space above the keyboard; otherwise about half of it.
    @State private var isExpanded = false
    /// Between the top of the safe area and the keyboard.
    @State private var availableHeight: CGFloat = 0
    /// The URL is selected once, when focus first lands; refocusing later keeps the user's caret.
    @State private var didSelectInitially = false
    /// The site the field completes the typed text to; its suffix is the selected end of `text`.
    @State private var completion: InlineCompletion?
    /// Visited sites, best first, to complete to: the active Space's profile's, as every history row
    /// here is (history follows the profile). Read once, so a keystroke is completed in the same
    /// update that delivers it: anything slower can land after the field has taken the next key, and
    /// setting the text then would drop that key.
    @State private var completionHosts: [String] = []
    /// History and engine results, for `lookup.text`.
    @State private var lookup = Lookup()
    /// This panel, to `PasteAndGo`.
    @State private var pasteOwner = UUID()
    /// The pinned folder or live folder whose contents show under the grid, from its tile.
    @State private var openFolderID: UUID?
    @State private var showsLiveFolderSettings = false
    @State private var showsGitHubSignIn = false
    @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 18

    private static let dismissDistance: CGFloat = 70

    typealias Lookup = AddressPanel.Lookup
    typealias Shown = AddressPanel.Shown

    /// What a lookup depends on; a change starts a new one.
    private struct LookupKey: Equatable {
        let query: String?
        let profileID: UUID
        let engine: SearchEngine
        let asksEngine: Bool
        let isPrivate: Bool
    }

    var body: some View {
        let shown = self.shown
        ZStack(alignment: .bottom) {
            scrim
            panel(shown)
                .offset(y: panelOffset(hasRows: !shown.isEmpty))
                // Outside the drag offset: where the panel rests, not where a finger holds it.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { onPanelTopChange($0) }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { availableHeight = $0 }
        .onAppear {
            text = url?.absoluteString ?? ""
            initialText = text
            isFocused.wrappedValue = true
        }
        // A selection set before the field is first responder is dropped, so select on focus.
        .onChange(of: isFocused.wrappedValue, initial: true) { _, focused in
            guard focused, !didSelectInitially else { return }
            didSelectInitially = true
            Task { selectAll() }
        }
        .onChange(of: text) { old, new in textDidChange(from: old, to: new) }
        .onChange(of: query) {
            // An open folder the text no longer finds closes, so it isn't left open unseen (as on the Mac).
            if let openFolderID, !shown.pinItems.contains(where: { $0.id == openFolderID }),
               !shown.liveFolders.contains(where: { $0.id == openFolderID }) {
                self.openFolderID = nil
            }
        }
        .onChange(of: isTabSearch, initial: true) {
            Self.offerPaste(owner: pasteOwner, store: store, onDismiss: onDismiss)
        }
        .onDisappear { PasteAndGo.release(pasteOwner) }
        .sheet(isPresented: $showsLiveFolderSettings) { SettingsView(opensLiveFolders: true) }
        .sheet(isPresented: $showsGitHubSignIn) { GitHubSignInSheet() }
        .task(id: store.activeProfileID) {
            completionHosts = await store.browsingHistory?.completionHosts(profile: store.activeProfileID) ?? []
        }
        .task(id: LookupKey(query: isTabSearch ? nil : query, profileID: store.activeProfileID,
                            engine: store.settings.searchEngine,
                            asksEngine: store.settings.searchSuggestions,
                            isPrivate: store.searchesPrivately)) {
            await lookUp()
        }
    }

    private var isTabSearch: Bool { store.isSearchingTabs }
    /// Incognito: the panel goes dark and keeps to what's typed (`BrowserStore.searchesPrivately`).
    private var isPrivate: Bool { store.searchesPrivately }
    /// The Incognito button shows while composing a new tab, not while editing this tab's address.
    private var offersIncognito: Bool { (store.isComposingNewTab || store.activeSession == nil) && !isTabSearch }

    // MARK: Chrome

    /// Dims the page; a tap anywhere on it closes the panel.
    private var scrim: some View {
        Color(white: 0, opacity: dimsPage ? 0.24 : 0)
            .ignoresSafeArea()
            .contentShape(.rect)
            .onTapGesture(perform: onDismiss)
            .transition(.opacity)
            .accessibilityLabel("Close search")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onDismiss() }
    }

    /// A set height whatever it lists, so typing never resizes it: about half the space above the
    /// keyboard, or all of it once dragged up. Just the field when there's nothing to list.
    private func panel(_ shown: Shown) -> some View {
        VStack(spacing: 0) {
            grabber(hasRows: !shown.isEmpty)
            field
                .padding(.horizontal, 12)
                .layoutPriority(1)
            results(shown)
        }
        .padding(.bottom, 8)
        .frame(height: panelHeight(hasRows: !shown.isEmpty), alignment: .top)
        .frame(maxWidth: 640)
        // Incognito is dark in light mode too, its keyboard with it.
        .environment(\.colorScheme, isPrivate ? .dark : colorScheme)
        // Tinted toward the background so titles stay legible over busy pages; nearly black in Incognito.
        .glassEffect(.regular.tint(isPrivate ? Color.incognitoBackground.opacity(0.92) : Color(.systemBackground).opacity(0.4)),
                     in: .rect(cornerRadius: 30, style: .continuous))
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isPrivate)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .accessibilityAction(.escape) { onDismiss() }
    }

    /// Margins: 8 under the panel (above the keyboard), 8 over it when it's dragged all the way up.
    private var expandedHeight: CGFloat { max(0, availableHeight - 16) }
    private var restingHeight: CGFloat { min(expandedHeight, max(availableHeight * 0.55, fieldHeight * 4)) }

    /// Follows the handle between the two heights; nil (hugging the field) with no rows.
    private func panelHeight(hasRows: Bool) -> CGFloat? {
        guard hasRows, availableHeight > 0 else { return nil }
        let base = isExpanded ? expandedHeight : restingHeight
        return min(expandedHeight, max(restingHeight, base - dragTranslation))
    }

    /// How far the handle has pulled the panel down below its resting height, toward closing.
    private func panelOffset(hasRows: Bool) -> CGFloat {
        max(0, dragTranslation - slack(hasRows: hasRows)) + releasedOffset
    }

    /// How far the handle travels down before the panel itself moves: from all the way up to resting.
    private func slack(hasRows: Bool) -> CGFloat {
        hasRows && isExpanded ? expandedHeight - restingHeight : 0
    }

    /// The handle drags the panel up to fill the space above the keyboard, back down, and further
    /// down to close it. Only the handle, so dragging never fights text selection or scrolling.
    /// Measured in global space: the handle rides the offset it drives, so local translations
    /// would feed back and make the panel stutter between two positions.
    private func grabber(hasRows: Bool) -> some View {
        Capsule()
            .fill(.secondary.opacity(0.5))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 22)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .updating($dragTranslation) { value, translation, _ in translation = value.translation.height }
                    .onEnded { value in
                        let travel = slack(hasRows: hasRows)
                        // A fling down closes it from its resting height, not from all the way up.
                        if value.translation.height - travel > Self.dismissDistance
                            || (travel == 0 && value.predictedEndTranslation.height > Self.dismissDistance * 2) {
                            releasedOffset = max(0, value.translation.height - travel)
                            onDismiss()
                            return
                        }
                        guard hasRows else { return }
                        let base = isExpanded ? expandedHeight : restingHeight
                        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .snappy) {
                            isExpanded = base - value.predictedEndTranslation.height > (restingHeight + expandedHeight) / 2
                        }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(isExpanded ? "Show Fewer Results" : "Show More Results")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .snappy) { isExpanded.toggle() }
            }
            .accessibilityHidden(!hasRows)
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if isTabSearch { tabsToken }
            TextField(isTabSearch ? "Search open tabs" : "Search or enter address", text: $text, selection: $selection)
                .focused(isFocused)
                .keyboardType(.webSearch)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(submit)
                .onKeyPress(.escape) {
                    onDismiss()
                    return .handled
                }
                .accessibilityLabel(isTabSearch ? "Search open tabs" : "Search or enter address")
                .accessibilityFocused($fieldHasVoiceOver)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    text = ""
                    isFocused.wrappedValue = true
                }
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(.rect)
            }
            if offersIncognito { incognitoButton }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(minHeight: fieldHeight)
        .background(.fill.tertiary, in: .capsule)
    }

    /// Opens the tab being composed in Incognito, or not: the sunglasses filled and "Incognito" beside
    /// them when on, outlined when off.
    private var incognitoButton: some View {
        Button {
            store.setComposesIncognito(!store.composesIncognito)
            isFocused.wrappedValue = true
        } label: {
            HStack(spacing: 6) {
                if store.composesIncognito {
                    Text("Incognito")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                IncognitoGlyph(icon: store.settings.incognitoIcon, isOn: store.composesIncognito)
                    .frame(width: iconSide * 1.4)
                    .foregroundStyle(store.composesIncognito ? .primary : .secondary)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Incognito")
        .accessibilityValue(store.composesIncognito ? "On" : "Off")
        .accessibilityHint(store.composesIncognito ? "Opens this tab as usual" : "Opens this tab in Incognito")
        .accessibilityAddTraits(store.composesIncognito ? .isSelected : [])
        .accessibilityIdentifier("IncognitoToggle")
    }

    /// Says the field searches open tabs only; tapping it searches everything again.
    private var tabsToken: some View {
        Button {
            store.stopSearchingTabs()
            isFocused.wrappedValue = true
        } label: {
            HStack(spacing: 4) {
                Text("Tabs")
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(.brandCyanForeground))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(.brandCyan), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Open tabs only")
        .accessibilityHint("Searches everything instead")
    }

    // MARK: Results

    @ViewBuilder
    private func results(_ shown: Shown) -> some View {
        if !shown.isEmpty {
            ScrollView {
                rows(shown)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, 6)
        }
    }

    /// Open tabs, history, closed tabs, then searches, with a gap between kinds rather than a heading:
    /// the Switch pill, the time since closing and the search icon tell them apart.
    private func rows(_ shown: Shown) -> some View {
        VStack(spacing: 8) {
            if shown.incognitoNote { incognitoNote }
            if !shown.pinItems.isEmpty || !shown.liveFolders.isEmpty {
                PinGrid(items: shown.pinItems, liveFolders: shown.liveFolders, openFolderID: openFolderID,
                        onOpen: { tab in
                            if tab.id == store.state.activeTabID { store.cancelComposing() } else { store.activate(tab.id) }
                            onDismiss()
                        },
                        onToggleFolder: toggleFolder)
                openFolder(shown)
            }
            if isTabSearch {
                SectionHeader(title: shown.tabsHeader)
            }
            // What the open folder lists isn't listed again.
            let inOpenFolder = AddressPanel.tabsInOpenFolder(openFolderID, shown: shown, in: store, liveFolders: liveFolders)
            let openTabs = shown.openTabs.filter { !inOpenFolder.contains($0.id) }
            let pullRequests = shown.pullRequests.filter { !isOpenLiveFolder($0.folder.id, in: shown) }
            if !openTabs.isEmpty {
                VStack(spacing: 0) { ForEach(openTabs) { tabRow($0) } }
            }
            if !pullRequests.isEmpty {
                VStack(spacing: 0) {
                    ForEach(pullRequests) { match in pullRequestRow(match.pullRequest, folder: match.folder) }
                }
                .padding(.horizontal, -6)
            }
            if !shown.pages.isEmpty {
                VStack(spacing: 0) { ForEach(shown.pages, id: \.key) { pageRow($0) } }
            }
            if !shown.closed.isEmpty {
                VStack(spacing: 0) { ForEach(shown.closed) { closedRow($0) } }
            }
            if !shown.searches.isEmpty {
                VStack(spacing: 0) { ForEach(shown.searches, id: \.self) { searchRow($0) } }
            }
        }
        .padding(.horizontal, 12)
    }

    private var shown: Shown { Self.shown(for: query, lookup: lookup, in: store, liveFolders: liveFolders) }

    private var incognitoNote: some View {
        VStack(spacing: 6) {
            Text("You’re browsing Incognito")
                .font(.headline)
            Text("Pages and searches aren’t kept. Sign-ins and site data end when the last Incognito tab closes.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 28)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("IncognitoNote")
    }

    static func shown(for query: String?, lookup: Lookup, in store: BrowserStore, liveFolders: LiveFolders? = nil) -> Shown {
        AddressPanel.shown(for: query, lookup: lookup, in: store, liveFolders: liveFolders)
    }

    // MARK: Folders

    /// A folder tile opens its contents under the grid, or closes them; one folder at a time. The
    /// panel grows to its full height to make room.
    private func toggleFolder(_ folderID: UUID) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.28)) {
            if openFolderID == folderID {
                openFolderID = nil
            } else {
                openFolderID = folderID
                isExpanded = true
            }
        }
    }

    /// The open folder's contents, when its tile is in the grid: a pinned folder's tabs, or a live
    /// folder's pull requests under when it last updated and its ⋯ menu.
    @ViewBuilder
    private func openFolder(_ shown: Shown) -> some View {
        if let openFolderID {
            if let item = shown.pinItems.first(where: { $0.id == openFolderID }), case .folder(let folder, let tabs) = item {
                VStack(alignment: .leading, spacing: 0) {
                    OpenFolderHeader(title: folder.name, count: FolderCard.count(tabs.count))
                    ForEach(tabs) { tabRow($0, inFolder: true) }
                }
                .transition(.opacity)
            } else if let folder = shown.liveFolders.first(where: { $0.id == openFolderID }) {
                OpenLiveFolder(folder: folder,
                               onOpen: { openPullRequest($0, folder: folder) },
                               onOpenInTab: { openPullRequestInTab($0, folder: folder) },
                               onOpenStack: { openStackInTab($0, folder: folder) },
                               onSettings: { showsLiveFolderSettings = true },
                               onSignIn: { showsGitHubSignIn = true })
                    .transition(.opacity)
            }
        }
    }

    private func isOpenLiveFolder(_ folderID: UUID, in shown: Shown) -> Bool {
        folderID == openFolderID && shown.liveFolders.contains { $0.id == folderID }
    }

    private func pullRequestRow(_ pullRequest: GitHubPullRequest, folder: LiveFolder) -> some View {
        PullRequestRow(pullRequest: pullRequest, folder: folder,
                       onOpen: { openPullRequest(pullRequest, folder: folder) },
                       onOpenInTab: { openPullRequestInTab(pullRequest, folder: folder) })
    }

    /// As "Open in the GitHub app" says: the app, or the pull request's own tab.
    private func openPullRequest(_ pullRequest: GitHubPullRequest, folder: LiveFolder) {
        LiveFolderOpening.open(pullRequest, folder: folder, store: store) {
            openPullRequestInTab(pullRequest, folder: folder)
        }
    }

    private func openPullRequestInTab(_ pullRequest: GitHubPullRequest, folder: LiveFolder) {
        guard LiveFolderOpening.openInTab(pullRequest, folder: folder, store: store) else { return }
        onDismiss()
    }

    private func openStackInTab(_ stack: LiveFolderStack, folder: LiveFolder) {
        guard LiveFolderOpening.openInTab(stack, folder: folder, store: store) else { return }
        onDismiss()
    }

    /// The typed text, without any completion, once the user has typed; nil for the untouched URL.
    private var query: String? {
        let typed = completion?.typed ?? text
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || typed == initialText ? nil : trimmed
    }

    // MARK: Rows

    /// `inFolder`: listed in an open folder's contents, where the tab it was opened from is gone to,
    /// as its pin tile would, not edited.
    private func tabRow(_ tab: CormorantCore.Tab, inFolder: Bool = false) -> some View {
        // In a folder, as its pin tile and the switcher's folder panel show it: the pinned page's.
        let url = inFolder ? tab.pinnedURL ?? tab.url : tab.url
        let title = inFolder ? tab.pinName : tab.displayTitle
        let host = url?.displayHost ?? ""
        let isActive = tab.id == store.state.activeTabID
        // Composing a new tab, the tab it was opened from offers its address for editing.
        let editsTab = isActive && store.isComposingNewTab && !inFolder
        let checks = liveFolders?.tabMark(forTabAt: tab.url).map { ", \($0.label)" } ?? ""
        return SuggestionRow(
            title: Text(title), subtitle: host,
            accessibilityLabel: editsTab ? "Edit address: \(title)" : title,
            accessibilityValue: editsTab ? "\(host)\(checks)" : "\(host), open tab\(checks)"
        ) {
            FaviconView(favicons: store.favicons, url: url, host: host, side: iconSide, whitensDarkGlyphs: true)
                .checksBadge(url: tab.url, side: iconSide)
        } trailing: {
            if editsTab {
                Image(systemName: "pencil")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if isActive {
                Text("Current")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                SwitchPill()
            }
        } action: {
            if editsTab {
                editActiveTab()
            } else {
                if !isActive { store.activate(tab.id) } else if store.isComposingNewTab { store.cancelComposing() }
                onDismiss()
            }
        }
        .accessibilityHint(editsTab ? "Edits this tab's address" : isActive ? "Shows this tab" : "Switches to this tab")
    }

    private func pageRow(_ page: HistoryEntry) -> some View {
        let host = page.url.displayHost
        return SuggestionRow(
            title: Text(page.displayTitle), subtitle: page.url.displayString,
            accessibilityLabel: page.displayTitle, accessibilityValue: "\(host), history"
        ) {
            FaviconView(favicons: store.favicons, url: page.url, host: host, side: iconSide, whitensDarkGlyphs: true)
        } trailing: {
            EmptyView()
        } action: {
            store.open(historyPage: page.url)
            onDismiss()
        }
        .accessibilityHint(store.isComposingNewTab || store.activeTab == nil ? "Opens this page in a new tab" : "Opens this page")
    }

    private func closedRow(_ page: ArchivedTab) -> some View {
        let host = page.url.displayHost
        return SuggestionRow(
            title: Text(page.displayTitle), subtitle: host,
            accessibilityLabel: page.displayTitle,
            accessibilityValue: "\(host), closed \(page.archivedAt.formatted(.relative(presentation: .named)))"
        ) {
            FaviconView(favicons: store.favicons, url: page.url, host: host, side: iconSide, whitensDarkGlyphs: true)
        } trailing: {
            Text(Self.age(of: page.archivedAt))
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } action: {
            store.restore(page.id)
            onDismiss()
        }
        .accessibilityHint("Reopens this page")
    }

    private func searchRow(_ search: SearchSuggestion) -> some View {
        let kind = switch search.source {
        case .typed: "Search"
        case .history: "Earlier search"
        case .engine: "Suggested search"
        }
        return HStack(spacing: 0) {
            SuggestionRow(
                title: highlighted(search.query), subtitle: nil,
                accessibilityLabel: search.query, accessibilityValue: kind
            ) {
                Image(systemName: search.source == .history ? "clock.arrow.circlepath" : "magnifyingglass")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: iconSide, height: iconSide)
            } trailing: {
                EmptyView()
            } action: {
                store.search(search.query)
                onDismiss()
            }
            .accessibilityHint("Searches \(store.settings.searchEngine.name)")
            .accessibilityAction(named: "Edit Search") { fill(search.query) }

            if search.source != .typed {
                Button("Edit Search", systemImage: "arrow.up.left") { fill(search.query) }
                    .labelStyle(.iconOnly)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityHidden(true)
            }
        }
    }

    /// `suggestion` with the part past what was typed in bold, as search engines show their suggestions.
    private func highlighted(_ suggestion: String) -> Text {
        guard let typed = query, suggestion.count > typed.count,
              suggestion.lowercased().hasPrefix(typed.lowercased()) else { return Text(suggestion) }
        let split = suggestion.index(suggestion.startIndex, offsetBy: typed.count)
        return Text("\(Text(suggestion[..<split]))\(Text(suggestion[split...]).bold())")
    }

    // MARK: Lookups

    /// History matches at once, then (for a search, not an address) the engine's suggestions after
    /// a pause. Cancelled by the next key.
    private func lookUp() async {
        guard !isTabSearch, !store.searchesPrivately, let query else {
            lookup = Lookup()
            return
        }
        await AddressPanel.lookUp(query, after: lookup, in: store) { lookup = $0 }
    }

    /// Completes the field to a visited site while the user types at its end; never on a deletion,
    /// so backspace takes the completion away and leaves it away.
    private func textDidChange(from old: String, to new: String) {
        // Our own fill, or a suggestion put in to edit: a search stays a search.
        if let completion, new == completion.text { return }
        if let filled, new == filled {
            self.filled = nil
            return
        }
        filled = nil
        let previous = completion
        completion = nil
        // The first key over the selected address replaces all of it, even when it's the address's
        // own first letter ("h" over "https://…").
        let replacesAddress = old == initialText && new.count == 1
        let isDeletion: Bool
        if let previous {
            // Backspace over the selected completion leaves what was typed. Backspace after the
            // completion was accepted (the caret put after it) leaves all of it but its last letter;
            // that's told from typing its next letter by length, except for a two-letter suffix.
            isDeletion = previous.typed.hasPrefix(new)
                || (previous.text.hasPrefix(new) && new.count == previous.text.count - 1
                    && new.count != previous.typed.count + 1)
        } else {
            isDeletion = old.hasPrefix(new) && new.count < old.count && !replacesAddress
        }
        // Typing over a completion or the address replaces a selection, so the caret is at the end by
        // definition (and the selection binding may still hold the old range).
        guard !isDeletion, !isTabSearch, !store.searchesPrivately, new != initialText, new.allSatisfy(\.isASCII),
              previous != nil || replacesAddress || caretIsAtEnd(of: new),
              let found = InlineCompletion(completing: new, from: completionHosts) else { return }
        apply(found)
    }

    private func apply(_ found: InlineCompletion) {
        completion = found
        text = found.text
        // In the same update as the text: set any later, the caret stays where the key went in, and
        // the next key lands in front of the suffix. Again once the text has reached the field, in
        // case that moved the caret.
        selectSuffix(of: found)
        Task { selectSuffix(of: found) }
    }

    private func selectSuffix(of found: InlineCompletion) {
        guard text == found.text, completion == found else { return }
        let start = text.index(text.startIndex, offsetBy: found.typed.count)
        selection = TextSelection(range: start..<text.endIndex)
    }

    /// No selection (or none known), or a caret at the end of `text`.
    private func caretIsAtEnd(of text: String) -> Bool {
        guard !text.isEmpty, case .selection(let range)? = selection?.indices else { return true }
        // The binding can lag the text by a keystroke; a caret past the old end is still the end.
        return range.isEmpty && range.lowerBound >= text.index(before: text.endIndex)
    }

    // MARK: Actions

    private func submit() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Self.submit(text, shown: shown, in: store)
        onDismiss()
    }

    static func submit(_ text: String, shown: Shown, in store: BrowserStore) {
        AddressPanel.submit(text, shown: shown, in: store)
    }

    /// Offers Paste and Go (or Search) in the field's edit menu, submitting as the field does, except
    /// while searching tabs only: Return picks a tab there, and Paste and Go would read as leaving
    /// for a page.
    static func offerPaste(owner: UUID, store: BrowserStore, onDismiss: @escaping () -> Void) {
        if store.isSearchingTabs {
            PasteAndGo.release(owner)
        } else {
            PasteAndGo.target = PasteAndGo.Target(owner: owner) { pasted in
                store.submit(pasted)
                onDismiss()
            }
        }
    }

    /// Puts a suggestion in the field to edit, the caret at its end.
    private func fill(_ query: String) {
        completion = nil
        filled = query
        text = query
        isFocused.wrappedValue = true
        fieldHasVoiceOver = true
        Task { selection = TextSelection(insertionPoint: text.endIndex) }
    }

    /// Switches from composing a new tab to editing the active one, with its URL selected in the field.
    private func editActiveTab() {
        store.cancelComposing()
        completion = nil
        text = store.activeTab?.url?.absoluteString ?? ""
        initialText = text
        isFocused.wrappedValue = true
        fieldHasVoiceOver = true
        // After the new text has reached the field, or setting it moves the caret to the end.
        Task { selectAll() }
    }

    private func selectAll() {
        selection = text.isEmpty ? nil : TextSelection(range: text.startIndex..<text.endIndex)
    }

    /// "5m", "3h", "2d": enough to tell this morning from last week in a narrow column.
    private static func age(of date: Date, now: Date = .now) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 60 { return "\(max(minutes, 1))m" }
        if minutes < 60 * 24 { return "\(minutes / 60)h" }
        return "\(minutes / (60 * 24))d"
    }
}

/// A light heading over the rows: Search Tabs' count of tabs and matches.
private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Marks an open tab's row: tapping goes to that tab rather than loading the page again.
private struct SwitchPill: View {
    var body: some View {
        Label("Switch", systemImage: "square.on.square")
            .labelStyle(.titleAndIcon)
            .font(.footnote.weight(.semibold))
            .imageScale(.small)
            .foregroundStyle(Color(.brandCyanForeground))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(.brandCyan), in: .capsule)
            .fixedSize()
    }
}

/// One result: an icon, a title over an optional subtitle, and a trailing hint of what tapping does.
private struct SuggestionRow<Leading: View, Trailing: View>: View {
    let title: Text
    let subtitle: String?
    let accessibilityLabel: String
    let accessibilityValue: String
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leading
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .font(.body)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
    }
}


/// The name over an open folder's contents in the new tab panel, with how many it holds.
private struct OpenFolderHeader: View {
    let title: String
    let count: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Text(count)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

/// A live folder opened in the new tab panel: its name, when it last updated (or why it couldn't)
/// and its ⋯ menu, over its pull requests. Signed out, a button to sign in. It counts as on screen,
/// so an old list refreshes (`LiveFolders`).
private struct OpenLiveFolder: View {
    @Environment(LiveFolders.self) private var liveFolders
    let folder: LiveFolder
    let onOpen: (GitHubPullRequest) -> Void
    let onOpenInTab: (GitHubPullRequest) -> Void
    let onOpenStack: (LiveFolderStack) -> Void
    let onSettings: () -> Void
    let onSignIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !liveFolders.isSignedIn {
                Button("Sign In to GitHub", action: onSignIn)
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("LiveFolderSignIn")
            } else {
                let rows = liveFolders.rows(folder)
                ForEach(LiveFolderItem.items(rows)) { item in
                    switch item {
                    case .pullRequest(let pullRequest):
                        PullRequestRow(pullRequest: pullRequest, folder: folder, onOpen: { onOpen(pullRequest) },
                                       onOpenInTab: { onOpenInTab(pullRequest) })
                            .padding(.horizontal, -6)
                    case .stack(let stack):
                        StackGroup(stack: stack, folder: folder, onOpen: onOpen, onOpenInTab: onOpenInTab,
                                   onOpenStack: { onOpenStack(stack) })
                            .padding(.horizontal, -6)
                    }
                }
                if rows.isEmpty {
                    Text(LiveFolderWording.emptyNote(liveFolders.status(folder.id),
                                                     isRefreshing: liveFolders.refreshing.contains(folder.id)))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 10)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("OpenLiveFolder")
        .onAppear { liveFolders.setOnScreen(folder.id, true) }
        .onDisappear { liveFolders.setOnScreen(folder.id, false) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if liveFolders.isSignedIn {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(LiveFolderWording.status(liveFolders.status(folder.id),
                                                      isRefreshing: liveFolders.refreshing.contains(folder.id), now: context.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            Spacer(minLength: 0)
            Menu {
                LiveFolderMenu(folder: folder, showsStatus: false, onSettings: onSettings)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .background(Color(.tertiarySystemFill), in: .circle)
            }
            .tint(.primary)
            .accessibilityLabel("Live Folder Actions")
        }
        .padding(.horizontal, 4)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}
