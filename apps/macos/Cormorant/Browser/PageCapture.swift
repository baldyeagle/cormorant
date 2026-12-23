import AppKit
import CormorantBrowser
import CormorantCore
import ImageIO
import OSLog
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Capture, as Arc's: hold ⌘⇧ and drag over the page (or choose File › Capture…, then drag) to pick a
/// region of it. Let go and the region is pictured (`takeSnapshot`, the page's own pixels, nothing drawn
/// over it), copied, and kept at its spot over the dimmed page, with Save…, Share… and Retake beside
/// it; it can be dragged out too. Esc, Return, a click anywhere else or another tab puts it away.
///
/// Over the page area, above the page or the split's panes. Out of the way (no hit) unless ⌘⇧ is held
/// over a page, or a capture is under way. Holding ⌘⇧ only turns the pointer into a crosshair, so a
/// shortcut typed with them (⇧⌘T) shows nothing, and a ⌘⇧ press that doesn't move is passed on to the
/// page as the click it was (⇧⌘-click opens a link in a new tab). macOS's own screenshot keys (⇧⌘3, 4,
/// 5) are keys, not a held ⌘⇧, so they're untouched.
///
/// In a split the drag can go anywhere over the panes and across them: one picture of what's there, the
/// panes' bars and the gap between them as on screen (Arc's was cut off at the divider). Capturing never
/// moves focus from one pane to another, and a split that changes under a capture (a pane closed or
/// resized) puts it away rather than leave a picture that no longer matches.
final class PageCaptureView: NSView {
    /// The pages on screen: the tab's, or a split's panes'.
    var pages: () -> [WKWebView] = { [] }
    var showToast: (Toast) -> Void = { _ in }
    /// Takes a toast down, if it's still up.
    var dismissToast: (UUID) -> Void = { _ in }
    /// A ⌘⇧ press that turned out to be a click (at this point in the window) focuses its pane, as any
    /// click in a pane does. A capture's press doesn't.
    var focusPane: (NSPoint) -> Void = { _ in }
    /// The split's panes, their bars and the gap between them, for a picture across them: nil without a split.
    var splitView: () -> NSView? = { nil }
    /// What's laid out on the page: the tab, or the split's panes in order, its axis and their shares. A
    /// change (a pane closing, even while it slides away) means the capture no longer matches the screen.
    var layoutKey: AnyHashable?
    /// "Capture Copied", while it may still be up: Retake takes it away, or it would sit over the hint.
    private var copiedToast: UUID?

    private let model = PageCaptureModel()
    private lazy var overlay = NSHostingView(rootView: PageCaptureOverlay(model: model, actions: actions))
    /// What the press under way is: where it began, what the drag is kept inside, and the press itself
    /// (passed on to the page if it turns out to be a click). Nil between presses.
    private var press: (start: CGPoint, bounds: CGRect, down: NSEvent, armed: Bool)?
    /// Where the pages were as the press began: if any goes or moves (another tab, a pane closed or
    /// resized), the capture under way or kept no longer matches the screen.
    private var pagesAtPress: [PlacedPage] = []
    private var layoutAtPress: AnyHashable?
    /// Set while a click is passed on to the page, so it isn't taken again.
    private var passingOn = false
    /// The crosshair is up for a held ⌘⇧.
    private var showsCrosshair = false
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var lastSize: CGSize = .zero
    /// The last File › Capture… acted on.
    private var handledRequest: UUID?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        overlay.sizingOptions = []
        overlay.safeAreaRegions = []
        overlay.autoresizingMask = [.width, .height]
        overlay.frame = bounds
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    // A press here is a capture's, never a drag of the window by its background.
    override var mouseDownCanMoveWindow: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    // MARK: Starting and stopping

    /// A request made before this view was, not to be acted on.
    func skip(request: UUID?) { handledRequest = request }

    /// File › Capture…: the page dims and waits for a drag. Once per request.
    func handle(request: UUID?) {
        guard let request, request != handledRequest else { return }
        handledRequest = request
        guard window != nil, pages().contains(where: { $0.url != nil }) else { return }
        reset()
        if let copiedToast { dismissToast(copiedToast) }
        model.phase = .waiting
        NSCursor.crosshair.set()
    }

