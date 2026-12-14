import CormorantBrowser
import CormorantCore
import SwiftUI
import UIKit
import WebKit

/// A split's two panes on screen, in the page's place: stacked when the phone is upright, side by side
/// held sideways, whatever the split's own axis says (the Mac's). The focused pane is ringed in the
/// Space's color and is the one the bar, the caret sheet and Find act on; a touch in the other focuses
/// it. Between them is the handle: dragged, it resizes them, settling on a third, a half or two thirds,
/// and pushing one off an edge separates it; tapped, it has the split's actions (`menuItems`).
struct SplitPages: UIViewRepresentable {
    struct Pane {
        let tabID: UUID
        let webView: WKWebView
    }

    /// The two shown, in pane order.
    let panes: [Pane]
    let focusedID: UUID?
    let stacked: Bool
    /// The first pane's share.
    let fraction: CGFloat
    let barHeight: CGFloat
    let ringColor: UIColor
    /// The handle's menu, made as it opens.
    let menuItems: () -> [UIMenuElement]
    let onFocus: (UUID) -> Void
    /// The handle let go: the first pane's share it settled on.
    let onResize: (CGFloat) -> Void
    /// The handle pushed this pane off an edge.
    let onPushOff: (UUID) -> Void

    func makeUIView(context: Context) -> ContainerView { ContainerView() }

    func updateUIView(_ view: ContainerView, context: Context) {
        view.menuItems = menuItems
        view.onFocus = onFocus
        view.onResize = onResize
        view.onPushOff = onPushOff
        view.ringColor = ringColor
        view.update(panes: panes, focusedID: focusedID, stacked: stacked, fraction: fraction, barHeight: barHeight)
    }

    final class ContainerView: UIView {
        var menuItems: () -> [UIMenuElement] = { [] }
        var onFocus: (UUID) -> Void = { _ in }
        var onResize: (CGFloat) -> Void = { _ in }
        var onPushOff: (UUID) -> Void = { _ in }
        var ringColor: UIColor = .tintColor {
            didSet { for host in hosts { host.ringColor = ringColor } }
        }

        private var hosts: [PaneHost] = []
        private let handle = SplitHandle()
        private var stacked = true
        private var fraction: CGFloat = 0.5
        private var barHeight: CGFloat = 0
        /// The first pane's share under the finger, while the handle is dragged.
        private var dragged: CGFloat?
        /// Where a let-go handle settles.
        private static let stops: [CGFloat] = [1 / 3, 1 / 2, 2 / 3]
        /// Dragged past this share of the page from an edge, a pane is pushed off.
        private static let pushOffShare: CGFloat = 0.14
        private lazy var pushHaptic = UIImpactFeedbackGenerator(style: .medium, view: self)

