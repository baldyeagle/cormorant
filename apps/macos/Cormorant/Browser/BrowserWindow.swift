import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// How long the sidebar takes to slide in or out, the page's edge with it.
private let sidebarSlideDuration = 0.08

/// The Space's color behind everything, the sidebar on it and the page set in from the edges. With
/// the sidebar hidden the page fills the frame and the window's buttons go with the sidebar, so the
/// page never moves up or down; pointing at the left edge slides the sidebar over the page.
struct BrowserWindow: View {
    let store: BrowserStore
    let commands: WindowCommands
    let platform: MacBrowserPlatform
    @State private var peeksSidebar = false
    /// The slide-out sidebar on screen, and its window buttons, which come once it's in place.
    @State private var peekIsOut = false
    @State private var peekHasButtons = false
    /// Whether the docked sidebar is out and the page beside it: the two slide together.
    @State private var isDocked: Bool
    /// How far a two-finger swipe over the sidebar has carried it toward a neighbouring Space.
    @State private var swipe: CGFloat = 0
    /// A swipe let go to switch, sliding the rest of the way: switched to at once if anything else
    /// happens first.
    @State private var pendingSwitch: (to: UUID, from: UUID)?
    /// The docked sidebar is out and done sliding.
    @State private var dockIsSettled: Bool
    /// The last Archive or Delete Space confirmation's title, kept while it closes.
    @State private var removalTitle = ""
    /// Where the command bar was dragged from its place, while it's up.
    @State private var barMove: CGSize = .zero
    @GestureState private var barDrag: CGSize = .zero
    /// The command bar's frame, so a click outside it can put it away.
    @State private var barFrame: CGRect = .zero
    @Environment(\.colorScheme) private var colorScheme

    init(store: BrowserStore, commands: WindowCommands, platform: MacBrowserPlatform) {
        self.store = store
        self.commands = commands
        self.platform = platform
        _isDocked = State(initialValue: commands.showsSidebar)
        _dockIsSettled = State(initialValue: commands.showsSidebar)
    }

    private static let slide = Animation.easeOut(duration: sidebarSlideDuration)

