import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI
import WebKit

/// The split on screen, for `PageArea`: its panes' web views in order, the focused one's tab, and this
/// device's pane sizes (nil: even).
struct SplitLayout {
    struct Pane {
        let tabID: UUID
        let webView: WKWebView
    }

    let splitID: UUID
    let axis: SplitAxis
    let panes: [Pane]
    let fractions: [Double]?
    let focusedID: UUID?
}

/// A split's panes laid out in the page's place, each set in on its own with a small toolbar
/// (`PaneBar`), the focused one ringed in the Space's color, with a divider between each two that drags
/// to resize them and double-clicked makes them even.
final class SplitPanesView: NSView {
    /// The toolbar for a pane's tab.
    var makeBar: (UUID) -> NSView = { _ in NSView() }
    var onResize: (_ splitID: UUID, _ fractions: [Double]?) -> Void = { _, _ in }
    /// What the back/forward swipe over a pane needs of its tab; nil when it can't swipe now.
    var swipeTarget: (UUID) -> PageSwipe.Target? = { _ in nil }
    var ringColor: NSColor = .controlAccentColor {
        didSet { for pane in paneViews.values { pane.ringColor = ringColor } }
    }

    private var current: SplitLayout?
    private var paneViews: [UUID: PaneView] = [:]
    private var dividers: [DividerView] = []
    /// Each pane's share of the length along the split, as drawn.
    private var shares: [CGFloat] = []
    /// The divider being dragged, and the shares as the drag began.
    private var dragging: (index: Int, start: [CGFloat])?

    static let gap: CGFloat = 8
    /// The least a pane is dragged down to, along the split.
    private static let minimumLength: CGFloat = 180

    override var isFlipped: Bool { true }