    private struct PlacedPage: Equatable {
        let id: ObjectIdentifier
        let frame: CGRect
    }

    /// The pages on show and where they are in this view.
    private var placedPages: [PlacedPage] {
        pages().filter { !$0.isHiddenOrHasHiddenAncestor }.map { PlacedPage(id: ObjectIdentifier($0), frame: convert($0.bounds, from: $0)) }
    }

    /// Puts away whatever is under way or kept: nothing is saved.
    func cancel() {
        guard model.phase != .idle || press != nil else { return }
        reset()
        NSCursor.arrow.set()
    }

    private func reset() {
        press = nil
        pagesAtPress = []
        layoutAtPress = nil
        if case .captured = model.phase { Picture.removeFiles() }
        model.phase = .idle
    }

    /// The tab or the split on screen changed: a capture of a page no longer shown goes.
    func pagesChanged() {
        switch model.phase {
        case .idle: break
        // Onto a blank tab, there's nothing to capture.
        case .waiting: if !pages().contains(where: { $0.url != nil }) { cancel() }
        case .selecting, .taking, .captured:
            if !matchesPress { cancel() }
        }
    }

    /// The pages are where they were when the press began.
    private var matchesPress: Bool { placedPages == pagesAtPress && layoutKey == layoutAtPress }

    override func layout() {
        super.layout()
        // Resized (the window, or the sidebar coming or going, which moves the page's leading edge), the
        // page lays out again and the picture no longer matches it.
        if bounds.size != lastSize {
            if lastSize != .zero { cancel() }
            lastSize = bounds.size
        }
    }

    // MARK: Where presses go

    /// ⌘⇧ and nothing else held, as of the event being handled.
    private static var commandShiftHeld: Bool {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        return flags.intersection([.command, .shift, .option, .control]) == [.command, .shift]
    }

    /// What a drag from `point` (in this view) is kept inside: in a split, all of it, panes, bars and
    /// gaps; else the page under it. Nil where there's nothing to capture (no page loaded).
    private func area(at point: CGPoint) -> CGRect? {
        PageCaptureLayout.dragArea(at: point, pages: shownPages.map(\.page), isSplit: splitView() != nil, bounds: bounds)
    }

    /// The pages on show, with where they are in this view.
    private var shownPages: [(view: WKWebView, page: PageCaptureLayout.Page)] {
        pages().filter { !$0.isHiddenOrHasHiddenAncestor }.map {
            ($0, PageCaptureLayout.Page(frame: convert($0.bounds, from: $0), isLoaded: $0.url != nil))
        }
    }

    /// Takes presses (and the pointer) while ⌘⇧ is held over a page, or a capture is under way.
    private func isArmed(at point: CGPoint) -> Bool {
        !passingOn && window?.isKeyWindow == true && Self.commandShiftHeld && area(at: point) != nil
    }