    var body: some View {
        GeometryReader { proxy in
            // None in full screen; the controls row keeps its height.
            let titleBar = max(proxy.safeAreaInsets.top, 28)
            let pageLeading = isDocked ? commands.sidebarWidth : 8
            ZStack(alignment: .topLeading) {
                PageArea(store: store, webView: store.activeSession?.webView, split: splitLayout, leading: pageLeading,
                         platform: platform, swipeTarget: pageSwipeTarget, captureRequest: commands.captureRequest,
                         barIsUp: barMode != nil)
                PageOverlays(store: store)
                    .padding(8)
                    .padding(.leading, pageLeading - 8)
                if let session = store.activeSession, let prompt = session.signIns.shown {
                    SignInSheet(prompt: prompt, favicons: store.favicons) { session.signIns.answer(prompt.id, with: $0) }
                        .id(prompt.id)
                        .padding(8)
                        .padding(.leading, pageLeading - 8)
                        .transition(.opacity)
                }
                // In the margin above the page, so the page never moves for it.
                if let session = store.activeSession, session.isLoading {
                    LoadingIndicator(color: store.state.activeSpace.color.loadingColor(dark: colorScheme == .dark),
                                     progress: session.progress)
                        .id(session.tabID)
                        .position(x: pageLeading + (proxy.size.width - pageLeading - 8) / 2, y: 4)
                        .transition(.opacity)
                }
                Sidebar(store: store, commands: commands, titleBarHeight: titleBar, presentsSpaceEditor: dockIsSettled,
                        swipe: swipe)
                    .frame(width: commands.sidebarWidth)
                    .background(spaceTint)
                    .overlay(alignment: .trailing) { SidebarResizer(commands: commands).allowsHitTesting(isDocked) }
                    // Away, its edge keeps pace with the page's.
                    .offset(x: isDocked ? 0 : 8 - commands.sidebarWidth)
                    .accessibilityHidden(!commands.showsSidebar)
                    .environment(\.sidebarIsOnScreen, commands.showsSidebar)
                if peekIsOut {
                    Sidebar(store: store, commands: commands, titleBarHeight: max(titleBar - 8, 28),
                            presentsSpaceEditor: peekHasButtons && !commands.showsSidebar, swipe: swipe)
                        .frame(width: commands.sidebarWidth)
                        .background(spaceTint, in: .rect(cornerRadius: 12))
                        .clipShape(.rect(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.25), radius: 25, y: 9)
                        .padding(8)
                        .transition(.move(edge: .leading))
                }
                if commands.isFinding, let session = store.activeSession {
                    FindBar(webView: session.webView, commands: commands)
                        .id(session.tabID)
                        .offset(x: proxy.size.width - 8 - 12 - FindBar.width, y: 20)
                        .transition(.opacity)
                }
                if let mode = barMode {
                    let pageWidth = proxy.size.width - pageLeading - 8
                    let centered = mode != .editAddress
                    let width = centered ? min(860, pageWidth - 64) : min(720, proxy.size.width - 16)
                    // ⌘T's and Open Command Bar's over the middle of the page; a click on the host's out of the sidebar, where it is.
                    let place = CGPoint(x: centered ? pageLeading + (pageWidth - width) / 2 : commands.showsSidebar ? 10 : 8,
                                        y: centered ? proxy.size.height * 0.16 : commands.showsSidebar ? titleBar + 6 : 8)
                    let moved = barMove
                    CommandBar(mode: mode, store: store, dismiss: dismissBar)
                        .id(mode)
                        .frame(width: width)
                        // Before the offset: measured after it, the frame leaves the offset out.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { barFrame = $0 }
                        .offset(x: place.x + moved.width + barDrag.width, y: place.y + moved.height + barDrag.height)
                        // By anything but the field, which keeps its own drags for selecting text.
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                            .updating($barDrag) { drag, state, _ in state = drag.translation }
                            .onEnded { drag in
                                let x = min(max(place.x + moved.width + drag.translation.width, 8), proxy.size.width - width - 8)
                                let y = min(max(place.y + moved.height + drag.translation.height, 8), proxy.size.height - 80)
                                barMove = CGSize(width: x - place.x, height: y - place.y)
                            })
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: centered ? .top : .topLeading)))
                }
                let switcher = commands.tabSwitcher
                if switcher.isShown, let list = switcher.list {
                    let pageWidth = proxy.size.width - pageLeading - 8
                    // Centred over the page, as Arc's; over the whole window when the page is too narrow.
                    let overPage = pageWidth >= TabSwitcherPanel.comfortableWidth(for: list.tabIDs.count)
                    let room = overPage ? pageWidth : proxy.size.width - 16
                    TabSwitcherPanel(switcher: switcher, list: list, store: store, width: room)
                        .frame(width: room, height: proxy.size.height)
                        .offset(x: overPage ? pageLeading : 8)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: barMode)
            .animation(.easeOut(duration: 0.1), value: commands.tabSwitcher.isShown)
            .animation(.easeOut(duration: 0.2), value: store.activeSession?.isLoading == true)
            .background(spaceTint)
            .background(WindowChrome(showsButtons: commands.showsSidebar || peekHasButtons) { x in
                // From the pointer, not hover on views that move under it: out near the left edge,
                // away only well clear of it.
                // Not while a Space editor hangs off it.
                guard !commands.showsSidebar, commands.spaceEditor == nil else { return }
                if x <= 16 {
                    peeksSidebar = true
                } else if x > commands.sidebarWidth + 32 {
                    peeksSidebar = false
                }
            } pressTaken: { point in
                // While the Tab Switcher's keys are held a click is its own: ⌃ held, it would be a
                // right-click (a ⌘ binding's, a ⌘-click) on whatever's under it. On a card it shows that
                // tab; anywhere else it puts the switcher away.
                commands.tabSwitcher.takePress(at: point)
            } pointerPressed: { point in
                // Nothing covers the page while the bar is up, so it still scrolls; a click outside the
                // bar puts it away and goes on to what was clicked.
                if barMode != nil, !barFrame.contains(point) { dismissBar() }
            } sidebarReach: {
                // Not under the command bar, which a swipe would otherwise switch away from.
                guard barMode == nil else { return nil }
                return commands.showsSidebar ? commands.sidebarWidth : peekIsOut ? commands.sidebarWidth + 8 : nil
            } swipedSidebar: { swiped in
                followSwipe(swiped)
            })
            .ignoresSafeArea()
        }
        .onChange(of: commands.showsSidebar) { _, shows in
            peeksSidebar = false
            dockIsSettled = false
            if !shows { commands.spaceEditor = nil }
            withAnimation(Self.slide) { isDocked = shows } completion: {
                dockIsSettled = isDocked
            }
        }
        .onChange(of: barMode) { barMove = .zero }
        // Its tabs are this Space's.
        .onChange(of: store.state.activeSpaceID) { commands.tabSwitcher.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow) === (platform.backgroundStage as? NSView)?.window { commands.tabSwitcher.cancel() }
        }
        #if DEBUG
        .onChange(of: peekIsOut) { _, out in DevBridge.sidebarPeeks = out }
        #endif
        .onChange(of: commands.spaceRemoval?.title) { _, title in if let title { removalTitle = title } }
        .onChange(of: store.state.activeTabID) { old, _ in
            commands.isFinding = false
            // A blank pane focus moved off (to another pane or tab) goes, as the bar's Escape would.
            if let old { store.closeIfBlankPane(old) }
            // A blank pane just added (Add Split View) keeps the bar up to say what it shows.
            if store.activeBlankPane == nil { commands.isEditingAddress = false }
        }
        .onChange(of: store.addressFocusRequest) {
            if store.activeBlankPane != nil, !store.isComposingNewTab {
                commands.addressBarMode = .editAddress
                commands.isEditingAddress = true
            }
        }
        .onChange(of: store.isComposingNewTab) { _, composing in
            if composing { commands.isEditingAddress = false }
        }
        .onChange(of: peekShown) { _, shown in
            peekHasButtons = false
            withAnimation(Self.slide) { peekIsOut = shown } completion: {
                peekHasButtons = peekIsOut
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .onChange(of: store.previewedDownload) { _, file in
            guard let file else { return }
            NSWorkspace.shared.open(file)
            store.previewedDownload = nil
        }
        .onChange(of: store.showsDownloads) { _, shows in
            guard shows else { return }
            if let newest = store.downloads.listed.first(where: { $0.status == .finished }) {
                NSWorkspace.shared.activateFileViewerSelecting([newest.fileURL])
            }
            store.showsDownloads = false
        }
        .alert(commands.spaceRemoval?.title ?? removalTitle,
               isPresented: Binding(get: { commands.spaceRemoval != nil }, set: { if !$0 { commands.spaceRemoval = nil } }),
               presenting: commands.spaceRemoval) { removal in
            switch removal.kind {
            case .archive: Button("Archive") { store.archiveSpace(removal.spaceID) }
            case .delete: Button("Delete", role: .destructive) { store.deleteSpace(removal.spaceID) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removal.message)
        }
        .alert("Couldn't read saved tabs.", isPresented: Binding(get: { store.loadFailure != nil }, set: { _ in })) {
            Button("Start Fresh") { store.startFresh() }
        } message: {
            if let name = store.loadFailure?.keptCopyName {
                Text("A copy was kept at \(name).")
            } else {
                Text("No copy could be kept. Starting fresh replaces them.")
            }
        }
    }

    private var barMode: CommandBar.Mode? {
        if store.isComposingNewTab { return .newTab }
        return commands.isEditingAddress ? commands.addressBarMode : nil
    }

    private func dismissBar() {
        store.cancelComposing()
        commands.isEditingAddress = false
        // A pane added for the bar and left blank goes with it, as Arc's does; not one it's loading.
        if let blank = store.activeBlankPane, store.activeSession?.isLoading != true, store.activeSession?.webView.url == nil {
            store.close(blank)
        }
        // Keys go back to the page, so Space and the arrows scroll it; once a new tab's is in place.
        Task {
            guard let webView = store.activeSession?.webView else { return }
            webView.window?.makeFirstResponder(webView)
        }
    }

    private var peekShown: Bool {
        !commands.showsSidebar && peeksSidebar
    }

    /// The active Space's tint, blending toward the neighbour's as a swipe brings it in.
    private var spaceTint: Color {
        let dark = colorScheme == .dark
        let tint = store.state.activeSpace.color.windowTint(dark: dark)
        guard swipe != 0, let neighbour = swipeTarget(towardNext: swipe < 0) else { return tint.color }
        let progress = min(abs(swipe) / commands.sidebarWidth, 1)
        return tint.mixed(with: neighbour.color.windowTint(dark: dark), amount: progress).color
    }

    /// The split on screen, its panes' web views in order; nil when there's none.
    private var splitLayout: SplitLayout? {
        guard let split = store.activeSplit, store.paneSessions.count > 1 else { return nil }
        return SplitLayout(splitID: split.id, axis: split.axis,
                           panes: store.paneSessions.map { SplitLayout.Pane(tabID: $0.tabID, webView: $0.webView) },
                           fractions: store.paneFractions(ofSplit: split.id), focusedID: store.state.activeTabID)
    }

    /// For the back/forward swipe: the tab on the page (`paneID` nil), or a split's pane's. A pane's swipe
    /// back on its first page doesn't close it.
    private func pageSwipeTarget(paneID: UUID?) -> PageSwipe.Target? {
        guard barMode == nil else { return nil }
        let session: TabSession?
        if let paneID {
            session = splitLayout == nil ? nil : store.paneSessions.first { $0.tabID == paneID }
        } else {
            session = splitLayout == nil ? store.activeSession : nil
        }
        guard let session, let chrome = session.chrome as? MacTabChrome else { return nil }
        let tabID = session.tabID
        let closing = paneID != nil ? nil : PageSwipe.Closing(
            landing: { store.backSwipeSnapshot(for: tabID).map { NSImage(cgImage: $0.content, size: .zero) } },
            close: { store.close(tabID) })
        return PageSwipe.Target(webView: session.webView, pictures: chrome.pictures, script: chrome.swipeScript,
                                closing: closing)
    }

    private func swipeTarget(towardNext: Bool) -> Space? {
        let spaces = store.state.shownSpaces
        guard let index = spaces.firstIndex(where: { $0.id == store.state.activeSpaceID }) else { return nil }
        let target = index + (towardNext ? 1 : -1)
        return spaces.indices.contains(target) ? spaces[target] : nil
    }

    /// The sidebar follows the fingers; let go far enough (or quickly enough) and the Space switches,
    /// once its neighbour has slid all the way in. Past the first or last Space it only gives a little.
    private func followSwipe(_ swiped: SidebarSwipe) {
        let width = commands.sidebarWidth
        switch swiped {
        case .moved(let across):
            finishPendingSwitch()
            swipe = swipeTarget(towardNext: across < 0) == nil ? across / 6 : min(max(across, -width), width)
        case .ended(let across, let speed):
            // A flick needs some distance, and a fast move back the other way calls it off.
            let flicked = abs(across) > 40 && abs(speed) > 700 && (speed < 0) == (across < 0)
            let flickedBack = abs(speed) > 700 && (speed < 0) != (across < 0)
            guard let target = swipeTarget(towardNext: across < 0), !flickedBack,
                  abs(across) > width / 3 || flicked else {
                withAnimation(.snappy(duration: 0.2)) { swipe = 0 }
                return
            }
            let end = across < 0 ? -width : width
            pendingSwitch = (target.id, store.state.activeSpaceID)
            guard swipe != end else { return finishPendingSwitch() }
            withAnimation(.easeOut(duration: 0.18)) { swipe = end } completion: { finishPendingSwitch() }
        }
    }

    private func finishPendingSwitch() {
        guard let pending = pendingSwitch else { return }
        pendingSwitch = nil
        var settle = Transaction()
        settle.disablesAnimations = true
        withTransaction(settle) {
            if store.state.activeSpaceID == pending.from { store.switchToSpace(pending.to) }
            swipe = 0
        }
    }
}

/// The window's own buttons, shown only with the sidebar; the window dragged by its background; where
/// the pointer is and is pressed across the window (top-left origin), page included; and two-finger
/// swipes over the sidebar.
private struct WindowChrome: NSViewRepresentable {
    let showsButtons: Bool
    let pointerMoved: (CGFloat) -> Void
    /// A press (either button) taken before anything under it sees it; false lets it through.
    let pressTaken: (CGPoint) -> Bool
    let pointerPressed: (CGPoint) -> Void
    /// Where the sidebar on screen ends, nil with none: two fingers swiped sideways over it switch Space.
    let sidebarReach: () -> CGFloat?
    let swipedSidebar: (SidebarSwipe) -> Void

    func makeNSView(context: Context) -> ChromeView { ChromeView() }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.showsButtons = showsButtons
        view.pointerMoved = pointerMoved
        view.pressTaken = pressTaken
        view.pointerPressed = pointerPressed
        view.sidebarReach = sidebarReach
        view.swipedSidebar = swipedSidebar
    }

    final class ChromeView: NSView {
        var showsButtons = true {
            didSet { apply() }
        }
        var pointerMoved: ((CGFloat) -> Void)?
        var pressTaken: ((CGPoint) -> Bool)?
        var pointerPressed: ((CGPoint) -> Void)?
        var sidebarReach: (() -> CGFloat?)?
        var swipedSidebar: ((SidebarSwipe) -> Void)?
        /// The swipe under way over the sidebar: how far the fingers went across and up or down, which
        /// way it was settled to be, its last moves (for its speed when the fingers lift), and the
        /// sidebar's width.
        private var swipe: (across: CGFloat, upDown: CGFloat, sideways: Bool?, recent: [(CFTimeInterval, CGFloat)], width: CGFloat)?
        /// After a sideways swipe, until the next gesture: its momentum isn't the list's to scroll.
        private var swallowsMomentum = false
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard let window else { return }
            window.isMovableByWindowBackground = true
            window.acceptsMouseMovedEvents = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown,
                                                                  .scrollWheel]) {
                [weak self] event in
                guard let self, event.window === self.window else { return event }
                let location = event.locationInWindow
                let height = self.window?.contentView?.bounds.height ?? 0
                let point = CGPoint(x: location.x, y: height - location.y)
                if event.type == .scrollWheel {
                    return swiped(event) ? nil : event
                } else if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    if pressTaken?(point) == true { return nil }
                    if event.type == .leftMouseDown { pointerPressed?(point) }
                } else {
                    pointerMoved?(location.x)
                }
                return event
            }
            apply()
        }

        /// Follows a trackpad swipe over the sidebar; true once it's settled as sideways, so the
        /// sidebar's list doesn't scroll with it (or drift with its momentum after).
        private func swiped(_ event: NSEvent) -> Bool {
            if event.phase.isEmpty, event.momentumPhase.isEmpty {
                // A mouse wheel: no gesture to follow, and one cut off mid-way is over.
                if swipe?.sideways == true { swipedSidebar?(.ended(0, speed: 0)) }
                swipe = nil
                return false
            }
            if !event.momentumPhase.isEmpty { return swallowsMomentum }
            if event.phase == .began {
                swipe = nil
                swallowsMomentum = false
                if let reach = sidebarReach?(), event.locationInWindow.x <= reach { swipe = (0, 0, nil, [], reach) }
            }
            guard var current = swipe else { return false }
            if event.phase == .ended || event.phase == .cancelled {
                swipe = nil
                guard current.sideways == true else { return false }
                swallowsMomentum = true
                let now = event.timestamp
                let recent = current.recent.filter { now - $0.0 < 0.1 }
                swipedSidebar?(.ended(current.across, speed: recent.map(\.1).reduce(0, +) / 0.1))
                // On to the list too, which saw the gesture begin and should see it end.
                return false
            }
            // With natural scrolling the deltas go the fingers' way; without, the other way.
            let move = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            // No further than a page either way, so coming back answers at once.
            current.across = min(max(current.across + move, -current.width), current.width)
            current.upDown += abs(event.scrollingDeltaY)
            current.recent.append((event.timestamp, move))
            if current.recent.count > 12 { current.recent.removeFirst() }
            if current.sideways == nil, abs(current.across) + current.upDown > 6 {
                current.sideways = abs(current.across) > current.upDown * 2
            }
            swipe = current
            guard current.sideways == true else { return false }
            swipedSidebar?(.moved(current.across))
            return true
        }

        private func apply() {
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window?.standardWindowButton(button)?.isHidden = !showsButtons
            }
        }
    }
}