    /// Out of the window, panes in motion go straight where they were going: the display link would
    /// stop, and keep this view.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endMotion(finishing: true) }
    }

    /// Shows the split's panes, its web views moved into them; nil takes them all down. A pane coming or
    /// going, the panes reordered or the axis changed, they move there (`Motion`); `single` names the tab
    /// that was on the page alone just before, which then makes room for the others from the whole page.
    func show(_ new: SplitLayout?, from single: UUID? = nil) {
        guard let new else {
            endMotion(finishing: false)
            for pane in paneViews.values {
                pane.detach()
                pane.removeFromSuperview()
            }
            paneViews = [:]
            dividers.forEach { $0.removeFromSuperview() }
            dividers = []
            current = nil
            dragging = nil
            return
        }
        let previous = current
        // Before a pane goes: it may have the keys, which then go to the focused one.
        let hadKeys = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        if let previous, previous.splitID != new.splitID { endMotion(finishing: false) }
        let ids = new.panes.map(\.tabID)
        let drawn = paneViews.mapValues(\.frame)
        let changed = previous.map { $0.splitID == new.splitID && ($0.panes.map(\.tabID) != ids || $0.axis != new.axis) } ?? false
        let entering = previous == nil && single.map(ids.contains) == true
        let animates = canAnimate && (changed || entering)
        var leaving = motion?.leaving ?? []
        let previousIDs = previous?.panes.map(\.tabID) ?? []
        for (id, pane) in paneViews where !ids.contains(id) {
            paneViews[id] = nil
            if animates {
                let atStart = previousIDs.firstIndex(of: id) == 0
                leaving.append((view: pane, from: pane.frame,
                                to: Self.collapsed(pane.frame, atStart: atStart, axis: previous?.axis ?? new.axis)))
            } else {
                pane.detach()
                pane.removeFromSuperview()
            }
        }
        for pane in new.panes {
            let view = paneViews[pane.tabID] ?? {
                let view = PaneView(bar: makeBar(pane.tabID), tabID: pane.tabID,
                                    swipeTarget: { [weak self] in self?.swipeTarget($0) })
                addSubview(view)
                paneViews[pane.tabID] = view
                return view
            }()
            view.show(pane.webView)
            view.ringColor = ringColor
            view.isFocused = pane.tabID == new.focusedID
        }
        while dividers.count < max(new.panes.count - 1, 0) {
            let divider = DividerView()
            divider.owner = self
            addSubview(divider)
            dividers.append(divider)
        }
        while dividers.count > max(new.panes.count - 1, 0) { dividers.removeLast().removeFromSuperview() }
        for (index, divider) in dividers.enumerated() {
            divider.index = index
            divider.axis = new.axis
        }
        let focusMoved = current?.focusedID != new.focusedID
        if dragging == nil || current?.splitID != new.splitID || new.panes.count != shares.count {
            dragging = nil
            shares = Self.shares(new.fractions, count: new.panes.count)
        }
        current = new
        if animates {
            let from = entering ? [single!: bounds] : drawn.filter { ids.contains($0.key) }
            begin(Motion(from: from, leaving: leaving, start: CACurrentMediaTime()))
        }
        needsLayout = true
        if focusMoved, hadKeys { moveKeyFocus() }
    }

    /// The split's other panes go and `tabID`'s grows to the whole page, then `done` (which shows it
    /// alone, on the page). At once with Reduce Motion, or when it has no pane.
    func collapse(to tabID: UUID, done: @escaping () -> Void) {
        guard canAnimate, let layout = current, let kept = paneViews[tabID],
              let pane = layout.panes.first(where: { $0.tabID == tabID }) else { return done() }
        var leaving = motion?.leaving ?? []
        for (index, id) in layout.panes.map(\.tabID).enumerated() where id != tabID {
            guard let view = paneViews[id] else { continue }
            paneViews[id] = nil
            leaving.append((view: view, from: view.frame, to: Self.collapsed(view.frame, atStart: index == 0, axis: layout.axis)))
        }
        dividers.forEach { $0.removeFromSuperview() }
        dividers = []
        dragging = nil
        shares = [1]
        kept.isFocused = true
        current = SplitLayout(splitID: layout.splitID, axis: layout.axis, panes: [pane], fractions: nil, focusedID: tabID)
        begin(Motion(from: [tabID: kept.frame], leaving: leaving, start: CACurrentMediaTime(), done: done))
    }

    /// On its way to the page alone (`collapse(to:done:)`).
    var isCollapsing: Bool { motion?.done != nil }

    /// Stops a collapse where it is, without its `done`: a split's coming back.
    func cancelCollapse() {
        motion?.done = nil
    }

    /// The back/forward swipe of the pane at the point (the window's coordinates), if any.
    func swipe(atWindowPoint point: NSPoint) -> PageSwipe? {
        let local = convert(point, from: nil)
        return paneViews.values.first { $0.frame.contains(local) }?.swipe
    }

    /// Puts every pane's page back where it was (`PageSwipe.cancel()`).
    func cancelSwipes() {
        for pane in paneViews.values { pane.swipe.cancel() }
    }

    #if DEBUG
    /// The focused pane's page, which its swipe moves, for the dev bridge.
    var focusedPage: NSView? { current?.focusedID.flatMap { paneViews[$0]?.page } }
    var isSwiping: Bool { paneViews.values.contains { $0.swipe.isSwiping } }
    #endif

    /// The tab whose pane shows the web view, if one does.
    func paneID(showing webView: WKWebView) -> UUID? {
        current?.panes.first { $0.webView === webView }?.tabID
    }

    /// The tab whose pane is at the point (this view's coordinates), and the pane's frame.
    func pane(at point: NSPoint) -> (tabID: UUID, frame: NSRect)? {
        paneViews.first { $0.value.frame.contains(point) }.map { ($0.key, $0.value.frame) }
    }

    /// How the split on screen is laid out.
    var axis: SplitAxis? { current?.axis }

    /// Not while the window's away, or with Reduce Motion.
    private var canAnimate: Bool {
        window != nil && !bounds.isEmpty && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The tab whose pane is at the point (the window's coordinates), if any.
    func paneID(atWindowPoint point: NSPoint) -> UUID? {
        let local = convert(point, from: nil)
        return paneViews.first { $0.value.frame.contains(local) }?.key
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        guard let layout = current, !layout.panes.isEmpty else { return }
        let count = layout.panes.count
        let across = layout.axis == .sideBySide
        let total = across ? bounds.width : bounds.height
        let length = max(total - Self.gap * CGFloat(count - 1), 0)
        let progress = motion.map { Self.ease(min((CACurrentMediaTime() - $0.start) / Self.motionDuration, 1)) } ?? 1
        var offset: CGFloat = 0
        for (index, pane) in layout.panes.enumerated() {
            let size = index == count - 1 ? max(total - offset, 0) : (length * shares[index]).rounded()
            let target = across ? NSRect(x: offset, y: 0, width: size, height: bounds.height)
                : NSRect(x: 0, y: offset, width: bounds.width, height: size)
            var frame = target
            var alpha: CGFloat = 1
            if let motion {
                // A pane already drawn moves from there; a new one grows in from its side.
                if let from = motion.from[pane.tabID] {
                    frame = Self.mix(from, target, progress)
                    if let view = paneViews[pane.tabID], let start = motion.alphas[ObjectIdentifier(view)] {
                        alpha = start + (1 - start) * progress
                    }
                } else {
                    frame = Self.mix(Self.collapsed(target, atStart: index == 0 && count > 1, axis: layout.axis), target, progress)
                    alpha = progress
                }
            }
            paneViews[pane.tabID]?.frame = backingAlignedRect(frame, options: .alignAllEdgesNearest)
            paneViews[pane.tabID]?.alphaValue = alpha
            offset += size
            if index < count - 1 {
                dividers[index].frame = across ? NSRect(x: offset, y: 0, width: Self.gap, height: bounds.height)
                    : NSRect(x: 0, y: offset, width: bounds.width, height: Self.gap)
                // Its grip waits for the panes to settle.
                dividers[index].isHidden = motion != nil
                offset += Self.gap
            }
        }
        for leaving in motion?.leaving ?? [] {
            leaving.view.frame = backingAlignedRect(Self.mix(leaving.from, leaving.to, progress), options: .alignAllEdgesNearest)
            leaving.view.alphaValue = (motion?.alphas[ObjectIdentifier(leaving.view)] ?? 1) * (1 - progress)
        }
    }

    // MARK: Motion

    /// Panes on their way to where `current` puts them: from where each was drawn as it began (one with
    /// none grows in from its side), and panes that went shrinking away; then `done`. Driven a display
    /// frame at a time, as the sidebar's slide is: a web view's frame animated by Core Animation would
    /// stretch a picture of its page.
    private struct Motion {
        var from: [UUID: NSRect]
        var leaving: [(view: PaneView, from: NSRect, to: NSRect)]
        var start: CFTimeInterval
        var done: (() -> Void)?
        /// How faded each pane was as it began (one still growing in, or going), to go on from there.
        var alphas: [ObjectIdentifier: CGFloat] = [:]
    }

    private var motion: Motion?
    private var displayLink: CADisplayLink?
    #if DEBUG
    /// `-slowSplitMotion` makes it ten times as long, to look at it partway.
    private static let motionDuration: CFTimeInterval = ProcessInfo.processInfo.arguments.contains("-slowSplitMotion") ? 2.8 : 0.28
    #else
    private static let motionDuration: CFTimeInterval = 0.28
    #endif

    private func begin(_ new: Motion) {
        // Panes already on their way go on from where they are.
        var new = new
        new.leaving = new.leaving.map { (view: $0.view, from: $0.view.frame, to: $0.to) }
        for view in new.leaving.map(\.view) + Array(paneViews.values) {
            new.alphas[ObjectIdentifier(view)] = view.alphaValue
        }
        motion = new
        if displayLink == nil {
            displayLink = displayLink(target: self, selector: #selector(step))
            displayLink?.add(to: .main, forMode: .common)
        }
        place()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let motion else { return endMotion(finishing: false) }
        if CACurrentMediaTime() - motion.start >= Self.motionDuration { return endMotion(finishing: true) }
        place()
    }

    /// Puts the panes where they go and lets the ones that went go; then, `finishing`, the motion's `done`.
    private func endMotion(finishing: Bool) {
        displayLink?.invalidate()
        displayLink = nil
        guard let ended = motion else { return }
        motion = nil
        for leaving in ended.leaving {
            leaving.view.detach()
            leaving.view.removeFromSuperview()
        }
        for pane in paneViews.values { pane.alphaValue = 1 }
        place()
        if finishing { ended.done?() }
    }

    /// The frame shrunk to nothing along the split, at its start (left, top) or its end.
    private static func collapsed(_ frame: NSRect, atStart: Bool, axis: SplitAxis) -> NSRect {
        axis == .sideBySide
            ? NSRect(x: atStart ? frame.minX : frame.maxX, y: frame.minY, width: 0, height: frame.height)
            : NSRect(x: frame.minX, y: atStart ? frame.minY : frame.maxY, width: frame.width, height: 0)
    }

    private static func mix(_ from: NSRect, _ to: NSRect, _ progress: CGFloat) -> NSRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        return NSRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY),
                      width: mix(from.width, to.width), height: mix(from.height, to.height))
    }

    /// Quick to start, settling softly: ease-out cubic.
    private static func ease(_ time: Double) -> CGFloat { CGFloat(1 - pow(1 - time, 3)) }

    /// Keys go to the focused pane, when they were in another one (focused from the sidebar, or closed,
    /// and maybe out of the window already).
    private func moveKeyFocus() {
        guard let window, let focusedID = current?.focusedID, let focused = paneViews[focusedID]?.webView,
              (window.firstResponder as? NSView)?.isDescendant(of: focused) != true else { return }
        window.makeFirstResponder(focused)
    }

    private static func shares(_ fractions: [Double]?, count: Int) -> [CGFloat] {
        guard count > 0 else { return [] }
        guard let fractions, fractions.count == count else { return Array(repeating: 1 / CGFloat(count), count: count) }
        return fractions.map { CGFloat($0) }
    }

    // MARK: Dividers

    fileprivate func dividerBegan(_ index: Int) {
        dragging = (index, shares)
    }

    fileprivate func dividerMoved(_ index: Int, by distance: CGFloat) {
        guard let start = dragging?.start, let layout = current, index + 1 < start.count else { return }
        let total = layout.axis == .sideBySide ? bounds.width : bounds.height
        let length = max(total - Self.gap * CGFloat(start.count - 1), 1)
        let pair = start[index] + start[index + 1]
        let least = min(Self.minimumLength / length, pair / 2)
        let first = min(max(start[index] + distance / length, least), pair - least)
        shares[index] = first
        shares[index + 1] = pair - first
        needsLayout = true
    }

    fileprivate func dividerEnded() {
        guard dragging != nil, let layout = current else { return }
        dragging = nil
        onResize(layout.splitID, shares.map(Double.init))
    }

    fileprivate func dividerReset() {
        guard let layout = current else { return }
        let drawn = paneViews.mapValues(\.frame)
        dragging = nil
        shares = Self.shares(nil, count: layout.panes.count)
        // The panes ease to even.
        if canAnimate { begin(Motion(from: drawn, leaving: motion?.leaving ?? [], start: CACurrentMediaTime(), done: motion?.done)) }
        needsLayout = true
        onResize(layout.splitID, nil)
    }
}

