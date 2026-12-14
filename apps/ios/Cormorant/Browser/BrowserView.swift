import CormorantBrowser
import CormorantCore
import QuickLook
import SwiftUI

/// The main screen: the active tab's web view under a bottom bar, with the search panel and the
/// page-actions sheet on top.
struct BrowserView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var handoffs = HandoffPresenter()
    @State private var showSwitcher = false
    @State private var showActions = false
    @State private var showManageSpaces = false
    @State private var isSearching = false
    @State private var barHeight: CGFloat = 0
    /// The band under the status bar that says "Incognito" on an Incognito tab.
    @ScaledMetric(relativeTo: .caption2) private var incognitoLabelHeight: CGFloat = 20
    /// The search panel's top edge in global coordinates, once it has laid out; the empty state keeps
    /// its mark above it.
    @State private var searchPanelTop: CGFloat?
    /// A keyboard is on screen. The bar stays put underneath it (see
    /// `.ignoresSafeArea(.keyboard)`), and VoiceOver mustn't find them in among a page's form fields.
    @State private var keyboardCoversBar = false
    /// Top of the bar (find bar included) in global coordinates, for the toast to sit above.
    @State private var barTop: CGFloat?
    /// The launch screen's bird is still up, over the wash, until the page the app opens on has drawn
    /// or the search panel comes up.
    @State private var isLaunching = true
    @FocusState private var searchFocused: Bool

    /// The page, the bar, the search panel and the toast, before the sheets and covers on them.
    private var screen: some View {
        ZStack {
            if store.showsSplit {
                // As the page is, below.
                SplitScreen(barHeight: barHeight)
                    .ignoresSafeArea(.container, edges: store.pageRunsUnderStatusBar ? .all : [.horizontal, .bottom])
                    .ignoresSafeArea(.keyboard)
            } else if let session = store.activeSession {
                // Under the status bar (unless that's off), and under the bottom bar so its inset
                // scrolls the page clear of it. The container also runs to the screen's edges at the
                // sides, for swipes that start there; the page in it doesn't (landscape, or a
                // status-bar column at the side on the iPhone Duo).
                WebViewContainer(webView: session.webView, barHeight: barHeight,
                                 backSwipeClose: Self.backSwipeClose(for: session, in: store))
                    // Below Incognito's label.
                    .padding(.top, store.showsIncognitoStrip ? incognitoLabelHeight : 0)
                    .ignoresSafeArea(.container, edges: store.pageRunsUnderStatusBar ? .all : [.horizontal, .bottom])
                    .ignoresSafeArea(.keyboard)
            }
            // Behind the bird at launch and on a blank tab, and over a new tab's page until it has drawn.
            // Both are there at once (a new tab's web view is blank until it loads), and fade off the
            // page once it has drawn.
            ZStack {
                // Not over a split: the other pane has its page up.
                if store.showsWash, !store.showsSplit {
                    SpaceWash(color: washColor, holdsStill: Self.washHoldsStill)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
                // Also while tabs load, and at launch until the tab it opens on has drawn, so the launch
                // screen's bird stays put until there's something to show.
                if !store.isLoaded || store.activeTab?.url == nil || (isLaunching && store.showsWash) {
                    emptyState
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.35), value: store.showsWash)
            if let session = store.activeSession, let error = session.loadError {
                LoadErrorView(error: error, onRetry: session.retry)
            }
        }
        // Full size even before tabs load: an empty ZStack collapses to a point at the center, and
        // the bar inset attached to it would render mid-screen and then jump down.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Behind the status bar where the page doesn't run under it: the strip with the setting
            // off, and the iPhone Duo's status-bar column, which takes the page's color.
            store.stripColor(in: colorScheme)
                .ignoresSafeArea()
                .statusBarColorScheme(store.statusBarTint(in: colorScheme)?.colorScheme)
        }
        .overlay(alignment: .top) {
            if store.showsIncognitoStrip, store.activeSession != nil {
                IncognitoLabel(icon: store.settings.incognitoIcon)
                    .frame(maxWidth: .infinity)
                    .frame(height: incognitoLabelHeight)
                    .background(Color.incognitoBackground)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                FindOnPageBar(session: store.activeSession)
                BottomBar(
                    session: store.activeSession,
                    url: store.activeTab?.url,
                    isSearching: isSearching,
                    showSwitcher: presentSwitcher,
                    showActions: presentActions
                )
                // Incognito's bar is dark in light mode too.
                .environment(\.colorScheme, store.showsIncognitoStrip ? .dark : colorScheme)
                // Beyond this the three controls stop fitting on one line on a phone. Applied out
                // here so the bar's @ScaledMetric sizes are capped along with its fonts.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                // The search panel replaces the bar while it's up; never two address controls at once.
                // Hidden (but laid out) until tabs load, so it never flashes a 0 count first.
                .opacity(isSearching || !store.isLoaded ? 0 : 1)
                .allowsHitTesting(!isSearching && store.isLoaded)
                .accessibilityHidden(isSearching || !store.isLoaded || keyboardCoversBar)
            }
            // Insets track the EXPANDED bar only. Shrinking them when the bar collapses would move
            // the content, and at the end of a page that offset clamp reads as a scroll-up, which
            // re-expands the bar, which shrinks the content again: a visible flicker.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if store.activeSession?.ui.isBarCollapsed != true, height > 0 { barHeight = height }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { barTop = $0 }
        }
        // The bar never moves for the keyboard (no mid-screen bar while the keyboard animates at
        // launch, none riding up over page form fields); only the search panel avoids it.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // Read from every keyboard frame change rather than paired show/hide events, so the bar
        // comes back however the keyboard leaves.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
            guard let message = UIResponder.KeyboardWillChangeFrameMessage.makeMessage($0) else { return }
            keyboardCoversBar = !message.endFrame.isEmpty && message.endFrame.minY < message.screen.bounds.maxY
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardCoversBar = false
        }
        // After the bar inset, so the panel sits directly on the keyboard rather than above the bar.
        .overlay {
            if isSearching {
                SearchSheet(url: store.isComposingNewTab || store.isSearchingTabs ? nil : store.activeTab?.url,
                            isFocused: $searchFocused, onDismiss: dismissSearch,
                            dimsPage: store.activeTab?.url != nil,
                            // Not from a panel still animating out after a dismiss.
                            onPanelTopChange: { if isSearching { searchPanelTop = $0 } })
                    // Fresh text per tab. Not per intent: the panel's own Edit row switches from composing
                    // a new tab to editing this one, and must keep the field (and its focus) in place.
                    .id(store.state.activeTabID?.uuidString ?? "none")
            }
        }
        // Over the search panel's dimming, so its buttons still take taps while the panel is up.
        .overlay { toast }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3), value: isSearching)
    }

    /// `screen` with the switcher, the sheets and the alerts that go over it.
    private var presentations: some View {
        screen
        .fullScreenCover(isPresented: $showSwitcher, onDismiss: switcherDidDismiss) {
            TabSwitcherView()
                // Keeps the browser in the window under the switcher (it draws its own background), so
                // a tab opened from a card has drawn its page by the time the card hands over to it.
                .presentationBackground(.clear)
        }
        .sheet(isPresented: $showActions, onDismiss: actionsDidDismiss) {
            ActionsSheet(showSearch: {
                // Not deferred to `actionsDidDismiss`: that runs a second or more after the sheet
                // has gone. The field takes focus while the sheet slides away, since nothing
                // is left for the sheet to restore (see `presentActions`).
                showActions = false
                presentSearch()
            })
        }
        // A toast's Move… (a link from another app).
        .sheet(item: moveRequest, onDismiss: searchIfBlank) { request in
            MoveToSpaceSheet(tabID: request.tabID, onMoved: { store.moveRequest = nil })
        }
        .onChange(of: store.moveRequest?.id) { _, id in
            guard id != nil else { return }
            // As for the caret sheet: the panel goes, and nothing is left for the sheet to hand first
            // responder back to, so the panel can take focus should the Space be empty once it closes.
            dismissSearch()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        // A download toast's Show and Open.
        .sheet(isPresented: Bindable(store).showsDownloads) {
            DownloadsView()
        }
        .quickLookPreview(Bindable(store).previewedDownload)
        // A Wallet pass, calendar file or AR model a page handed over, over whatever is up.
        .onChange(of: store.walletPassRequest?.id) { _, id in
            guard id != nil, let request = store.walletPassRequest else { return }
            handoffs.present(pass: request.pass) {
                if store.walletPassRequest?.id == request.id { store.walletPassRequest = nil }
            }
        }
        .onChange(of: store.calendarImport?.id) { _, id in
            guard id != nil, let calendarImport = store.calendarImport else { return }
            handoffs.present(calendarImport) {
                if store.calendarImport?.id == calendarImport.id { store.calendarImport = nil }
            }
        }
        .onChange(of: store.previewedModel) { _, file in
            guard let file else { return }
            handoffs.preview(file) {
                if store.previewedModel == file { store.previewedModel = nil }
            }
        }
        // Asked for through the store (`showManageSpaces()`), from Settings and wherever else.
        .sheet(isPresented: manageSpacesPresented) {
            ManageSpacesView()
        }
        .onChange(of: store.manageSpacesRequest) { presentManageSpaces() }
        .onChange(of: store.showsManageSpaces) { _, shows in
            if !shows { manageSpacesDidClose() }
        }
        .alert("Couldn't read saved tabs.", isPresented: loadFailurePresented) {
            Button("Start Fresh") { store.startFresh() }
        } message: {
            if let name = store.loadFailure?.keptCopyName {
                Text("A copy was kept at \(name).")
            } else {
                Text("No copy could be kept. Starting fresh replaces them.")
            }
        }
        .alert("Tabs Are Stored Outside the App Group", isPresented: storageWarningPresented) {
            Button("OK") { store.dismissStorageFallbackWarning() }
        } message: {
            Text("Cormorant's shared container is unavailable, so the share extension can't send links. Reinstall the app to fix this.")
        }
    }

    var body: some View {
        presentations
        .onChange(of: store.isLoaded) {
            // A URL handed in at cold launch is usually the active tab by the time `isLoaded` flips,
            // but `onOpenURL` can land just after. With no tab yet, give it a moment so the panel and
            // keyboard never flash over the page (no interstitials for a default browser);
            // `searchIfBlank` re-checks, so a tab that arrived meanwhile wins.
            if store.activeTab != nil {
                searchIfBlank()
            } else {
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    searchIfBlank()
                }
            }
        }
        // The alerts take focus; the panel comes up once they're answered.
        .onChange(of: alertIsUp) { searchIfBlank() }
        .onChange(of: store.showsWash) { _, shows in if !shows { isLaunching = false } }
        .onChange(of: isSearching) { _, searching in if searching { isLaunching = false } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { searchIfBlank() }
            // In case a hide never arrives. A keyboard still up on return reports its frame again.
            if phase == .background { keyboardCoversBar = false }
        }
        .onChange(of: store.addressFocusRequest) {
            // From the switcher's "+" or search: present once the cover is gone, or focus can't land.
            if !showSwitcher { presentSearch() }
        }
        .onChange(of: store.closeSheetsRequest) {
            dismissSearch()
            store.moveRequest = nil
            // Settings, if stacked on the sheet, goes with it; `actionsDidDismiss` brings the panel up
            // in an empty Space.
            showActions = false
            // A link from another app opens full screen, not under a switcher left up when the app was
            // last used. No slide: the page is what the app should come up showing.
            if showSwitcher {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { showSwitcher = false }
            }
        }
        .onChange(of: store.state.activeTabID) { _, _ in
            // Archiving, deleting or switching Spaces in Settings' Manage Spaces: Settings stays.
            // (A link from another app closes it through `closeSheetsRequest`.)
            guard !store.isManagingSpacesInSettings else { return }
            // A tab opened from outside (share sheet, URL) must not leave the panel or sheet over the page.
            if store.activeTab?.url != nil {
                dismissSearch()
                // Settings, if stacked on the sheet, goes with it.
                showActions = false
            } else if showActions {
                // The last tab closed under the caret sheet: `actionsDidDismiss` brings the panel up.
                showActions = false
            } else if !showSwitcher {
                // The last tab closed (e.g. by the page's script): back to the empty state.
                searchIfBlank()
            }
        }
        // A Space change with no tab change above: into an empty Space from another empty one brings the
        // panel up; a move's Undo, taking the page on screen back, closes it as switching tabs does.
        .onChange(of: store.state.activeSpaceID) {
            if store.activeTab?.url != nil {
                dismissSearch()
            } else if !showSwitcher {
                searchIfBlank()
            }
        }
        // The keyboard going away (interactive scroll, hardware dismiss) closes the panel with it.
        .onChange(of: searchFocused) { wasFocused, focused in
            if wasFocused, !focused, isSearching { dismissSearch() }
        }
        #if DEBUG
        // `-openActions` launch argument presents the caret sheet once a page is active, for headless
        // simulator checks where nothing can tap the caret.
        .task(id: store.activeTab?.url) {
            guard ProcessInfo.processInfo.arguments.contains("-openActions"), store.activeTab?.url != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { presentActions() }
        }
        #endif
    }

    /// Any tab closes when swiped back from its first page. Not while its history is still being
    /// restored: it would look like a first page.
    static func backSwipeClose(for session: TabSession, in store: BrowserStore) -> WebViewContainer.BackSwipeClose? {
        let tabID = session.tabID
        guard !session.isRestoringHistory else { return nil }
        return .init(destinationSnapshot: { store.backSwipeSnapshot(for: tabID) },
                     close: { store.close(tabID) })
    }

    /// Above the bar; above the search panel while it's up, so it never covers
    /// the field, and hidden if the panel leaves no room. Not while the switcher is up (it shows its
    /// own) or a keyboard for the page covers the bar.
    private var toast: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let anchor = isSearching ? searchPanelTop : barTop
            let lift = anchor.map { max(0, frame.maxY - $0) + 8 }
            // Room for a toast between the status bar and the panel.
            let fits = anchor.map { $0 - frame.minY > 140 } ?? false
            ToastHost(isSuppressed: showSwitcher || !fits || (keyboardCoversBar && !isSearching))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, lift ?? 0)
                .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3), value: lift)
        }
    }

    /// Not while the switcher is up: it presents the sheet itself.
    private var moveRequest: Binding<MoveRequest?> {
        Binding(get: { showSwitcher ? nil : store.moveRequest }, set: { store.moveRequest = $0 })
    }

    /// Dismissed only by its action, which clears the failure.
    private var loadFailurePresented: Binding<Bool> {
        Binding(get: { store.loadFailure != nil }, set: { _ in })
    }

    /// Waits for the load-failure alert so the two never compete.
    private var storageWarningPresented: Binding<Bool> {
        Binding(get: { store.showsStorageFallbackWarning && store.isLoaded && store.loadFailure == nil },
                set: { _ in })
    }

    private var alertIsUp: Bool {
        store.loadFailure != nil || storageWarningPresented.wrappedValue
    }

    /// Under UI tests the wash holds still (`SpaceWash`).
    private static var washHoldsStill: Bool {
        #if DEBUG
        CormorantApp.isUITesting
        #else
        false
        #endif
    }

    /// The launch screen's color until the tabs, and so the Space, are loaded; then the Space's.
    private var washColor: SpaceWashPainter.RGB {
        guard store.isLoaded else { return SpaceWashPainter.launchColor(dark: colorScheme == .dark) }
        return SpaceWashPainter.RGB(store.state.activeSpace.color.rgb)
    }

    /// No tabs (or a tab that hasn't loaded anything): the launch screen's bird, same asset and size,
    /// on the wash. At rest it's centered on the whole screen, exactly where the launch screen drew it.
    /// With the search panel up it centers in the space above the panel instead, shrinking if that's short.
    private var emptyState: some View {
        // A reader rather than padding: it takes exactly the space offered, so a panel reaching the top
        // of the screen (landscape, many rows) shrinks the mark to nothing instead of growing the view.
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let height = searchPanelTop.map { min(max(0, $0 - frame.minY), frame.height) } ?? frame.height
            Image(.cormorantMark)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 128, maxHeight: 128)
                .padding(8)
                .accessibilityHidden(true)
                .accessibilityIgnoresInvertColors()
                .frame(width: frame.width, height: height)
        }
        // Screen-centered like the launch screen until the panel has a position to sit above; then
        // below the status bar.
        .ignoresSafeArea(.container, edges: searchPanelTop == nil ? .all : .bottom)
        .contentShape(.rect)
        .onTapGesture(perform: dismissSearch)
        // Keeps pace with the panel (which rides the keyboard) so the mark never trails under it.
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3), value: searchPanelTop)
    }

    // MARK: Presentation

    private func presentSearch() {
        store.activeSession?.ui.isBarCollapsed = false
        isSearching = true
        // Set in the same update that inserts the field, so the keyboard comes up with the panel.
        searchFocused = true
    }

    private func dismissSearch() {
        store.cancelComposing()
        searchFocused = false
        isSearching = false
        searchPanelTop = nil
    }

    private func presentActions() {
        dismissSearch()
        // As for the switcher: the dismissing sheet would hand first responder back to the web view
        // and take focus from the panel the host button opens. Leave nothing to restore.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        showActions = true
    }

    private func actionsDidDismiss() {
        // Settings went with the sheet, Manage Spaces' page with it, whatever its own `onDisappear` did.
        store.isManagingSpacesInSettings = false
        store.activeSession?.ui.runPendingAction()
        // The last tab may have closed while the sheet was up.
        searchIfBlank()
    }

    private func presentSwitcher() {
        dismissSearch()
        showActions = false
        // Dismissing, the cover restores the first responder it found here: the web view, once the
        // page has been tapped. That took focus from the panel New Tab had just opened, and losing
        // focus closes the panel, so New Tab did nothing. Leave nothing to restore.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        store.snapshotActiveTab()
        showSwitcher = true
    }

    /// Swiped away, or closed by the store (its Close button, a Space added and switched to, a link
    /// from another app).
    private var manageSpacesPresented: Binding<Bool> {
        Binding(get: { showManageSpaces }, set: { if !$0 { store.dismissManageSpaces() } })
    }

    /// In place of whatever is up: the caret sheet (and Settings stacked on it) and the search panel go
    /// in the same update, which SwiftUI sequences before Manage Spaces comes up. The switcher, a
    /// full-screen cover, goes first and Manage Spaces follows from `switcherDidDismiss`: presented
    /// while the cover was still leaving, the sheet could be dropped.
    private func presentManageSpaces() {
        guard store.showsManageSpaces else { return }
        if showSwitcher {
            showSwitcher = false
            return
        }
        dismissSearch()
        showActions = false
        // As for the caret sheet: nothing for the sheet to hand first responder back to when it goes,
        // so the search panel can take focus as it slides away.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        guard showManageSpaces else {
            showManageSpaces = true
            return
        }
        // Asked again while it should be up: a presentation that didn't take (the switcher still going,
        // say) left the flag true with no sheet, and setting it true again changes nothing. Off, then
        // on next turn, presents it afresh; a sheet already up just goes and comes back.
        showManageSpaces = false
        Task { @MainActor in
            if store.showsManageSpaces { showManageSpaces = true } else { manageSpacesDidClose() }
        }
    }

    /// Not deferred to the sheet's `onDismiss`, a second or more after it has gone: in an empty Space
    /// (a new one) the search panel comes up while the sheet slides away.
    private func manageSpacesDidClose() {
        showManageSpaces = false
        searchIfBlank()
    }

    /// With no page to show, the search field is always up (default-browser requirement).
    private func searchIfBlank() {
        guard store.isLoaded, !alertIsUp, !showSwitcher, !showActions, !showManageSpaces,
              store.moveRequest == nil, store.activeTab?.url == nil else { return }
        presentSearch()
    }

    private func switcherDidDismiss() {
        // Asked for from the switcher (its Spaces button): now that it's gone.
        if store.showsManageSpaces {
            presentManageSpaces()
            return
        }
        if store.isComposingNewTab || store.isSearchingTabs { presentSearch() } else { searchIfBlank() }
    }
}

/// "Incognito" with its sunglasses, white, for the band under the status bar on an Incognito tab.
private struct IncognitoLabel: View {
    let icon: IncognitoIcon
    @ScaledMetric(relativeTo: .caption2) private var glyphWidth: CGFloat = 16

    var body: some View {
        HStack(spacing: 5) {
            IncognitoGlyph(icon: icon)
                .frame(width: glyphWidth)
            Text("Incognito")
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Incognito")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("IncognitoLabel")
    }
}
