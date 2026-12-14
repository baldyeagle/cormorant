import CormorantBrowser
import CormorantCore
import SwiftUI
import WebKit

/// Hosts the active tab's `WKWebView`, swapping it in place when the tab changes.
/// The view extends under the bottom bar; `barHeight` tells WebKit how much of it is covered.
/// It also runs to the screen's edges at the sides, where the web view stops at the safe area
/// (landscape, the iPhone Duo's status-bar column): see `ContainerView.hitTest(_:with:)`.
struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView
    let barHeight: CGFloat
    /// Set unless the tab's history is being restored: swiping in from the left edge on its first page
    /// closes it.
    var backSwipeClose: BackSwipeClose?

    /// Arc's back-to-close. Read when a swipe starts, so a swipe finishes with the tab it began on.
    struct BackSwipeClose {
        /// The tab the close lands on, shown under the page as it slides away. Nil shows a blank page.
        let destinationSnapshot: () -> PageSnapshot?
        let close: () -> Void
    }

    /// Whether a swipe in from the left edge closes the tab on `webView` rather than leaving the edge to
    /// WebKit's own back swipe: only on its first page, and only with a `backSwipeClose` (none while its
    /// history is being restored).
    static func swipeClosesTab(_ backSwipeClose: BackSwipeClose?, webView: WKWebView?) -> Bool {
        backSwipeClose != nil && webView?.canGoBack == false
    }

    /// UIKit adds the safe area (status bar, home indicator) and the keyboard to the scroll range of
    /// every page. WebKit turns that off for a page with `viewport-fit=cover`, so its scroll range
    /// started at the top of the screen: only a fresh load sat below the status bar, and scrolling
    /// back up or returning to the app left its header under the status bar, out of reach. Setting
    /// it, even to the value it has, also stops WebKit switching it per page.
    static func keepSafeAreaScrollInsets(of scrollView: UIScrollView) {
        scrollView.contentInsetAdjustmentBehavior = .always
    }

    /// Tells WebKit that `covered` of `webView` is under the browser's own chrome (the status bar where
    /// the page runs under it, the bottom bar and the home indicator), in both the ways it asks:
    /// - `obscuredContentInsets` shrinks the layout viewport to the uncovered area, so `position: fixed`
    ///   elements, `innerHeight` and `dvh` stop at the bar.
    /// - the viewport insets are what `svh` and `lvh` leave out; with none, those are the whole web
    ///   view, and an app-like page sized to `100svh` (a chat with its composer at the bottom) puts its
    ///   last inch under the bar, out of reach. The bar doesn't retract off the page (the collapsed bar
    ///   keeps the expanded one's insets), so smallest and largest are the same: both are the uncovered
    ///   area, as `dvh` is. Plain `vh` stays the whole web view whatever these say: no public API
    ///   reaches it.
    ///
    /// WebKit throws if the viewport insets don't fit in the web view's frame (with insets at the sides
    /// too; a fresh web view's frame is zero), so they wait for a frame they fit in: every caller comes
    /// back here once the web view is sized.
    static func cover(_ webView: WKWebView, with covered: UIEdgeInsets) {
        if webView.obscuredContentInsets != covered { webView.obscuredContentInsets = covered }
        let size = webView.frame.size
        let fits = covered.top + covered.bottom < size.height && covered.left + covered.right < size.width
        if fits, webView.minimumViewportInset != covered || webView.maximumViewportInset != covered {
            webView.setMinimumViewportInset(covered, maximumViewportInset: covered)
        }
    }

    func makeUIView(context: Context) -> ContainerView {
        ContainerView()
    }

    func updateUIView(_ container: ContainerView, context: Context) {
        container.backSwipeClose = backSwipeClose
        container.host(webView)
        container.barHeight = barHeight
    }

    final class ContainerView: UIView, UIGestureRecognizerDelegate {
        var barHeight: CGFloat = 0 {
            didSet { if barHeight != oldValue { updateBarInsets() } }
        }
        var backSwipeClose: BackSwipeClose?
        private var webView: WKWebView?
        private let edgePan = UIScreenEdgePanGestureRecognizer()
        /// The swipe in progress, or a committed one waiting for the destination's web view.
        private var swipe: BackSwipe?
        /// A committed swipe whose snapshot is still fading off the destination.
        private var fading: BackSwipe?
        /// Tapped as the X of a swipe that closes the tab goes solid: letting go now closes it. Heavy: medium
        /// was too faint on a device.
        private lazy var closeHaptic = UIImpactFeedbackGenerator(style: .heavy, view: self)

        override init(frame: CGRect) {
            super.init(frame: frame)
            edgePan.edges = .left
            edgePan.delegate = self
            edgePan.addTarget(self, action: #selector(didEdgePan(_:)))
            addGestureRecognizer(edgePan)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func host(_ newWebView: WKWebView) {
            guard newWebView !== webView else { return }
            let committed = swipe?.isCommitted == true
            if !committed { cancelSwipe() }
            clearFading()
            webView?.removeFromSuperview()
            if let old = webView { BackSwipe.reset(old) }
            newWebView.transform = .identity
            newWebView.frame = pageFrame
            newWebView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // WebKit's back and forward swipes slide the pages past the web view's edges and park them
            // there until the new page is up, which shows where the container runs on beside it.
            newWebView.clipsToBounds = true
            addSubview(newWebView)
            webView = newWebView
            updateBarInsets()
            // The snapshot stays over the destination's web view for a moment, so one that's still
            // painting (or reloading after eviction) doesn't flash blank.
            if committed, let swipe {
                fading = swipe
                // Let go after: it holds the closed tab's web view.
                swipe.fadeOut(over: newWebView, in: self) { [weak self] in
                    if self?.fading === swipe { self?.fading = nil }
                }
            }
            swipe = nil
        }

        /// The snapshot isn't left over another tab, or over a new swipe that would then go unseen.
        private func clearFading() {
            fading?.tearDown()
            fading = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layoutWebView()
            updateBarInsets()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            layoutWebView()
            updateBarInsets()
        }

        /// The web view's place: the container, less the safe area at its sides.
        private var pageFrame: CGRect {
            let left = min(safeAreaInsets.left, bounds.width)
            let right = min(safeAreaInsets.right, bounds.width - left)
            return bounds.inset(by: UIEdgeInsets(top: 0, left: left, bottom: 0, right: right))
        }

        /// By bounds and center, not frame: a back swipe in progress has a transform on the web view.
        private func layoutWebView() {
            guard let webView, webView.superview === self else { return }
            let frame = pageFrame
            if webView.bounds.size != frame.size { webView.bounds.size = frame.size }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if webView.center != center { webView.center = center }
        }

        /// A swipe in from the edge of the screen starts beside the page where the safe area keeps the
        /// web view from the edge (landscape). The swipe to close is this view's and gets it there
        /// anyway; WebKit's back and forward swipes are the web view's, and only get a touch that lands
        /// in it. Safari's web view runs under those areas and takes the touch in its scroll view, so
        /// the page's scroll view gets it here too, which also scrolls the page from there.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            guard hit === self, let webView, webView.superview === self, !pageFrame.contains(point) else { return hit }
            return webView.scrollView
        }

        /// Two kinds of inset, because they do different jobs:
        /// - WebKit's (`cover(_:with:)`) shrink the page's viewport to the uncovered area, so
        ///   `position: fixed` elements and the viewport units but `vh` stop above the bar and below
        ///   the status bar.
        ///   Where the page runs under the status bar (the top safe area), WebKit also carries a fixed
        ///   header's color up behind it, and the soft edge effect keeps the clock legible over content.
        /// - the scroll view's content inset extends the scroll range so the end of the page can
        ///   scroll clear of the bar (UIKit adds the home-indicator safe area on top of it).
        /// The keyboard is left to WebKit.
        private func updateBarInsets() {
            guard let webView else { return }
            let covered = UIEdgeInsets(top: safeAreaInsets.top, left: 0, bottom: barHeight + safeAreaInsets.bottom, right: 0)
            WebViewContainer.cover(webView, with: covered)
            let scrollView = webView.scrollView
            WebViewContainer.keepSafeAreaScrollInsets(of: scrollView)
            let edge: UIScrollEdgeEffect.Style = covered.top > 0 ? .soft : .automatic
            if scrollView.topEdgeEffect.style != edge { scrollView.topEdgeEffect.style = edge }
            if scrollView.contentInset.bottom != barHeight {
                scrollView.contentInset.bottom = barHeight
                scrollView.verticalScrollIndicatorInsets.bottom = barHeight
            }
        }

        // MARK: Back swipe to close

        /// Only from the first page: with history, WebKit's own back swipe takes the edge.
        private var canBackSwipeClose: Bool {
            WebViewContainer.swipeClosesTab(backSwipeClose, webView: webView) && swipe == nil
        }

        /// UIView's own, which is also the delegate method.
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === edgePan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
            if canBackSwipeClose { closeHaptic.prepare() }
            return canBackSwipeClose
        }

        /// A page that scrolls sideways, or a sideways scroller in it (its own scroll view), would
        /// otherwise take a swipe that starts at the edge.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === edgePan, other is UIPanGestureRecognizer, let webView,
                  let scrollView = other.view as? UIScrollView, scrollView.isDescendant(of: webView)
            else { return false }
            return canBackSwipeClose
        }

        @objc private func didEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
            switch pan.state {
            case .began:
                guard let webView, let backSwipeClose else { return }
                clearFading()
                swipe = BackSwipe(webView: webView, in: self, snapshot: backSwipeClose.destinationSnapshot(),
                                  close: backSwipeClose.close)
                swipe?.track(pan.translation(in: self).x, fingerY: pan.location(in: self).y)
            case .changed:
                // As the X goes solid: letting go now closes the tab. Only this swipe gets it; WebKit's own
                // back swipe gets none.
                closeHaptic.prepare()
                if swipe?.track(pan.translation(in: self).x, fingerY: pan.location(in: self).y) == true {
                    closeHaptic.impactOccurred()
                }
            case .ended, .cancelled, .failed:
                guard let swipe, !swipe.isCommitted else { return }
                let velocity = pan.velocity(in: self).x
                let progress = pan.translation(in: self).x / max(pageFrame.width, 1)
                // A flick counts, but not a twitch at the edge.
                let flicked = velocity > 700 && progress > 0.1
                // Not if the page added history mid-swipe (`pushState`): the tab can go back now.
                let commits = pan.state == .ended && (progress >= BackSwipe.commit && velocity > -200 || flicked)
                    && webView?.canGoBack == false
                if commits {
                    // The swipe is passed along: a tab switch mid-animation clears `self.swipe`, and the
                    // tab must still close.
                    swipe.commit { [weak self] in self?.swipeDidCommit(swipe) }
                } else {
                    swipe.cancel { [weak self] in
                        if self?.swipe === swipe { self?.swipe = nil }
                    }
                }
            default:
                break
            }
        }

        /// The page is off screen: close the tab. SwiftUI then hands `host(_:)` the destination's web
        /// view. If it doesn't (nothing left open removes this view instead), put things back.
        private func swipeDidCommit(_ swipe: BackSwipe) {
            swipe.close()
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.swipe === swipe else { return }
                if let webView = self.webView { BackSwipe.reset(webView) }
                swipe.tearDown()
                self.swipe = nil
            }
        }

        private func cancelSwipe() {
            guard let swipe else { return }
            if let webView { BackSwipe.reset(webView) }
            swipe.tearDown()
            self.swipe = nil
            // Ends a drag still under the finger; the recognizer is usable again straight away.
            edgePan.isEnabled = false
            edgePan.isEnabled = true
        }
    }
}