/// One pane: its toolbar over its page, set in with rounded corners as the page is. Its page swipes
/// back and forward on its own (`PageSwipe`).
private final class PaneView: NSView {
    let bar: NSView
    /// Holds the web view; the back/forward swipe slides it.
    let page = NSView()
    private(set) var webView: WKWebView?
    private(set) lazy var swipe = PageSwipe(
        host: self, page: page, cornerRadius: 0,
        target: { [unowned self] in
            // Only for the web view this pane shows: one it's let go of may be on the page or in another pane.
            swipeTarget(tabID).flatMap { $0.webView === webView && webView?.superview === page ? $0 : nil }
        },
        restingFrame: { [unowned self] in pageFrame },
        isOverPage: { [unowned self] event in webView.map { PageSwipe.isOver($0, event) } ?? false })
    var isFocused = false {
        didSet { if isFocused != oldValue { updateColors() } }
    }
    var ringColor: NSColor = .controlAccentColor {
        didSet { if ringColor != oldValue { updateColors() } }
    }
    private let tabID: UUID
    private let swipeTarget: (UUID) -> PageSwipe.Target?

    static let barHeight: CGFloat = 30

    init(bar: NSView, tabID: UUID, swipeTarget: @escaping (UUID) -> PageSwipe.Target?) {
        self.bar = bar
        self.tabID = tabID
        self.swipeTarget = swipeTarget
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        page.wantsLayer = true
        addSubview(page)
        addSubview(bar)
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ newWebView: WKWebView) {
        guard newWebView !== webView || newWebView.superview !== page else { return }
        if webView !== newWebView { swipe.cancel() }
        if webView?.superview === page { webView?.removeFromSuperview() }
        webView = newWebView
        newWebView.frame = page.bounds
        // Under the picture of where a swipe went, if one's up.
        page.addSubview(newWebView, positioned: .below, relativeTo: nil)
    }