    /// Held ⌘⇧ claims only a press and the pointer: a scroll, a right-click or a pinch with them goes to
    /// the page as before.
    private static let armedEvents: Set<NSEvent.EventType> = [.leftMouseDown, .mouseMoved, .flagsChanged]

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !passingOn, frame.contains(point) else { return nil }
        switch model.phase {
        case .idle:
            guard let type = NSApp.currentEvent?.type, Self.armedEvents.contains(type) else { return nil }
            return isArmed(at: convert(point, from: superview)) ? self : nil
        // The panel's buttons and the picture are SwiftUI's; a click on the dim around them puts it away.
        case .captured: return super.hitTest(point)
        case .waiting, .selecting, .taking: return self
        }
    }

    /// The press goes to this view, not to what's under it: for the page area's own handling (a press in
    /// a pane focuses it), which would switch the page out from under a capture.
    func takes(_ event: NSEvent) -> Bool { takes(at: event.locationInWindow) }

    private func takes(at windowPoint: NSPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        let point = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        return content.hitTest(point)?.isDescendant(of: self) == true
    }

    // MARK: The drag

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch model.phase {
        case .idle, .waiting:
            // From the menu, a click off the page calls it off.
            guard let area = area(at: point) else { return cancel() }
            press = (point, area, event, model.phase == .idle)
            pagesAtPress = placedPages
            layoutAtPress = layoutKey
            NSCursor.crosshair.set()
        case .selecting, .taking, .captured:
            return
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = convert(event.locationInWindow, from: nil)
        if case .selecting = model.phase {} else {
            guard PageCaptureLayout.isDrag(from: press.start, to: point) else { return }
        }
        model.phase = .selecting(PageCaptureLayout.selection(from: press.start, to: point, within: press.bounds))
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        self.press = nil
        guard case .selecting(let selection) = model.phase else {
            pagesAtPress = []
            if press.armed {
                focusPane(press.down.locationInWindow)
                passOn(press.down, event)
            } else {
                // From the menu, a click that doesn't drag calls it off.
                cancel()
            }
            return
        }
        guard PageCaptureLayout.isWorthKeeping(selection) else { return cancel() }
        take(selection)
    }

    /// A ⌘⇧ press that didn't drag goes on to the page as the click it was.
    private func passOn(_ down: NSEvent, _ up: NSEvent) {
        guard let window else { return }
        passingOn = true
        window.sendEvent(down)
        window.sendEvent(up)
        passingOn = false
    }

    // MARK: The picture

    /// The page's own pixels when the selection is inside one page; across a split's panes, the split
    /// as drawn with each pane's page in its place.
    private func take(_ selection: CGRect) {
        model.phase = .taking(selection)
        let shown = shownPages
        let within = PageCaptureLayout.page(containing: selection, among: shown.map(\.page)).map { shown[$0].view }
        let name = PageCaptureLayout.fileName(at: .now)
        Task { [weak self] in
            guard let self else { return }
            let image: NSImage? = if let within {
                await snapshot(of: within, in: selection)
            } else {
                await picture(across: shown.map(\.view), in: selection)
            }
            let picture = await image.asyncMap { await Picture.make($0, name: name) } ?? nil
            // Called off, or the pages moved, while it was taken.
            guard case .taking(let shown) = model.phase, shown == selection, matchesPress else { return }
            guard let picture else {
                Logger.app.error("Capture: the page couldn't be pictured")
                cancel()
                return
            }
            NSCursor.arrow.set()
            picture.copy()
            model.phase = .captured(selection, picture)
            let toast = Toast(icon: .symbol("viewfinder"), message: "Capture Copied", actions: [])
            copiedToast = toast.id
            showToast(toast)
        }
    }

    /// Part of `page`: `rect` in this view's coordinates.
    private func snapshot(of page: WKWebView, in rect: CGRect) async -> NSImage? {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = page.convert(rect, from: self)
        configuration.afterScreenUpdates = false
        return try? await page.takeSnapshot(configuration: configuration)
    }

    /// `selection` of the split as drawn, at the screen's scale. WebKit draws pages in another process,
    /// so the split's own layers draw them blank: each page's snapshot is put in its place for the
    /// drawing, and taken out before the screen next draws. Drawn from the window's layers, so what's over
    /// the split shows as it does on screen; the capture's own dim and hint are hidden for it.
    private func picture(across pages: [WKWebView], in selection: CGRect) async -> NSImage? {
        var parts: [(page: WKWebView, image: CGImage)] = []
        for page in pages {
            let frame = convert(page.bounds, from: page)
            guard frame.intersects(selection), let image = await snapshot(of: page, in: frame),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            parts.append((page, cgImage))
        }
        guard let window, let root = (window.contentView?.superview ?? window.contentView)?.layer, let ownLayer = layer
        else { return nil }
        // In the window's coordinates, which are the root layer's: y up.
        let area = convert(selection, to: nil)
        let scale = window.backingScaleFactor
        // The screen's colors, as a page's own snapshot keeps them.
        let space = window.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: Int((area.width * scale).rounded()), height: Int((area.height * scale).rounded()),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -area.minX, y: -area.minY)
        context.setFillColor(window.backgroundColor.cgColor)
        context.fill(area)
        // One transaction, never committed in between: `render` draws the layers as set, and the screen
        // never sees the pages pasted or the dim gone.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var pasted: [CALayer] = []
        for part in parts {
            guard let host = part.page.superview?.layer, let pageLayer = part.page.layer else { continue }
            let layer = CALayer()
            layer.frame = part.page.frame
            layer.contents = part.image
            layer.contentsGravity = .resize
            // Just above the web view: under whatever is over it (a swipe's picture of where it went).
            host.insertSublayer(layer, above: pageLayer)
            pasted.append(layer)
        }
        ownLayer.isHidden = true
        root.render(in: context)
        pasted.forEach { $0.removeFromSuperlayer() }
        ownLayer.isHidden = false
        CATransaction.commit()
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: selection.size)
    }

    private var actions: PageCaptureOverlay.Actions {
        PageCaptureOverlay.Actions(
            save: { [weak self] picture in self?.save(picture) },
            retake: { [weak self] in
                guard let self else { return }
                reset()
                if let copiedToast { dismissToast(copiedToast) }
                model.phase = .waiting
                NSCursor.crosshair.set()
            },
            dismiss: { [weak self] in self?.cancel() })
    }

    /// Save…: a sheet starting where downloads go, then a toast that shows the file.
    private func save(_ picture: Picture) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = picture.name
        panel.allowedContentTypes = [.png]
        panel.directoryURL = DownloadLocation.folder()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try picture.png.write(to: url, options: .atomic)
            } catch {
                Logger.app.error("Capture: couldn't save: \(error.localizedDescription, privacy: .public)")
                self?.showToast(Toast(icon: .symbol("exclamationmark.triangle"), message: "Couldn't Save the Capture", actions: []))
                return
            }
            self?.cancel()
            self?.showToast(Toast(icon: .symbol("viewfinder"), message: "Capture Saved", actions: [
                Toast.Action("Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
            ]))
        }
    }

    // MARK: Keys, the pointer, and clicks elsewhere

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved, .keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self, event.window === window else { return event }
            return handle(event) ? nil : event
        }
        // Losing the keys mid-drag loses the drag's end: called off. Not a kept capture: Save…'s sheet
        // and Share's menu take the keys from the window too.
        observers = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: $0 == NSWindow.didResignKeyNotification ? window : nil,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if case .captured = self.model.phase { return }
                    if self.model.phase != .idle || self.press != nil { self.cancel() }
                    self.showsCrosshair = false
                }
            }
        }
    }

    /// True to take the event.
    private func handle(_ event: NSEvent) -> Bool {
        guard let window else { return false }
        switch event.type {
        case .flagsChanged:
            updateCrosshair()
            return false
        case .mouseMoved:
            // Taken from the page under it, which would put its own pointer back and light up what's
            // under it.
            let over = takes(event)
            if case .captured(let selection, _) = model.phase {
                // The panel has its own pointer and lights its rows.
                guard over, !model.panelFrame(beside: selection, in: bounds).contains(convert(event.locationInWindow, from: nil))
                else { return false }
                NSCursor.arrow.set()
                return true
            }
            if over {
                if model.phase == .idle { showsCrosshair = true }
                NSCursor.crosshair.set()
                return true
            }
            if showsCrosshair {
                showsCrosshair = false
                NSCursor.arrow.set()
            }
            return false
        case .keyDown:
            // A field (the command bar's, the find bar's) keeps its keys.
            guard model.phase != .idle else { return false }
            if event.keyCode != 53, window.firstResponder is NSText { return false }
            // Esc is the capture's even in the find field, as its hint says.
            if event.keyCode == 53 {
                cancel()
                return true
            }
            switch event.keyCode {
            case 36, 76: // Return, Enter
                if case .captured = model.phase { cancel() }
                return true
            case 8 where event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command:
                // ⌘C, out of habit, copies the capture again, not the page's selection under the dim.
                guard case .captured(_, let picture) = model.phase else { return false }
                picture.copy()
                return true
            default:
                // Typing doesn't reach the page under the dim; shortcuts go on to the menus.
                return event.modifierFlags.isDisjoint(with: [.command, .control])
            }
        case .leftMouseDown, .rightMouseDown:
            // A press anywhere else (the sidebar, a bar) puts a capture away, and goes on to what it's on.
            if model.phase != .idle, !takes(event) { cancel() }
            return false
        default:
            return false
        }
    }

    /// The crosshair while ⌘⇧ is held over a page; whatever WebKit shows again once they're let go.
    private func updateCrosshair() {
        guard model.phase == .idle, press == nil, let window else { return }
        // Over the page itself, not something on it (the find bar, a toast, the sidebar slid out).
        let armed = takes(at: window.mouseLocationOutsideOfEventStream)
        guard armed != showsCrosshair else { return }
        showsCrosshair = armed
        if armed {
            NSCursor.crosshair.set()
        } else {
            NSCursor.arrow.set()
            // The page sets its own pointer (a hand over a link) on the next move: give it one now.
            if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: window.mouseLocationOutsideOfEventStream,
                                              modifierFlags: NSEvent.modifierFlags, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                window.sendEvent(moved)
            }
        }
    }
}