/// One back-swipe-to-close, after Arc: the page lifts into a slightly smaller rounded card that
/// follows the finger, over the destination tab's snapshot, with a circle beside it above the thumb
/// (`SwipeMark`): an X from the start that goes solid once letting go closes the tab. With Reduce
/// Motion the page stays put and fades instead, and the circle fades in and out near the left edge.
@MainActor
private final class BackSwipe {
    let close: () -> Void
    private(set) var isCommitted = false
    private let webView: WKWebView
    private let mark = SwipeMarkView(size: BackSwipe.markSize)
    /// Over the page, where the page rests, clipped to it: the circle's. Over, not in the underlay, so
    /// it shows through no page (Reduce Motion fades the page in place).
    private let markArea = UIView()
    /// Where the circle is up and down, in `markArea`: above the finger.
    private var markY: CGFloat = 0
    private var armed = false
    /// The haptic waits for the swipe to drop back a little under the commit point before it taps
    /// again, so a finger resting there doesn't drum.
    private var hapticReady = true
    /// From the page's leading edge to the container's far one, which is further than the page is
    /// wide where the page stops short of the screen's edge (landscape).
    private let exitDistance: CGFloat
    private let underlay = UIView()
    private let shadow = UIView()
    private let reduceMotion = UIAccessibility.isReduceMotionEnabled