/// Background tabs' web views: never clicked or read by VoiceOver.
private final class StageView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

fileprivate enum SidebarSwipe {
    /// How far the fingers have gone, right positive.
    case moved(CGFloat)
    /// Lifted, with their speed (points a second) just before.
    case ended(CGFloat, speed: CGFloat)
}

/// The sidebar's trailing edge, dragged to make it wider or narrower.
private struct SidebarResizer: View {
    let commands: WindowCommands
    @State private var startWidth: Double?

    var body: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = startWidth ?? commands.sidebarWidth
                    startWidth = start
                    // Whole points: the pointer moves in fractions of one.
                    commands.sidebarWidth = min(max((start + drag.translation.width).rounded(), 200), 480)
                }
                .onEnded { _ in startWidth = nil })
            .offset(x: 3)
    }
}

/// A short bar of the Space's color breathing while the page loads. A load still going after one
/// breath (a big PDF) shows how much has arrived: at the breath's dimmest the bar becomes the track,
/// at that same dim level, and the part that's arrived carries on breathing.
private struct LoadingIndicator: View {
    let color: Color
    let progress: Double
    @State private var start = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let width: CGFloat = 80
    private static let breath: TimeInterval = 1.2
    private static let dim = 0.35

    var body: some View {
        // Brightness from the clock, not a repeating animation, so each shape's is exact every frame.
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : nil)) { context in
            let elapsed = context.date.timeIntervalSince(start)
            let showsProgress = elapsed >= Self.breath
            let breathing = reduceMotion ? 0.8 : Self.dim + (1 - Self.dim) * (0.5 - 0.5 * cos(2 * .pi * elapsed / Self.breath))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(color)
                    .opacity(showsProgress ? Self.dim : breathing)
                Capsule()
                    .fill(color)
                    .frame(width: showsProgress ? Self.width * max(progress, 0.06) : 0)
                    // Over the track: together they make `breathing`, the track alone where it's at its dimmest.
                    .opacity((breathing - Self.dim) / (1 - Self.dim))
                    .animation(.easeOut(duration: 0.3), value: progress)
            }
            .frame(width: Self.width, height: 3)
            .accessibilityElement()
            .accessibilityLabel("Loading")
            .accessibilityValue(showsProgress ? Text(progress, format: .percent.precision(.fractionLength(0))) : Text(""))
        }
    }
}