        override init(frame: CGRect) {
            super.init(frame: frame)
            handle.button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.menuItems() ?? [])
            }])
            handle.button.showsMenuAsPrimaryAction = true
            handle.pan.addTarget(self, action: #selector(didPan(_:)))
            handle.step = { [weak self] up in self?.step(up: up) }
            addSubview(handle)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func update(panes: [Pane], focusedID: UUID?, stacked: Bool, fraction: CGFloat, barHeight: CGFloat) {
            while hosts.count < panes.count {
                let host = PaneHost()
                host.ringColor = ringColor
                host.onTouch = { [weak self, weak host] in
                    guard let self, let host, let tabID = host.tabID else { return }
                    self.onFocus(tabID)
                }
                insertSubview(host, belowSubview: handle)
                hosts.append(host)
            }
            while hosts.count > panes.count { hosts.removeLast().tearDown() }
            for (host, pane) in zip(hosts, panes) {
                host.show(pane.webView, tabID: pane.tabID)
                host.isFocusedPane = pane.tabID == focusedID
            }
            handle.stacked = stacked
            let changed = stacked != self.stacked || barHeight != self.barHeight || (dragged == nil && fraction != self.fraction)
            self.stacked = stacked
            self.barHeight = barHeight
            if dragged == nil { self.fraction = fraction }
            if changed { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            place()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        /// The stretch of the page the handle moves along: below the status bar and above the bottom bar
        /// upright, between the safe areas at the sides held sideways.
        private var track: (start: CGFloat, length: CGFloat) {
            if stacked {
                let start = safeAreaInsets.top
                return (start, max(bounds.height - barHeight - safeAreaInsets.bottom - start, 1))
            }
            let start = safeAreaInsets.left
            return (start, max(bounds.width - safeAreaInsets.right - start, 1))
        }

        private func place() {
            guard hosts.count == 2 else {
                hosts.first?.frame = bounds
                hosts.first?.cover(top: safeAreaInsets.top, bottom: barHeight + safeAreaInsets.bottom, bar: barHeight)
                handle.isHidden = true
                return
            }
            handle.isHidden = false
            let share = dragged ?? fraction
            let thickness = SplitHandle.thickness
            let (start, length) = track
            let middle = (start + share * length).rounded()
            if stacked {
                let left = min(safeAreaInsets.left, bounds.width)
                let width = max(bounds.width - left - safeAreaInsets.right, 0)
                hosts[0].frame = CGRect(x: left, y: 0, width: width, height: max(middle - thickness / 2, 0))
                hosts[1].frame = CGRect(x: left, y: middle + thickness / 2, width: width,
                                        height: max(bounds.height - middle - thickness / 2, 0))
                handle.frame = CGRect(x: 0, y: middle - thickness / 2, width: bounds.width, height: thickness)
                hosts[0].cover(top: safeAreaInsets.top, bottom: 0, bar: 0)
                hosts[1].cover(top: 0, bottom: barHeight + safeAreaInsets.bottom, bar: barHeight)
            } else {
                let right = bounds.width - safeAreaInsets.right
                hosts[0].frame = CGRect(x: start, y: 0, width: max(middle - thickness / 2 - start, 0), height: bounds.height)
                hosts[1].frame = CGRect(x: middle + thickness / 2, y: 0, width: max(right - middle - thickness / 2, 0),
                                        height: bounds.height)
                handle.frame = CGRect(x: middle - thickness / 2, y: 0, width: thickness, height: bounds.height)
                for host in hosts {
                    host.cover(top: safeAreaInsets.top, bottom: barHeight + safeAreaInsets.bottom, bar: barHeight)
                }
            }
        }

        // MARK: The handle

        @objc private func didPan(_ pan: UIPanGestureRecognizer) {
            guard hosts.count == 2 else { return }
            let (start, length) = track
            let point = pan.location(in: self)
            let share = min(max(((stacked ? point.y : point.x) - start) / length, 0.02), 0.98)
            switch pan.state {
            case .began:
                pushHaptic.prepare()
                dragged = share
                setNeedsLayout()
            case .changed:
                let wasPushing = Self.pushedOff(dragged ?? fraction) != nil
                dragged = share
                if !wasPushing, Self.pushedOff(share) != nil { pushHaptic.impactOccurred() }
                setNeedsLayout()
            case .ended:
                let velocity = pan.velocity(in: self)
                let projected = share + (stacked ? velocity.y : velocity.x) / length * 0.1
                if let index = Self.pushedOff(share), let tabID = hosts[index].tabID {
                    dragged = nil
                    onPushOff(tabID)
                    return
                }
                let stop = Self.stops.min { abs($0 - projected) < abs($1 - projected) } ?? 0.5
                settle(at: stop)
            default:
                settle(at: fraction)
            }
        }

        /// The pane (0 or 1) a handle at `share` pushes off, if it's that close to an edge.
        private static func pushedOff(_ share: CGFloat) -> Int? {
            if share < pushOffShare { return 0 }
            if share > 1 - pushOffShare { return 1 }
            return nil
        }

        private func settle(at stop: CGFloat) {
            dragged = nil
            fraction = stop
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
                self.place()
            }
            onResize(stop)
        }

        /// VoiceOver's swipe up or down on the handle: the next stop along.
        private func step(up: Bool) {
            let next = up ? Self.stops.first { $0 > fraction + 0.01 } : Self.stops.last { $0 < fraction - 0.01 }
            guard let next else { return }
            settle(at: next)
        }
    }
}