    /// Distance over which the page shrinks to its card size; it then only slides.
    private static let liftDistance: CGFloat = 80
    private static let cardScale: CGFloat = 0.94
    private static let cardCornerRadius: CGFloat = 36
    private static let markSize: CGFloat = 54
    /// From the finger to the circle's center, up and down: clear of a thumb.
    private static let thumbClearance: CGFloat = 50
    /// Letting go past this share of the page's width closes the tab (a flick does sooner).
    static let commit: CGFloat = 0.35

    init(webView: WKWebView, in container: UIView, snapshot: PageSnapshot?, close: @escaping () -> Void) {
        self.webView = webView
        self.close = close
        exitDistance = container.bounds.maxX - webView.frame.minX
        underlay.frame = webView.frame
        underlay.clipsToBounds = true
        underlay.backgroundColor = .systemBackground
        // The page below the status bar and, where it runs under it, the band behind it, as the snapshot
        // split them (without one, the background shows there).
        let band = min(webView.obscuredContentInsets.top, webView.bounds.height)
        for (image, frame) in [(snapshot?.statusBand, CGRect(x: 0, y: 0, width: webView.bounds.width, height: band)),
                               (snapshot?.content, CGRect(x: 0, y: band, width: webView.bounds.width,
                                                          height: webView.bounds.height - band))] {
            guard let image, let snapshot, frame.height > 0 else { continue }
            let view = UIImageView(image: UIImage(cgImage: image, scale: snapshot.scale, orientation: .up))
            view.frame = frame
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            underlay.addSubview(view)
        }
        container.insertSubview(underlay, belowSubview: webView)
        markArea.frame = webView.frame
        markArea.clipsToBounds = true
        markArea.isUserInteractionEnabled = false
        markArea.addSubview(mark)
        container.insertSubview(markArea, aboveSubview: webView)
        markY = markArea.bounds.midY
        guard !reduceMotion else { return }
        shadow.frame = webView.frame
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.3
        shadow.layer.shadowRadius = 16
        shadow.layer.shadowPath = UIBezierPath(roundedRect: shadow.bounds,
                                               cornerRadius: Self.cardCornerRadius).cgPath
        shadow.alpha = 0
        container.insertSubview(shadow, belowSubview: webView)
        webView.layer.cornerCurve = .continuous
        webView.layer.masksToBounds = true
    }