    /// Lets go of the web view, which another pane or the page may show next.
    func detach() {
        swipe.cancel()
        if webView?.superview === page { webView?.removeFromSuperview() }
        webView = nil
    }

    private var pageFrame: NSRect {
        NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(bounds.height - Self.barHeight, 0))
    }

    override func layout() {
        super.layout()
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.barHeight)
        if !swipe.isSwiping { page.frame = pageFrame }
        swipe.placeCover()
        // A pane on its way out no longer sizes a web view another pane or the page has taken.
        if webView?.superview === page { webView?.frame = page.bounds }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// A ring in the Space's color round the focused pane, over its page; a hairline round the others.
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            page.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.borderWidth = isFocused ? 2 : 0.5
            layer?.borderColor = isFocused ? ringColor.cgColor
                : (dark ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.14)).cgColor
        }
    }
}

/// The gap between two panes, with a grip in it: dragged, it moves the edge between them.
private final class DividerView: NSView {
    weak var owner: SplitPanesView?
    var index = 0
    var axis: SplitAxis = .sideBySide {
        didSet {
            guard axis != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            needsLayout = true
        }
    }
    private let grip = CALayer()
    private var start: NSPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        grip.cornerRadius = 1
        layer?.addSublayer(grip)
        updateColors()
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Split View divider")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    /// The window moves by its background; not by this.
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .sideBySide ? .resizeLeftRight : .resizeUpDown)
    }

    override func layout() {
        super.layout()
        let size = axis == .sideBySide ? NSSize(width: 2, height: 28) : NSSize(width: 28, height: 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grip.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                            width: size.width, height: size.height)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            start = nil
            owner?.dividerReset()
            return
        }
        start = event.locationInWindow
        owner?.dividerBegan(index)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = event.locationInWindow
        // The window's points go up; the panes stack down.
        owner?.dividerMoved(index, by: axis == .sideBySide ? point.x - start.x : start.y - point.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        owner?.dividerEnded()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            grip.backgroundColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        }
    }
}

