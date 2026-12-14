import AppKit
import UniformTypeIdentifiers

/// Where a tab dragged from the sidebar onto the page would go: half the page, or half the pane under the
/// pointer, washed in the Space's color with a dashed edge and Split View's symbol. It fades in, slides
/// from half to half as the pointer crosses, and fades out. Draws only; drags and clicks pass through.
final class PageDropZone: NSView {
    /// The zone drawn, in the superview's coordinates (this view covers it); nil when none is.
    private(set) var shown: NSRect?
    private let shape = CAShapeLayer()
    private let icon = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.lineWidth = 2
        shape.lineDashPattern = [7, 5]
        shape.opacity = 0
        icon.opacity = 0
        icon.contentsGravity = .resizeAspect
        icon.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        layer?.addSublayer(shape)
        layer?.addSublayer(icon)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ zone: NSRect?, tint: NSColor) {
        guard zone != shown else { return }
        let appearing = shown == nil
        shown = zone
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard let zone else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.15)
            shape.opacity = 0
            icon.opacity = 0
            CATransaction.commit()
            return
        }
        let rect = zone.insetBy(dx: 6, dy: 6)
        // Come up where it is (fading in), then slide from there.
        CATransaction.begin()
        CATransaction.setDisableActions(appearing || reduceMotion)
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1))
        shape.path = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        shape.fillColor = tint.withAlphaComponent(0.24).cgColor
        shape.strokeColor = tint.withAlphaComponent(0.9).cgColor
        icon.position = CGPoint(x: rect.midX, y: rect.midY)
        if appearing {
            let symbol = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .regular).applying(.init(paletteColors: [tint])))
            icon.contents = symbol
            icon.contentsScale = window?.backingScaleFactor ?? 2
        }
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.15)
        shape.opacity = 1
        icon.opacity = 0.9
        CATransaction.commit()
    }
}

/// What a sidebar tab dragged over the page goes to: the page area, which works out where it'd land.
protocol PageDropHandler: AnyObject {
    func pageDragMoved(_ sender: any NSDraggingInfo) -> NSDragOperation
    func pageDragEnded()
    func pageDragPerformed(_ sender: any NSDraggingInfo) -> Bool
}

/// Over the page (or the split's panes in its place), only during a sidebar drag: takes a sidebar tab
/// dragged over the page and hands it to `dropHandler`. The web views can't be left to it: WebKit takes
/// drags of every type, for pages' own drag and drop, and turns this one down. At any other time it isn't
/// there for the pointer, so clicks, scrolls and drags of the page's own go to the page.
final class PageDropReceiver: NSView {
    weak var dropHandler: (any PageDropHandler)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([Self.sidebarItem])
    }

    required init?(coder: NSCoder) { nil }

    /// Only while a sidebar drag is held: `SidebarDropState.started` is set as one starts and cleared
    /// as the mouse next goes down, before the click is sent anywhere. A drag from another app (a file
    /// for a page's upload) sends no mouse-down here to clear it, so the drag has to be carrying a
    /// sidebar item too, or the page wouldn't get it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard SidebarDropState.started != nil, NSEvent.pressedMouseButtons & 1 != 0,
              NSPasteboard(name: .drag).types?.contains(Self.sidebarItem) == true else { return nil }
        return super.hitTest(point)
    }

    private static let sidebarItem = NSPasteboard.PasteboardType(UTType.cormorantSidebarItem.identifier)

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropHandler?.pageDragMoved(sender) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropHandler?.pageDragMoved(sender) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropHandler?.pageDragEnded() }

    override func draggingEnded(_ sender: any NSDraggingInfo) { dropHandler?.pageDragEnded() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropHandler?.pageDragPerformed(sender) ?? false
    }
}