/// Toasts, along the bottom of the page.
private struct PageOverlays: View {
    let store: BrowserStore

    var body: some View {
        ZStack {
            if let toast = store.toast {
                ToastView(toast: toast, store: store)
                    .padding(.bottom, 18)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: 10))
        .allowsHitTesting(store.toast != nil)
        .animation(.snappy(duration: 0.2), value: store.toast?.id)
    }
}

/// Back · the Space's badge and the message · the buttons, on dark glass.
private struct ToastView: View {
    let toast: Toast
    let store: BrowserStore
    /// Move…'s menu of Spaces is up: the pointer leaving the toast for it doesn't start its time.
    @State private var menuIsUp = false
    /// The pointer is over the toast: still held once the menu closes over it.
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            if let back = toast.leadingAction { button(back) }
            icon
            Text(toast.message)
                .lineLimit(1)
                .accessibilityLabel(toast.spokenText ?? toast.message)
            ForEach(toast.actions) { button($0) }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(.white)
        .padding(.vertical, 7)
        .padding(.leading, toast.leadingAction == nil ? 14 : 7)
        .padding(.trailing, toast.actions.isEmpty ? 14 : 7)
        .background(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.9), in: .capsule)
        .shadow(color: .black.opacity(0.25), radius: 15, y: 10)
        .onHover { hovering in
            isHovering = hovering
            store.holdToast(hovering || menuIsUp)
        }
    }

    @ViewBuilder private var icon: some View {
        switch toast.icon {
        case .space(let space): SpaceBadge(space: space, side: 20)
        case .symbol(let name): Image(systemName: name)
        case .incognito: Image(systemName: "sunglasses")
        }
    }

    private func button(_ action: Toast.Action) -> some View {
        Button {
            action.perform()
            // Move… asks for the Move sheet, which the Mac shows as a menu of Spaces, here. The toast
            // stays up under it and goes once a Space is chosen (the move's own toast replaces it);
            // dismissing the menu leaves it up, its time started over unless the pointer is on it.
            if let request = store.moveRequest {
                store.moveRequest = nil
                menuIsUp = true
                store.holdToast(true)
                let shown = MoveToSpacePopUp.show(for: request.tabID, store: store)
                menuIsUp = false
                store.holdToast(isHovering)
                if shown { return }
            }
            store.dismissToast(toast.id)
        } label: {
            HStack(spacing: 5) {
                if let space = action.space {
                    Image(systemName: "chevron.left")
                    SpaceBadge(space: space, side: 16)
                } else {
                    Text(action.title)
                }
            }
            .fontWeight(.semibold)
            // Never cut short: "Undo" came out as "…". The message gives way first.
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.white.opacity(0.16), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
    }
}