    /// Follows the finger (`fingerY` in the container). True when the haptic should tap: the X has just
    /// gone solid.
    @discardableResult
    func track(_ translation: CGFloat, fingerY: CGFloat) -> Bool {
        let distance = max(0, translation)
        // Above the thumb, which would cover it beside the card's edge; below it where there's no room
        // above. Clear of the status bar at the top and the bottom bar.
        let insets = webView.obscuredContentInsets
        markY = SwipeMark.y(finger: fingerY - markArea.frame.minY, clearance: Self.thumbClearance, top: insets.top,
                            bottom: markArea.bounds.height - insets.bottom, size: Self.markSize)
        if reduceMotion {
            webView.alpha = 1 - min(1, distance / max(webView.bounds.width, 1))
        } else {
            apply(offset: distance, lift: min(1, distance / Self.liftDistance))
        }
        let wasArmed = armed
        armed = showMark(distance: distance).isArmed
        if distance / max(markArea.bounds.width, 1) < Self.commit - 0.05 { hapticReady = true }
        guard armed, !wasArmed, hapticReady else { return false }
        hapticReady = false
        return true
    }

    func commit(then completion: @escaping () -> Void) {
        isCommitted = true
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            if self.reduceMotion {
                self.webView.alpha = 0
            } else {
                self.apply(offset: self.exitDistance + Self.cardCornerRadius, lift: 1)
            }
            self.showMark(distance: self.exitDistance + Self.cardCornerRadius, leaving: true)
        } completion: { _ in completion() }
    }

    func cancel(then completion: @escaping () -> Void) {
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState]) {
            if self.reduceMotion {
                self.webView.alpha = 1
            } else {
                self.apply(offset: 0, lift: 0)
            }
            self.showMark(distance: 0)
        } completion: { _ in
            Self.reset(self.webView)
            self.tearDown()
            completion()
        }
    }

    /// Fades the snapshot off the destination's web view, which `host(_:)` has just put on top, once
    /// that has a page up: a web view rebuilt after eviction starts blank and loads (capped, in case
    /// it never settles).
    func fadeOut(over destination: WKWebView, in container: UIView, then completion: @escaping () -> Void) {
        shadow.removeFromSuperview()
        markArea.removeFromSuperview()
        container.bringSubviewToFront(underlay)
        Task {
            var waited = 0
            while destination.url == nil || destination.isLoading, waited < 30 {
                try? await Task.sleep(for: .milliseconds(50))
                waited += 1
            }
            UIView.animate(withDuration: 0.15, delay: 0.05) {
                self.underlay.alpha = 0
            } completion: { _ in
                self.underlay.removeFromSuperview()
                completion()
            }
        }
    }

    func tearDown() {
        underlay.removeFromSuperview()
        shadow.removeFromSuperview()
        markArea.removeFromSuperview()
    }

    /// Puts a web view back as `WebViewContainer` hosts it.
    static func reset(_ webView: WKWebView) {
        webView.transform = .identity
        webView.alpha = 1
        webView.layer.cornerRadius = 0
        webView.layer.cornerCurve = .circular
    }

    /// The circle for the card `distance` along. `leaving`: the tab is closing, and it goes too.
    @discardableResult
    private func showMark(distance: CGFloat, leaving: Bool = false) -> SwipeMark {
        let width = max(markArea.bounds.width, 1)
        // The card's left edge: it slides by `distance` and shrinks about its center.
        let scale = 1 - (1 - Self.cardScale) * min(1, distance / Self.liftDistance)
        // With Reduce Motion no edge moves: the circle stays put, 16 in from the left.
        let edge = reduceMotion ? SwipeMark.edge(holdingBackMarkAt: 16, size: Self.markSize)
            : SwipeMark.edge(ofCardMoved: distance, width: width, scale: scale)
        var shown = SwipeMark(direction: .back, closes: true, progress: distance / width, commit: Self.commit,
                              movingEdge: edge, size: Self.markSize)
        if leaving { (shown.fill, shown.glyph) = (0, 0) }
        mark.show(shown, y: markY)
        return shown
    }

    private func apply(offset: CGFloat, lift: CGFloat) {
        let scale = 1 - (1 - Self.cardScale) * lift
        let transform = CGAffineTransform(translationX: offset, y: 0).scaledBy(x: scale, y: scale)
        webView.transform = transform
        webView.layer.cornerRadius = Self.cardCornerRadius * lift
        shadow.transform = transform
        shadow.alpha = lift
    }
}