/// A pane's toolbar: back, forward, reload, its site, the split menu and close.
struct PaneBar: View {
    let store: BrowserStore
    let tabID: UUID

    var body: some View {
        let session = store.paneSessions.first { $0.tabID == tabID }
        let tab = store.state.tab(tabID)
        let isFocused = store.state.activeTabID == tabID
        HStack(spacing: 0) {
            button("Back", symbol: "chevron.left", enabled: session?.canGoBack == true) { session?.goBack() }
            button("Forward", symbol: "chevron.right", enabled: session?.canGoForward == true) { session?.goForward() }
            button("Reload", symbol: "arrow.clockwise", enabled: tab?.url != nil) { session?.reload() }
            Spacer(minLength: 0)
            Menu {
                SplitMenu(store: store, tabID: tabID)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.accessoryBar)
            .fixedSize()
            .help("Split View")
            .accessibilityLabel("Split View")
            button("Close Tab", symbol: "xmark", enabled: true) { store.close(tabID) }
        }
        .overlay {
            Text(Self.host(of: tab))
                .lineLimit(1)
                .truncationMode(.middle)
                .fontWeight(isFocused ? .medium : .regular)
                .foregroundStyle(isFocused ? .primary : .secondary)
                .padding(.horizontal, 84)
                .allowsHitTesting(false)
        }
        .font(.system(size: 12))
        .foregroundStyle(isFocused ? .primary : .secondary)
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) {
            Rectangle().fill(.primary.opacity(0.08)).frame(height: 0.5)
        }
    }

    private func button(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.accessoryBar)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 24, height: 22)
            .disabled(!enabled)
            .help(title)
    }

    /// The site, without `www.`; a blank pane's "New Tab".
    static func host(of tab: CormorantCore.Tab?) -> String {
        guard let url = tab?.url else { return "New Tab" }
        if url.isFileURL { return url.lastPathComponent }
        return url.host()?.replacing(/^www\./, with: "") ?? url.absoluteString
    }
}

/// Hosts a pane's toolbar.
final class PaneBarView: NSHostingView<PaneBar> {
    /// The window moves by its background; not by a pane's toolbar.
    override var mouseDownCanMoveWindow: Bool { false }
}