/// The page, set in from the window's edges, in AppKit: SwiftUI only sets a web view's final frame,
/// and an animated frame would stretch a picture of the page. When its edge slides with the
/// sidebar, it's resized on every display frame, its right edge staying put.
private struct PageArea: NSViewRepresentable {
    let store: BrowserStore
    let webView: WKWebView?
    let split: SplitLayout?
    let leading: CGFloat
    let platform: MacBrowserPlatform
    /// The page's tab (nil) or a pane's, for the back/forward swipe.
    let swipeTarget: (_ paneID: UUID?) -> PageSwipe.Target?
    /// File › Capture…, the last time it was chosen.
    let captureRequest: UUID?
    /// The command bar is up: a capture goes, so its keys (Return, Esc) are the bar's.
    let barIsUp: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> PageAreaView {
        let view = PageAreaView(cover: PageCoverView(rootView: PageCover(store: store)))
        let store = store
        view.splitView.makeBar = { tabID in
            let bar = PaneBarView(rootView: PaneBar(store: store, tabID: tabID))
            bar.sizingOptions = []
            // At the window's top, it would otherwise be pushed down by the title bar's safe area.
            bar.safeAreaRegions = []
            return bar
        }
        view.splitView.onResize = { splitID, fractions in store.setPaneFractions(splitID, fractions) }
        view.onPressPane = { tabID in store.focusPane(tabID) }
        view.store = store
        view.capture.showToast = { store.showToast($0) }
        view.capture.dismissToast = { store.dismissToast($0) }
        view.capture.skip(request: captureRequest)
        platform.backgroundStage = view
        return view
    }