// MARK: - The picture

/// A captured region: its pixels, its size in points, and its PNG, marked at the screen's resolution
/// so it pastes at the size it was on screen.
struct Picture: Sendable {
    let image: CGImage
    let size: CGSize
    let png: Data
    let name: String
    /// A copy in the temporary folder, for dragging out and Share; gone once the capture is put away.
    let file: URL?

    /// Encoded and written off the main thread: a page-sized capture on a 5K screen is 15 million pixels.
    nonisolated static func make(_ image: NSImage, name: String) async -> Picture? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil), image.size.width > 0 else { return nil }
        let size = image.size
        return await Task.detached(priority: .userInitiated) {
            let scale = CGFloat(cgImage.width) / size.width
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            let dpi = 72 * scale
            CGImageDestinationAddImage(destination, cgImage, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            let png = data as Data
            return Picture(image: cgImage, size: size, png: png, name: name, file: write(png, named: name))
        }.value
    }

    private nonisolated static var folder: URL {
        URL.temporaryDirectory.appending(path: "Captures", directoryHint: .isDirectory)
    }

    /// Into a folder of its own in the temporary folder, emptied first: only the newest is kept.
    private nonisolated static func write(_ png: Data, named name: String) -> URL? {
        removeFiles()
        let url = folder.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url)
            return url
        } catch {
            Logger.app.error("Capture: couldn't write the file to share: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// What's been dragged out or shared was copied by then: nothing of a capture is left behind, an
    /// Incognito page's included.
    nonisolated static func removeFiles() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// On the clipboard as PNG, and TIFF (made only if an app asks for it) for apps that only take that.
    func copy() {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setDataProvider(TIFFProvider(image: image, size: size), forTypes: [.tiff])
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }
}

/// The capture as TIFF, made when an app pastes it as that.
private nonisolated final class TIFFProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let image: CGImage
    private let size: CGSize

    init(image: CGImage, size: CGSize) {
        self.image = image
        self.size = size
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let tiff = NSImage(cgImage: image, size: size).tiffRepresentation else { return }
        item.setData(tiff, forType: .tiff)
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}

extension Picture: Equatable {
    static func == (lhs: Picture, rhs: Picture) -> Bool { lhs.image === rhs.image }
}

// MARK: - What's drawn

@Observable
final class PageCaptureModel {
    enum Phase: Equatable {
        case idle
        /// From the menu (or Retake), before the drag: the page dims a little and says what to do.
        case waiting
        case selecting(CGRect)
        /// Let go, while the page is pictured.
        case taking(CGRect)
        case captured(CGRect, Picture)
    }

    var phase = Phase.idle
    /// The actions' panel's size, as drawn.
    var panelSize = CGSize(width: 150, height: 110)

    func panelFrame(beside picture: CGRect, in bounds: CGRect) -> CGRect {
        PageCaptureLayout.panelFrame(beside: picture, size: panelSize, in: bounds)
    }
}

struct PageCaptureOverlay: View {
    struct Actions {
        let save: (Picture) -> Void
        let retake: () -> Void
        let dismiss: () -> Void
    }

    let model: PageCaptureModel
    let actions: Actions

    /// Gray 950, Vialumi's.
    private static let ink = Color(red: 3 / 255, green: 7 / 255, blue: 18 / 255)

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            ZStack(alignment: .topLeading) {
                switch model.phase {
                case .idle:
                    Color.clear
                case .waiting:
                    dim(0.12, hole: nil)
                    hint
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 18)
                case .selecting(let selection), .taking(let selection):
                    dim(0.32, hole: selection)
                    Rectangle()
                        .strokeBorder(.white, lineWidth: 1)
                        .frame(width: selection.width + 2, height: selection.height + 2)
                        .offset(x: selection.minX - 1, y: selection.minY - 1)
                    if case .selecting = model.phase { sizeLabel(selection, in: bounds) }
                case .captured(let selection, let picture):
                    captured(selection, picture, in: bounds)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .animation(.easeOut(duration: 0.15), value: model.phase.isCaptured)
    }

    private func dim(_ opacity: Double, hole: CGRect?) -> some View {
        Canvas { context, size in
            var path = Path(CGRect(origin: .zero, size: size))
            if let hole { path.addRect(hole) }
            context.fill(path, with: .color(Self.ink.opacity(opacity)), style: FillStyle(eoFill: true))
        }
        .allowsHitTesting(false)
    }

    private var hint: some View {
        (Text("Drag over the page to capture it") + Text(" · esc to cancel").foregroundStyle(.white.opacity(0.6)))
            .font(.system(size: 13.5))
            .foregroundStyle(.white)
            .padding(.vertical, 7)
            .padding(.horizontal, 14)
            .background(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.9), in: .capsule)
            .shadow(color: .black.opacity(0.25), radius: 15, y: 10)
            .allowsHitTesting(false)
    }

    /// "420 × 180" under the selection's trailing corner, kept on the page.
    private func sizeLabel(_ selection: CGRect, in bounds: CGRect) -> some View {
        Text("\(Int(selection.width)) × \(Int(selection.height))")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.9), in: .rect(cornerRadius: 5))
            .fixedSize()
            .offset(x: min(max(selection.maxX - 70, 6), bounds.width - 76),
                    y: selection.maxY + 26 <= bounds.height ? selection.maxY + 6 : max(selection.maxY - 24, 6))
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func captured(_ selection: CGRect, _ picture: Picture, in bounds: CGRect) -> some View {
        let panel = model.panelFrame(beside: selection, in: bounds)
        // A click on the dim puts it away.
        Self.ink.opacity(0.32)
            .contentShape(.rect)
            .onTapGesture(perform: actions.dismiss)
        Image(picture.image, scale: CGFloat(picture.image.width) / max(selection.width, 1), label: Text("Capture"))
            .resizable()
            .frame(width: selection.width, height: selection.height)
            .clipShape(.rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.9), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 17, y: 14)
            .onDrag { picture.file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
            .accessibilityHint("Copied. Drag it out to make a file of it.")
            .offset(x: selection.minX, y: selection.minY)
            .transition(.identity)
        CapturePanel(picture: picture, actions: actions)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { model.panelSize = $0 }
            .offset(x: panel.minX, y: panel.minY)
            .transition(.opacity)
    }
}

