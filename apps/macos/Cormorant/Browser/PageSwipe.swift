import AppKit
import CormorantCore
import WebKit

/// Pictures of a tab's recent pages, by back/forward item, for the back/forward swipe to show the page
/// it's going to. WebKit's own swipe pictures came out blank on macOS 26; `takeSnapshot` doesn't.
final class BackForwardPictures {
    private weak var webView: WKWebView?
    /// Newest last.
    private var pictures: [(item: WeakItem, image: NSImage)] = []
    private var pending: Task<Void, Never>?

    /// Each is the size of the page at the screen's scale, so a tab keeps only a few.
    private static let kept = 6

    private struct WeakItem {
        weak var item: WKBackForwardListItem?
    }

    init(webView: WKWebView) {
        self.webView = webView
    }

    #if DEBUG
    /// Every picture kept, oldest first, for the dev bridge.
    var all: [(item: WKBackForwardListItem?, image: NSImage)] { pictures.map { ($0.item.item, $0.image) } }
    #endif

    func picture(for item: WKBackForwardListItem?) -> NSImage? {
        guard let item else { return nil }
        return pictures.last { $0.item.item === item }?.image
    }

    /// Pictures the page on screen for its back/forward item, after `delay` (for a page to settle);
    /// a later call replaces one still waiting.
    func takePicture(after delay: Duration = .zero) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let webView, webView.window != nil,
                  let item = webView.backForwardList.currentItem,
                  let image = try? await webView.takeSnapshot(configuration: WKSnapshotConfiguration()),
                  webView.backForwardList.currentItem === item else { return }
            pictures.removeAll { $0.item.item == nil || $0.item.item === item }
            pictures.append((WeakItem(item: item), image))
            if pictures.count > Self.kept { pictures.removeFirst(pictures.count - Self.kept) }
        }
    }

    /// Drops one waiting to be taken.
    func cancelPending() {
        pending?.cancel()
    }

    /// For a tab out of sight: only the pages a swipe would go to from where it is.
    func keepNeighboursOnly() {
        pending?.cancel()
        let list = webView?.backForwardList
        pictures.removeAll { entry in
            guard let item = entry.item.item else { return true }
            return item !== list?.backItem && item !== list?.forwardItem
        }
    }
}

/// What the page tells the back/forward swipe: whether it used a sideways scroll itself (a map, a
/// carousel, a wide table), so the swipe leaves it alone, and when a page it went to first drew. Runs in
/// its own script world, out of the page's reach.
final class PageSwipeScript: NSObject, WKScriptMessageHandler {
    private(set) var lastUsed: Date = .distantPast
    private(set) var lastUnused: Date = .distantPast
    private(set) var lastDrew: Date = .distantPast

    static let messageName = "pageSwipe"