    func updateNSView(_ view: PageAreaView, context: Context) {
        view.swipeTarget = swipeTarget
        view.splitView.ringColor = NSColor(store.state.activeSpace.color.color)
        view.show(webView, split: split)
        view.setLeading(leading, animated: context.transaction.animation != nil)
        if barIsUp { view.capture.cancel() }
        view.capture.handle(request: captureRequest)
    }

    /// Background tabs load on `stage`, at the page's size so they need no relayout once shown, just
    /// past the window's right edge: in the window, so WebKit loads and lays them out, but where no
    /// pointer reaches (a tracking area only counts what's visible) and nothing shows.
    final class PageAreaView: NSView, BackgroundTabStage, PageDropHandler {
        private let page = NSView()
        /// Over the web view, in the page so it slides and rounds with it: the wash and the bird.
        private let cover: PageCoverView
        private let stage = StageView()
        /// The split on screen's panes, in the page's place, when there's one.
        let splitView = SplitPanesView()
        /// A click in a pane that isn't the focused one.
        var onPressPane: (UUID) -> Void = { _ in }
        /// For a tab dragged from the sidebar onto the page, to split with what's there.
        weak var store: BrowserStore?
        /// Where a tab dragged over the page would go (`PageDropZone`), drawn over the page.
        fileprivate let dropZone = PageDropZone()
        /// Takes a sidebar tab dragged over the page, over the web views that would otherwise.
        private let dropReceiver = PageDropReceiver()
        /// Capture: over the page and the panes, so a drag across them stays its own.
        let capture = PageCaptureView()
        private var webView: WKWebView?
        private var leading: CGFloat = 8
        /// Where the page's leading edge is drawn: `leading` itself, or on its way there.
        private var shownLeading: CGFloat = 8
        private var slide: (from: CGFloat, start: CFTimeInterval)?
        private var displayLink: CADisplayLink?
        var swipeTarget: (_ paneID: UUID?) -> PageSwipe.Target? = { _ in nil }
        private lazy var swipe = PageSwipe(host: self, page: page, target: { [unowned self] in swipeTarget(nil) },
                                           restingFrame: { [unowned self] in restingPageFrame },
                                           isOverPage: { [unowned self] in isOverPage($0) })
        /// The swipe the fingers' scroll goes to: the page's, or the pane's it began over.
        private weak var scrollSwipe: PageSwipe?
        private var monitor: Any?
        private var focusObservers: [NSObjectProtocol] = []

        init(cover: PageCoverView) {
            self.cover = cover
            super.init(frame: .zero)
            cover.sizingOptions = []
            cover.autoresizingMask = [.width, .height]
            page.addSubview(cover)
            page.wantsLayer = true
            page.layer?.cornerRadius = 10
            page.layer?.cornerCurve = .continuous
            page.layer?.masksToBounds = true
            page.layer?.borderWidth = 0.5
            addSubview(stage)
            addSubview(page)
            splitView.isHidden = true
            addSubview(splitView)
            addSubview(dropReceiver)
            addSubview(dropZone)
            addSubview(capture)
            capture.pages = { [unowned self] in shownPages }
            capture.focusPane = { [unowned self] windowPoint in
                if !splitView.isHidden, let tabID = splitView.paneID(atWindowPoint: windowPoint) { onPressPane(tabID) }
            }
            capture.splitView = { [unowned self] in splitView.isHidden ? nil : splitView }
            dropReceiver.dropHandler = self
            splitView.swipeTarget = { [unowned self] in swipeTarget($0) }
            updateColors()
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }

        /// The session owns its web view, so the one on screen is swapped in rather than rebuilt. With a
        /// split the panes take the page's place, `newWebView` (the focused one's) among them. The page's tab
        /// becoming a pane makes room for the others; a pane left alone grows back to the whole page.
        func show(_ newWebView: WKWebView?, split: SplitLayout?) {
            capture.layoutKey = split.map { split -> AnyHashable in
                [AnyHashable(split.splitID), AnyHashable(split.axis), AnyHashable(split.panes.map(\.tabID)), AnyHashable(split.fractions)]
            } ?? newWebView.map { AnyHashable(ObjectIdentifier($0)) }
            defer { capture.pagesChanged() }
            if let split {
                // The tab alone on the page, if it's one of the split's panes now.
                let single = splitView.isHidden ? split.panes.first { $0.webView === webView && webView != nil }?.tabID : nil
                // Moving a web view out of its place takes the keys from it: they go to the focused pane.
                let hadKeys = keysAreIn(page)
                // The page's swipe, if one's under way, would show through the gaps between the panes.
                swipe.cancel()
                splitView.cancelCollapse()
                if webView?.superview === page { webView?.removeFromSuperview() }
                webView = newWebView
                page.isHidden = true
                splitView.isHidden = false
                splitView.show(split, from: single)
                if hadKeys, let newWebView, !keysAreIn(newWebView) { window?.makeFirstResponder(newWebView) }
                return
            }
            var hadKeys = false
            if !splitView.isHidden {
                if splitView.isCollapsing {
                    if newWebView === webView { return }
                    splitView.cancelCollapse()
                } else if let newWebView, let tabID = splitView.paneID(showing: newWebView) {
                    // The keys go to the pane that stays now: the one that had them may be going.
                    if keysAreIn(splitView), !keysAreIn(newWebView) { window?.makeFirstResponder(newWebView) }
                    webView = newWebView
                    splitView.collapse(to: tabID) { [weak self] in self?.endSplit() }
                    return
                }
                hadKeys = keysAreIn(splitView)
                splitView.show(nil)
                splitView.isHidden = true
                page.isHidden = false
            }
            guard newWebView !== webView || newWebView?.superview !== page else { return }
            if webView?.superview === page { webView?.removeFromSuperview() }
            webView = newWebView
            if let newWebView {
                newWebView.frame = page.bounds
                page.addSubview(newWebView, positioned: .below, relativeTo: cover)
                if hadKeys { window?.makeFirstResponder(newWebView) }
            }
        }