/// One pane: its web view, and the ring over it while it's focused.
private final class PaneHost: UIView, UIGestureRecognizerDelegate {
    private(set) var tabID: UUID?
    private(set) var webView: WKWebView?
    var onTouch: () -> Void = {}
    var isFocusedPane = false {
        didSet { ring.isHidden = !isFocusedPane }
    }
    var ringColor: UIColor = .tintColor {
        didSet { ring.layer.borderColor = ringColor.cgColor }
    }
    private let ring = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        ring.isUserInteractionEnabled = false
        ring.layer.borderWidth = 2
        ring.isHidden = true
        ring.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(ring)
        // A touch anywhere in the pane focuses it, and still goes on to the page.
        let touch = TouchDown(target: self, action: #selector(touched))
        touch.delegate = self
        addGestureRecognizer(touch)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ newWebView: WKWebView, tabID: UUID) {
        self.tabID = tabID
        guard newWebView !== webView || newWebView.superview !== self else { return }
        if webView?.superview === self { webView?.removeFromSuperview() }
        webView = newWebView
        newWebView.transform = .identity
        newWebView.frame = bounds
        newWebView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        newWebView.clipsToBounds = true
        insertSubview(newWebView, belowSubview: ring)
    }

    func tearDown() {
        if webView?.superview === self { webView?.removeFromSuperview() }
        webView = nil
        removeFromSuperview()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.frame = bounds
        if let webView, webView.frame != bounds { webView.frame = bounds }
    }

    /// As `WebViewContainer` covers its page: `top` and `bottom` of it are under the status bar and the
    /// bottom bar (with the home indicator), `bar` of the scroll range is the bar's.
    func cover(top: CGFloat, bottom: CGFloat, bar: CGFloat) {
        guard let webView else { return }
        if webView.frame != bounds { webView.frame = bounds }
        WebViewContainer.cover(webView, with: UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0))
        let scrollView = webView.scrollView
        WebViewContainer.keepSafeAreaScrollInsets(of: scrollView)
        let edge: UIScrollEdgeEffect.Style = top > 0 ? .soft : .automatic
        if scrollView.topEdgeEffect.style != edge { scrollView.topEdgeEffect.style = edge }
        if scrollView.contentInset.bottom != bar {
            scrollView.contentInset.bottom = bar
            scrollView.verticalScrollIndicatorInsets.bottom = bar
        }
    }

    @objc private func touched() { onTouch() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Recognized as a finger comes down, keeping nothing from the page.
    private final class TouchDown: UIGestureRecognizer {
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            state = .recognized
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }
}

/// The bar between the panes, with a grip on it: a menu when tapped, a drag to resize.
private final class SplitHandle: UIView {
    static let thickness: CGFloat = 14
    let button = HandleButton(type: .custom)
    let pan = UIPanGestureRecognizer()
    var step: (_ up: Bool) -> Void {
        get { button.step }
        set { button.step = newValue }
    }
    var stacked = true {
        didSet { if stacked != oldValue { setNeedsLayout() } }
    }
    private let grip = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        grip.backgroundColor = .tertiaryLabel
        grip.isUserInteractionEnabled = false
        grip.layer.cornerRadius = 2.5
        addSubview(button)
        addSubview(grip)
        button.addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Easier to catch than it is thick.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        reach.contains(point)
    }

    private var reach: CGRect { bounds.insetBy(dx: stacked ? 0 : -10, dy: stacked ? -10 : 0) }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = reach
        let size = stacked ? CGSize(width: 40, height: 5) : CGSize(width: 5, height: 40)
        grip.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                            width: size.width, height: size.height)
    }

    /// The handle's menu for VoiceOver too, which swipes up or down on it to resize.
    final class HandleButton: UIButton {
        var step: (_ up: Bool) -> Void = { _ in }

        override init(frame: CGRect) {
            super.init(frame: frame)
            accessibilityLabel = "Split View"
            accessibilityHint = "Swipe up or down to resize."
            accessibilityTraits = [.button, .adjustable]
            accessibilityIdentifier = "SplitHandle"
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func accessibilityIncrement() { step(true) }
        override func accessibilityDecrement() { step(false) }
    }
}

extension BrowserStore {
    /// A split is on screen: the tab in front is in one, and its panes have web views.
    var showsSplit: Bool { activeSplit != nil && paneSessions.count > 1 }
}