/// The circle a swipe that closes the tab shows beside the page (`SwipeMark`): black, with a white X;
/// white with a near-black one in Dark Mode, where black is lost on a dark page.
@MainActor
private final class SwipeMarkView: UIView {
    /// Its fill as an alpha, which fades its shadow with it (a layer's own shadow opacity doesn't
    /// animate in a `UIView.animate`).
    private let disc = UIView()
    private let glyph = UIImageView(image: UIImage(systemName: "xmark"))

    init(size: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        isUserInteractionEnabled = false
        disc.frame = bounds
        disc.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .white : .black }
        disc.layer.cornerRadius = size / 2
        disc.layer.shadowColor = UIColor.black.cgColor
        disc.layer.shadowRadius = 5
        disc.layer.shadowOffset = CGSize(width: 0, height: 2)
        disc.layer.shadowOpacity = 0.35
        disc.layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        disc.alpha = 0
        addSubview(disc)
        glyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        // Gray 950 (#030712), the app's dark.
        glyph.tintColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 3 / 255, green: 7 / 255, blue: 18 / 255, alpha: 1) : .white }
        glyph.contentMode = .center
        glyph.frame = bounds
        glyph.alpha = 0
        addSubview(glyph)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ mark: SwipeMark, y: CGFloat) {
        center = CGPoint(x: mark.centerX, y: y)
        disc.alpha = mark.fill
        glyph.alpha = mark.glyph
    }
}