        /// A split's last pane has grown to the whole page: the page shows it, with the keys if a pane had them.
        private func endSplit() {
            defer { capture.pagesChanged() }
            let hadKeys = keysAreIn(splitView)
            splitView.show(nil)
            splitView.isHidden = true
            page.isHidden = false
            if let webView, webView.superview !== page {
                webView.frame = page.bounds
                page.addSubview(webView, positioned: .below, relativeTo: cover)
                if hadKeys { window?.makeFirstResponder(webView) }
            }
        }

        /// The pages on screen: the tab's, or the split's panes'.
        private var shownPages: [WKWebView] {
            func webViews(in view: NSView) -> [WKWebView] {
                if let webView = view as? WKWebView { return [webView] }
                return view.subviews.flatMap(webViews)
            }
            if !splitView.isHidden { return webViews(in: splitView) }
            guard let webView, webView.superview === page, !page.isHidden else { return [] }
            return [webView]
        }

        /// The window's keys go to something in `view`.
        private func keysAreIn(_ view: NSView) -> Bool {
            (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
        }

        // MARK: A tab dragged onto the page

        /// Where a tab dragged from the sidebar over the page would go: beside the pane under the pointer
        /// (or the page's tab), on the side of it the pointer's on, along the split (across, for the page).
        fileprivate func pageDrop(at windowPoint: NSPoint) -> (tabID: UUID, paneID: UUID, side: SplitSide, zone: NSRect)? {
            guard let store, let tabID = SidebarDropState.started, store.state.tab(tabID) != nil,
                  isOverPage(at: windowPoint) else { return nil }
            let point = convert(windowPoint, from: nil)
            let target: (paneID: UUID, frame: NSRect, axis: SplitAxis)
            if !splitView.isHidden {
                guard !splitView.isCollapsing, let axis = splitView.axis,
                      let pane = splitView.pane(at: splitView.convert(point, from: self)) else { return nil }
                target = (pane.tabID, splitView.convert(pane.frame, to: self), axis)
            } else {
                guard !page.isHidden, page.frame.contains(point), let paneID = store.state.activeTabID else { return nil }
                target = (paneID, page.frame, .sideBySide)
            }
            guard store.canDrop(tabID, beside: target.paneID) else { return nil }
            let frame = target.frame
            let side: SplitSide
            var zone = frame
            if target.axis == .sideBySide {
                side = point.x < frame.midX ? .before : .after
                zone.size.width = frame.width / 2
                if side == .after { zone.origin.x = frame.midX }
            } else {
                side = point.y < frame.midY ? .before : .after
                zone.size.height = frame.height / 2
                if side == .after { zone.origin.y = frame.midY }
            }
            return (tabID, target.paneID, side, zone)
        }

        /// The point is over the page or a pane itself, nothing drawn over it (the sidebar slid out, a bar).
        private func isOverPage(at windowPoint: NSPoint) -> Bool {
            guard let content = window?.contentView else { return false }
            let point = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
            guard let hit = content.hitTest(point) else { return false }
            return hit === dropReceiver || hit.isDescendant(of: page) || hit.isDescendant(of: splitView)
        }

        func pageDragMoved(_ sender: any NSDraggingInfo) -> NSDragOperation {
            guard dragMoved(at: sender.draggingLocation) else { return [] }
            return sender.draggingSourceOperationMask.contains(.move) ? .move : .generic
        }

        /// Shows where the dragged tab would go, with a tick each time that changes; false if nowhere.
        fileprivate func dragMoved(at windowPoint: NSPoint) -> Bool {
            guard let drop = pageDrop(at: windowPoint) else {
                dropZone.show(nil, tint: splitView.ringColor)
                return false
            }
            if dropZone.shown != drop.zone {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            dropZone.show(drop.zone, tint: splitView.ringColor)
            return true
        }

        func pageDragEnded() {
            dropZone.show(nil, tint: splitView.ringColor)
        }

        func pageDragPerformed(_ sender: any NSDraggingInfo) -> Bool {
            defer { dropZone.show(nil, tint: splitView.ringColor) }
            guard let store, let drop = pageDrop(at: sender.draggingLocation) else { return false }
            return store.drop(drop.tabID, beside: drop.paneID, side: drop.side)
        }

        var holdsTabs: Bool { window != nil }

        func add(_ webView: WKWebView) {
            webView.frame = stage.bounds
            stage.addSubview(webView)
        }

        func remove(_ webView: WKWebView) {
            if webView.superview === stage { webView.removeFromSuperview() }
        }

        func setLeading(_ newLeading: CGFloat, animated: Bool) {
            guard newLeading != leading else { return }
            leading = newLeading
            guard animated, window != nil else {
                slide = nil
                shownLeading = newLeading
                needsLayout = true
                return
            }
            slide = (from: shownLeading, start: CACurrentMediaTime())
            if displayLink == nil {
                displayLink = displayLink(target: self, selector: #selector(step))
                displayLink?.add(to: .main, forMode: .common)
            }
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let slide else { return stopSliding() }
            let progress = min((CACurrentMediaTime() - slide.start) / sidebarSlideDuration, 1)
            shownLeading = slide.from + (leading - slide.from) * Self.easeOut(progress)
            placePage()
            if progress >= 1 { stopSliding() }
        }

        private func stopSliding() {
            slide = nil
            displayLink?.invalidate()
            displayLink = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            focusObservers.forEach(NotificationCenter.default.removeObserver)
            focusObservers = []
            guard let window else { return stopSliding() }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, event.window === window else { return event }
                // A press ends any sidebar drag, so the page's drop catcher is out of the way of the
                // hit-tests below, whichever of the press monitors runs first.
                if event.type == .leftMouseDown { SidebarDropState.started = nil }
                // A click in a pane focuses it, and goes on to the page; not a capture's, which would
                // switch the page out from under it.
                if event.type != .scrollWheel, !splitView.isHidden, isOver(splitView, event), !capture.takes(event),
                   let tabID = splitView.paneID(atWindowPoint: event.locationInWindow) {
                    onPressPane(tabID)
                }
                if event.type == .rightMouseDown { return event }
                if event.type == .leftMouseDown {
                    // Picture the page now, in case the click is on a link and it goes.
                    swipe(at: event).picturePage(for: event)
                    return event
                }
                // A new scroll goes to the page or pane it's over, and the rest of it to the same one.
                if event.phase == .began || event.phase.isEmpty && event.momentumPhase.isEmpty {
                    let next = swipe(at: event)
                    if let scrollSwipe, scrollSwipe !== next { scrollSwipe.cancel() }
                    scrollSwipe = next
                }
                if (scrollSwipe ?? swipe).handle(event) { return nil }
                if event.phase == .ended || event.momentumPhase == .ended {
                    (scrollSwipe ?? swipe).picturePage(for: event, after: .milliseconds(300))
                }
                return event
            }
            // A swipe that loses its fingers' events puts the page back.
            focusObservers = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: $0 == NSWindow.didResignKeyNotification ? window : nil,
                                                       queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.swipe.cancel()
                        self?.splitView.cancelSwipes()
                    }
                }
            }
        }