/// The split in front on the phone (`SplitPages`): which two of its panes show (the focused one and its
/// neighbour, or another chosen from the handle's menu when a split from the Mac has more), how they
/// share the page, and the handle's menu.
struct SplitScreen: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let barHeight: CGFloat
    /// Shown beside the focused pane in place of its neighbour, of a split with more than two.
    /// The first shown pane's share, for a split with more than two panes (two's is saved).
    @State private var looseFraction: CGFloat = 0.5

    var body: some View {
        let shown = shownPanes
        let stacked = verticalSizeClass != .compact
        SplitPages(
            panes: shown.map { SplitPages.Pane(tabID: $0.tabID, webView: $0.webView) },
            focusedID: store.state.activeTabID,
            stacked: stacked,
            fraction: fraction,
            barHeight: barHeight,
            ringColor: UIColor(store.shownSpace?.color.color ?? .accentColor),
            menuItems: { menuItems(stacked: stacked) },
            onFocus: { store.focusPane($0) },
            onResize: setFraction,
            onPushOff: pushOff
        )
        .onChange(of: store.activeSplit?.id) { store.splitPartnerID = nil }
    }

    /// The two panes on screen, in pane order: the focused one and its partner (the store picks them,
    /// `BrowserStore.splitPartnerID`, so only these are kept live as shown).
    private var shownPanes: [TabSession] { store.paneSessions }

    private var fraction: CGFloat {
        guard let split = store.activeSplit, store.state.tabs(inSplit: split.id).count == 2 else { return looseFraction }
        return store.paneFractions(ofSplit: split.id)?.first.map { CGFloat($0) } ?? 0.5
    }

    private func setFraction(_ share: CGFloat) {
        guard let split = store.activeSplit, store.state.tabs(inSplit: split.id).count == 2 else {
            looseFraction = share
            return
        }
        store.setPaneFractions(split.id, abs(share - 0.5) < 0.001 ? nil : [Double(share), Double(1 - share)])
    }

    /// The pane pushed off goes back to being a tab of its own, and the other takes the page.
    private func pushOff(_ tabID: UUID) {
        let other = shownPanes.first { $0.tabID != tabID }?.tabID
        store.separate(tabID)
        if let other { store.focusPane(other) }
    }

    /// Swap, Even Split, Separate, Show (a split with more panes than show), then closing either.
    private func menuItems(stacked: Bool) -> [UIMenuElement] {
        let shown = shownPanes.map(\.tabID)
        let all = store.activeSplit.map { store.state.tabs(inSplit: $0.id).map(\.id) } ?? []
        guard let split = store.activeSplit, shown.count == 2,
              let first = all.firstIndex(of: shown[0]), let second = all.firstIndex(of: shown[1]) else { return [] }
        var arrange: [UIMenuElement] = []
        if second == first + 1 {
            arrange.append(UIAction(title: "Swap", image: UIImage(systemName: stacked ? "arrow.up.arrow.down" : "arrow.left.arrow.right")) { _ in
                store.movePane(shown[0], by: 1)
            })
        }
        arrange.append(UIAction(title: "Even Split", image: UIImage(systemName: "equal")) { _ in setFraction(0.5) })
        arrange.append(UIAction(title: "Separate", image: UIImage(systemName: "rectangle.portrait.and.arrow.right")) { _ in
            if all.count == 2 { store.unsplit(split.id) } else if let partner = shown.first(where: { $0 != store.state.activeTabID }) {
                store.separate(partner)
            }
        })
        var menu: [UIMenuElement] = [UIMenu(options: .displayInline, children: arrange)]
        let hidden = all.filter { !shown.contains($0) }
        if !hidden.isEmpty {
            menu.append(UIMenu(title: "Show", image: UIImage(systemName: "rectangle.on.rectangle"), children: hidden.map { id in
                UIAction(title: store.state.tab(id)?.displayTitle ?? "Tab") { _ in store.splitPartnerID = id }
            }))
        }
        menu.append(UIMenu(options: .displayInline, children: [
            UIAction(title: stacked ? "Close Top Tab" : "Close Left Tab", image: UIImage(systemName: "xmark"),
                     attributes: .destructive) { _ in store.close(shown[0]) },
            UIAction(title: stacked ? "Close Bottom Tab" : "Close Right Tab", image: UIImage(systemName: "xmark"),
                     attributes: .destructive) { _ in store.close(shown[1]) },
        ]))
        return menu
    }
}