private extension PageCaptureModel.Phase {
    var isCaptured: Bool {
        if case .captured = self { true } else { false }
    }
}

/// Save… · Share… · Retake, on the toast's dark glass.
private struct CapturePanel: View {
    let picture: Picture
    let actions: PageCaptureOverlay.Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Save…", symbol: "square.and.arrow.down") { actions.save(picture) }
            if let file = picture.file {
                ShareLink(item: file) { label("Share…", symbol: "square.and.arrow.up") }
                    .buttonStyle(CaptureRowStyle())
            }
            Divider()
                .overlay(.white.opacity(0.12))
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            row("Retake", symbol: "arrow.counterclockwise", perform: actions.retake)
        }
        .padding(6)
        .frame(width: 150)
        .foregroundStyle(.white)
        .background(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.92), in: .rect(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 15, y: 10)
        .environment(\.colorScheme, .dark)
    }

    private func row(_ title: String, symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { label(title, symbol: symbol) }
            .buttonStyle(CaptureRowStyle())
    }

    private func label(_ title: String, symbol: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .frame(width: 16)
            Text(title)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13.5))
    }
}

/// A row that lights up under the pointer, as a menu's does.
private struct CaptureRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(configuration.isPressed ? 0.24 : isHovering ? 0.16 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
                .onHover { isHovering = $0 }
        }
    }
}