        /// The event is over the page itself, not something drawn over it (the sidebar, a bar, a toast).
        private func isOverPage(_ event: NSEvent) -> Bool {
            guard let webView else { return false }
            return isOver(webView, event)
        }

        /// The event is over `view` itself, not something drawn over it.
        private func isOver(_ view: NSView, _ event: NSEvent) -> Bool {
            PageSwipe.isOver(view, event)
        }

        /// The back/forward swipe for where the event is: a split's pane's, or the page's.
        private func swipe(at event: NSEvent) -> PageSwipe {
            guard !splitView.isHidden else { return swipe }
            return splitView.swipe(atWindowPoint: event.locationInWindow) ?? swipe
        }

        override func layout() {
            super.layout()
            if slide == nil { shownLeading = leading }
            placePage()
        }

        /// On whole pixels: a page a fraction of a pixel off (a sidebar dragged to 294.4 points, or
        /// partway through its slide) has every letter smeared across two, plain to see at 1x.
        private var restingPageFrame: NSRect {
            let frame = NSRect(x: shownLeading, y: 8, width: max(bounds.width - shownLeading - 8, 0),
                               height: max(bounds.height - 16, 0))
            return backingAlignedRect(frame, options: .alignAllEdgesNearest)
        }

        private func placePage() {
            dropZone.frame = bounds
            dropReceiver.frame = restingPageFrame
            capture.frame = restingPageFrame
            if !swipe.isSwiping { page.frame = restingPageFrame }
            splitView.frame = restingPageFrame
            swipe.placeCover()
            // Not while it's a pane's: its pane sizes it.
            if webView?.superview === page { webView?.frame = page.bounds }
            cover.frame = page.bounds
            // The size the page will have once the sidebar's slide is done, not on its way.
            let size = NSSize(width: max(bounds.width - leading - 8, 0), height: page.frame.height)
            if stage.frame.size != size || stage.frame.minX != bounds.width + 64 {
                stage.frame = NSRect(origin: NSPoint(x: bounds.width + 64, y: 8), size: size)
                for staged in stage.subviews { staged.frame = stage.bounds }
            }
        }

        /// SwiftUI's `easeOut`, the sidebar's curve: the cubic Bézier through (0, 0), (0.58, 1).
        private static func easeOut(_ time: Double) -> Double {
            // Solve x(t) = time for t by Newton's method, then return y(t).
            var t = time
            for _ in 0..<8 {
                let x = 3 * (1 - t) * t * t * 0.58 + t * t * t
                let slope = 6 * (1 - t) * t * 0.58 + 3 * t * t * 0.42
                guard abs(x - time) > 1e-5, slope > 1e-6 else { break }
                t = min(max(t - (x - time) / slope, 0), 1)
            }
            return 3 * (1 - t) * t * t + t * t * t
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                page.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                page.layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.14)).cgColor
            }
        }
    }
}

#if DEBUG
extension PageArea.PageAreaView: DevBridgePageArea {
    func probePageDrop(_ tabID: UUID, at windowPoint: NSPoint, perform: Bool) -> Bool {
        SidebarDropState.started = tabID
        guard perform else { return dragMoved(at: windowPoint) }
        dropZone.show(nil, tint: splitView.ringColor)
        guard let store, let drop = pageDrop(at: windowPoint) else { return false }
        return store.drop(drop.tabID, beside: drop.paneID, side: drop.side)
    }

    var shownWebView: WKWebView? { webView }
    var pageView: NSView { splitView.isHidden ? page : splitView.focusedPage ?? page }
    var isSwiping: Bool { swipe.isSwiping || splitView.isSwiping }
}
#endif