    /// A wheel event that's mostly sideways is used if the page cancelled it, or something under the
    /// pointer (or the page) can scroll that way.
    static let script = WKUserScript(source: """
        (() => {
          const report = body => webkit.messageHandlers.\(messageName).postMessage(body);
          const canScroll = (element, deltaX) => {
            const max = element.scrollWidth - element.clientWidth;
            if (max <= 1) return false;
            const position = getComputedStyle(element).direction === 'rtl'
              ? max + element.scrollLeft : element.scrollLeft;
            return deltaX < 0 ? position > 1 : position < max - 1;
          };
          // Capturing, at the window, so it's heard before anything under it: a canvas that pans on a
          // sideways scroll (d3-zoom, React Flow) cancels it and stops it there, and an answer never
          // heard would let the swipe start anyway.
          addEventListener('wheel', event => {
            if (Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return;
            const used = event.composedPath().some(node => node instanceof Element
                && /(auto|scroll)/.test(getComputedStyle(node).overflowX) && canScroll(node, event.deltaX))
              || (document.scrollingElement !== null && canScroll(document.scrollingElement, event.deltaX));
            // After the whole dispatch, so the page's own listeners have had their say.
            setTimeout(() => report(used || event.defaultPrevented ? 'used' : 'unused'));
          }, { passive: true, capture: true });
          if (window !== top) return;
          const drew = () => requestAnimationFrame(() => report('drew'));
          try {
            new PerformanceObserver(list => {
              if (list.getEntries().some(entry => entry.name === 'first-contentful-paint')) drew();
            }).observe({ type: 'paint', buffered: true });
          } catch {}
          addEventListener('pageshow', event => { if (event.persisted) drew(); });
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.body as? String {
        case "used": lastUsed = .now
        case "unused": lastUnused = .now
        case "drew": lastDrew = .now
        default: break
        }
    }
}

/// Lets clicks and scrolls through to the page under it.
private class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The back/forward swipe over the page, or over a split's pane (each has its own). Back slides the page
/// off to the right, over a picture of the page before it; forward slides a picture of the next page in
/// over it. Back on a tab's first page closes the tab, over a picture of the tab that will show (not in a
/// pane). A circle rides beside the moving edge
/// (`SwipeMark`), an arrow (an X where the swipe closes the tab) that fills in as letting go would go. WebKit's own swipe is off (`MacTabChrome`).
final class PageSwipe {
    /// What the swipe needs of the tab on screen.
    struct Target {
        let webView: WKWebView
        let pictures: BackForwardPictures
        let script: PageSwipeScript
        /// Back on the tab's first page closes it; nil where it does nothing (a split's pane).
        let closing: Closing?
    }

    struct Closing {
        /// The picture of the tab closing this one would show.
        let landing: () -> NSImage?
        let close: () -> Void
    }

    private enum Kind {
        case back, forward, close
    }

    private struct Gesture {
        let began = Date.now
        var across: CGFloat = 0
        var upDown: CGFloat = 0
        var sideways: Bool?
        /// Its last moves, for how fast the fingers were going when they lifted.
        var recent: [(time: TimeInterval, move: CGFloat)] = []
    }

    private struct Swipe {
        let kind: Kind
        let target: Target
        let stage: NSView
        let picture: CALayer
        let dim: CALayer
        let edge: CAGradientLayer
        let mark: MarkView
        var armed = false
        /// The click waits for the swipe to drop back a little below the commit point before it can
        /// play again, so wavering at that point doesn't click twice (the iPhone's `hapticReady`).
        var clickReady = true
        /// Let go, and on its way to where it goes.
        var going = false
    }

    /// The circle beside the sliding page (`SwipeMark`): an arrow, or an X on a swipe that closes the
    /// tab. Over the page and the picture both, clipped to where the page sits. Black with a white
    /// symbol; white with a near-black one in Dark Mode, where black is lost on a dark page.
    private final class MarkView: PassThroughView {
        let circle = CALayer()
        let glyph = CALayer()
        private let fillColor: NSColor
        /// Up and down, where the pointer was as the swipe began (`follow(pointer:)`).
        private var centerY: CGFloat

        static let size: CGFloat = 60
        /// Gray 950 (#030712), the app's dark.
        private static let nearBlack = NSColor(srgbRed: 3 / 255, green: 7 / 255, blue: 18 / 255, alpha: 1)

        init(frame: NSRect, symbol: SwipeMark.Symbol, scale: CGFloat, dark: Bool) {
            centerY = frame.height / 2
            fillColor = dark ? .white : .black
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
            circle.bounds = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
            circle.cornerRadius = Self.size / 2
            circle.backgroundColor = .clear
            circle.shadowColor = NSColor.black.cgColor
            circle.shadowOpacity = 0
            circle.shadowRadius = 5
            circle.shadowOffset = CGSize(width: 0, height: -2)
            circle.shadowPath = CGPath(ellipseIn: circle.bounds, transform: nil)
            let name = switch symbol {
            case .backArrow: "arrow.left"
            case .forwardArrow: "arrow.right"
            case .close: "xmark"
            }
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [dark ? Self.nearBlack : .white])))
            glyph.contents = image?.layerContents(forContentsScale: scale)
            glyph.contentsScale = scale
            glyph.contentsGravity = .center
            glyph.frame = circle.bounds
            glyph.opacity = 0
            circle.addSublayer(glyph)
            layer?.addSublayer(circle)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// Puts it at the pointer's height (a point in the window), kept clear of the top and bottom.
        /// Once it's in the window.
        func follow(pointer: NSPoint) {
            let y = convert(pointer, from: nil).y
            centerY = min(max(y, Self.size), max(bounds.height - Self.size, Self.size))
        }

        func show(_ mark: SwipeMark) {
            circle.position = CGPoint(x: mark.centerX, y: centerY)
            // The black and the symbol fade apart, so the symbol isn't dimmed twice.
            circle.backgroundColor = fillColor.withAlphaComponent(mark.fill).cgColor
            circle.shadowOpacity = Float(0.35 * mark.fill)
            glyph.opacity = Float(mark.glyph)
        }
    }

    private unowned let host: NSView
    private unowned let page: NSView
    /// The page's corners, which the picture under it and the circle are clipped to: none in a pane,
    /// which clips them itself.
    private let cornerRadius: CGFloat
    private let target: () -> Target?
    private let restingFrame: () -> NSRect
    private let isOverPage: (NSEvent) -> Bool
    private var gesture: Gesture?
    private var swipe: Swipe?
    private var cover: NSView?
    /// The fingers' momentum after a swipe is the swipe's, not the page's.
    private var swallowsMomentum = false

    /// Fingers this far sideways start it; let go past this share of the width (or flick) and it goes.
    private static let start: CGFloat = 10
    private static let commit: CGFloat = 0.25
    private static let flick: CGFloat = 500
    /// How long to wait for the page to say whether it uses a sideways scroll before starting anyway
    /// (a PDF, where the script doesn't run).
    private static let pageAnswer: TimeInterval = 0.15

    /// The page is where the swipe moved it, not where layout puts it.
    var isSwiping: Bool { swipe != nil }

    /// The picture of where a swipe went is over the page until that page draws: a picture of the
    /// page now could be of the one that was left.
    var isCovering: Bool { cover != nil }

    init(host: NSView, page: NSView, cornerRadius: CGFloat = 10, target: @escaping () -> Target?,
         restingFrame: @escaping () -> NSRect, isOverPage: @escaping (NSEvent) -> Bool) {
        self.host = host
        self.page = page
        self.cornerRadius = cornerRadius
        self.target = target
        self.restingFrame = restingFrame
        self.isOverPage = isOverPage
    }

    /// Follows a trackpad scroll; true when it's the swipe's, so the page doesn't get it too.
    func handle(_ event: NSEvent) -> Bool {
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            // A mouse wheel.
            cancel()
            return false
        }
        guard event.momentumPhase.isEmpty else { return swallowsMomentum }
        if event.phase == .began {
            // The picture of where the last swipe went stays until that page has drawn: it's in the page
            // view, so it scrolls nowhere but slides with the page in a new swipe. Taking it off here
            // showed the page that was left, still on screen while the new one loaded.
            cancel()
            swallowsMomentum = false
            if isOverPage(event), target() != nil { gesture = Gesture() }
            return false
        }
        guard var current = gesture else { return false }
        if let swipe, target()?.webView !== swipe.target.webView {
            cancel()
            return false
        }
        if event.phase == .ended || event.phase == .cancelled {
            gesture = nil
            guard let swipe else { return false }
            let recent = current.recent.filter { event.timestamp - $0.time < 0.1 }
            // A page busy past the wait may only now say it took the scroll: the swipe goes back.
            finish(across: current.across, speed: recent.map(\.move).reduce(0, +) / 0.1,
                   cancelled: event.phase == .cancelled || swipe.target.script.lastUsed >= current.began)
            // The page saw the gesture begin, so it sees it end.
            return false
        }
        // With natural scrolling the deltas go the fingers' way; without, the other way.
        let move = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        current.across += move
        current.upDown += abs(event.scrollingDeltaY)
        current.recent.append((event.timestamp, move))
        if current.recent.count > 12 { current.recent.removeFirst() }
        if current.sideways == nil, abs(current.across) + current.upDown > 6 {
            current.sideways = abs(current.across) > current.upDown * 2
        }
        gesture = current
        guard current.sideways == true, let target = swipe?.target ?? target() else {
            if current.sideways == false { gesture = nil }
            return false
        }
        // The page took it (a map, a carousel): it keeps the rest, and a swipe already started goes back.
        if target.script.lastUsed >= current.began {
            gesture = nil
            if swipe != nil { finish(across: 0, speed: 0, cancelled: true) }
            return false
        }
        if swipe == nil {
            let pageAnswered = target.script.lastUnused >= current.began
                || Date.now.timeIntervalSince(current.began) > Self.pageAnswer
            guard pageAnswered, abs(current.across) > Self.start,
                  begin(back: current.across > 0, on: target, pointer: event.locationInWindow)
            else { return false }
        }
        show(progress: progress(of: current.across))
        return true
    }

    /// Pictures the page for a swipe back to it later, if the event is over it, unless the picture of where
    /// the last swipe went is still up: the page under it may still be the one that was left.
    func picturePage(for event: NSEvent, after delay: Duration = .zero) {
        guard cover == nil, isOverPage(event) else { return }
        target()?.pictures.takePicture(after: delay)
    }

    /// The event is over `view` itself, not something drawn over it (the sidebar, a bar, a toast).
    static func isOver(_ view: NSView, _ event: NSEvent) -> Bool {
        guard let content = view.window?.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        return content.hitTest(point)?.isDescendant(of: view) == true
    }

    /// Puts the page back where it was, at once: the window lost focus, or a new gesture began. A swipe
    /// let go and still sliding off goes there now instead, rather than back.
    func cancel() {
        gesture = nil
        swallowsMomentum = false
        guard let swipe else { return }
        if swipe.going { arrive(swipe) } else { tearDown() }
    }

    /// Keeps the picture over the page as layout resizes it.
    func placeCover() {
        cover?.frame = page.bounds
    }

    private func progress(of across: CGFloat) -> CGFloat {
        guard let swipe else { return 0 }
        let toward = swipe.kind == .forward ? -across : across
        return min(max(toward / max(restingFrame().width, 1), 0), 1)
    }

    /// `pointer`: where the pointer is in the window, for the circle's height.
    private func begin(back: Bool, on target: Target, pointer: NSPoint) -> Bool {
        let webView = target.webView
        let kind: Kind
        let image: NSImage?
        if back, webView.canGoBack {
            kind = .back
            image = target.pictures.picture(for: webView.backForwardList.backItem)
        } else if back, let closing = target.closing {
            (kind, image) = (.close, closing.landing())
        } else if !back, webView.canGoForward {
            kind = .forward
            image = target.pictures.picture(for: webView.backForwardList.forwardItem)
        } else {
            return false
        }
        // For a swipe back to this page later. Not while the last swipe's picture is up: the page under
        // it may still be the one that was left, and would be pictured as this one.
        if cover == nil { target.pictures.takePicture() }

        let frame = restingFrame()
        let stage = PassThroughView(frame: frame)
        stage.wantsLayer = true
        stage.layer?.cornerRadius = cornerRadius
        stage.layer?.cornerCurve = .continuous
        stage.layer?.masksToBounds = true
        let picture = CALayer()
        picture.frame = CGRect(origin: .zero, size: frame.size)
        picture.backgroundColor = NSColor.textBackgroundColor.cgColor
        picture.contents = image
        picture.contentsGravity = .resize
        let dim = CALayer()
        dim.frame = picture.frame
        dim.backgroundColor = NSColor.black.cgColor
        dim.opacity = 0
        let edge = CAGradientLayer()
        edge.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.22).cgColor]
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
        edge.frame = CGRect(x: -18, y: 0, width: 18, height: frame.height)
        if kind == .forward {
            // The next page comes in over this one, which dims under it.
            picture.frame.origin.x = frame.width
            stage.layer?.addSublayer(dim)
            stage.layer?.addSublayer(edge)
            stage.layer?.addSublayer(picture)
            host.addSubview(stage, positioned: .above, relativeTo: page)
        } else {
            stage.layer?.addSublayer(picture)
            stage.layer?.addSublayer(dim)
            stage.layer?.addSublayer(edge)
            host.addSubview(stage, positioned: .below, relativeTo: page)
        }
        let symbol: SwipeMark.Symbol = switch kind {
        case .back: .backArrow
        case .forward: .forwardArrow
        case .close: .close
        }
        let dark = host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let mark = MarkView(frame: frame, symbol: symbol, scale: host.window?.backingScaleFactor ?? 2, dark: dark)
        mark.layer?.cornerRadius = cornerRadius
        host.addSubview(mark, positioned: .above, relativeTo: kind == .forward ? stage : page)
        mark.follow(pointer: pointer)
        swipe = Swipe(kind: kind, target: target, stage: stage, picture: picture, dim: dim, edge: edge, mark: mark)
        return true
    }

    /// Where everything sits `progress` of the way (0 to 1) to where the swipe goes. `leaving`: it's
    /// going there now, and the circle goes as it does.
    @discardableResult
    private func place(_ swipe: Swipe, at progress: CGFloat, leaving: Bool = false) -> SwipeMark {
        let frame = restingFrame()
        let width = frame.width
        let movingEdge: CGFloat
        switch swipe.kind {
        case .back, .close:
            page.frame.origin.x = frame.minX + width * progress
            swipe.picture.frame.origin.x = -0.24 * width * (1 - progress)
            swipe.dim.opacity = Float(0.18 * (1 - progress))
            swipe.edge.frame.origin.x = width * progress - swipe.edge.frame.width
            movingEdge = width * progress
        case .forward:
            swipe.picture.frame.origin.x = width * (1 - progress)
            swipe.dim.opacity = Float(0.18 * progress)
            swipe.edge.frame.origin.x = width * (1 - progress) - swipe.edge.frame.width
            movingEdge = width * (1 - progress)
        }
        var mark = SwipeMark(direction: swipe.kind == .forward ? .forward : .back, closes: swipe.kind == .close,
                             progress: progress, commit: Self.commit, movingEdge: movingEdge,
                             size: MarkView.size)
        if leaving { (mark.fill, mark.glyph) = (0, 0) }
        swipe.mark.show(mark)
        return mark
    }

    private func show(progress: CGFloat) {
        guard var current = swipe else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mark = place(current, at: progress)
        CATransaction.commit()
        if current.kind == .close {
            // The X goes solid and the trackpad clicks when letting go would close the tab; nothing when it
            // no longer would, as on the iPhone.
            let wasArmed = current.armed
            current.armed = mark.isArmed
            if progress < Self.commit - 0.05 { current.clickReady = true }
            if current.armed, !wasArmed, current.clickReady {
                current.clickReady = false
                TrackpadClick.play(.armed)
            }
        }
        swipe = current
    }

    private func finish(across: CGFloat, speed: CGFloat, cancelled: Bool) {
        guard let current = swipe else { return }
        swallowsMomentum = true
        let forward = current.kind == .forward
        let toward = forward ? -speed : speed
        let distance = forward ? -across : across
        let goes = !cancelled && (progress(of: across) >= Self.commit && toward > -Self.flick
            || distance > 40 && toward > Self.flick)
        let duration = goes ? 0.16 : 0.2
        swipe?.going = goes
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            place(current, at: goes ? 1 : 0, leaving: goes)
            CATransaction.commit()
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.swipe?.stage === current.stage else { return }
                if goes { self.arrive(current) } else { self.tearDown() }
            }
        }
    }

    /// Goes there, with the picture of where it went up until the page itself has drawn. The picture is
    /// on top in the page view (which rounds its corners), so a swipe started before then moves it with
    /// the page.
    private func arrive(_ swipe: Swipe) {
        removeCover()
        tearDown()
        let cover = PassThroughView(frame: page.bounds)
        cover.autoresizingMask = [.width, .height]
        cover.wantsLayer = true
        cover.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        cover.layer?.contents = swipe.picture.contents
        cover.layer?.contentsGravity = .resize
        page.addSubview(cover)
        self.cover = cover
        // One about to be taken (the swipe's own fingers lifting) would be of the page being left.
        swipe.target.pictures.cancelPending()
        let webView = swipe.target.webView
        let script = swipe.target.script
        let leaving = webView.backForwardList.currentItem
        let left = Date.now
        switch swipe.kind {
        case .back: webView.goBack()
        case .forward: webView.goForward()
        case .close: swipe.target.closing?.close()
        }
        Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.cover === cover else { return }
                let shown = self.target()?.webView
                let arrived = switch swipe.kind {
                case .back, .forward:
                    // WebKit's back can skip pages a site added on its own, so anywhere else counts.
                    shown !== webView || webView.backForwardList.currentItem !== leaving
                        && (!webView.isLoading || script.lastDrew >= left)
                case .close: shown !== webView && shown?.isLoading != true
                }
                if arrived { break }
            }
            // A frame for it to draw.
            try? await Task.sleep(for: .milliseconds(60))
            guard self?.cover === cover else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                cover.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    if self?.cover === cover { self?.removeCover() }
                }
            }
        }
    }

    private func removeCover() {
        cover?.removeFromSuperview()
        cover = nil
    }

    private func tearDown() {
        swipe?.stage.removeFromSuperview()
        swipe?.mark.removeFromSuperview()
        swipe = nil
        // Mid-slide, the slide's own animation would keep showing the page where it was headed.
        page.layer?.removeAnimation(forKey: "position")
        page.layer?.removeAnimation(forKey: "bounds")
        page.frame = restingFrame()
    }
}
