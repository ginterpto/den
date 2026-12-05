import SwiftUI
import AppKit

/// Zoom state of a `ZoomableImage`, shared with the SwiftUI controls around it.
/// `magnification` 1 is the image's actual size (in points, honouring its DPI).
@MainActor @Observable
final class ImageZoom {
    fileprivate(set) var magnification: CGFloat = 1
    /// True while the image tracks the window size (until you zoom yourself).
    fileprivate(set) var isFitting = true
    /// Called once the image is shown larger than it fits, e.g. to swap in a sharper decode.
    @ObservationIgnored var onZoomedIn: (() -> Void)?
    @ObservationIgnored fileprivate weak var view: ZoomScrollView?

    func zoomIn() { view?.step(up: true) }
    func zoomOut() { view?.step(up: false) }
    func fit() { view?.fit(animated: true) }
    func actualSize() { view?.zoom(to: 1, animated: true) }
    /// Fit ↔ actual size (or 2× fit for images smaller than the window).
    func toggle() { view?.toggle(at: nil) }
}

/// An image you can zoom (pinch, ⌘/⌥-scroll, double-click, ⌘+ ⌘− ⌘0) and pan (drag or scroll).
/// Small images are centred; pixels stay crisp when magnified.
struct ZoomableImage: NSViewRepresentable {
    let image: NSImage
    /// Size at 100%, in points.
    let size: CGSize
    let zoom: ImageZoom

    func makeNSView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        update(v)
        return v
    }

    func updateNSView(_ v: ZoomScrollView, context: Context) { update(v) }

    private func update(_ v: ZoomScrollView) {
        v.zoom = zoom
        zoom.view = v
        v.show(image, size: size)
    }
}

final class ZoomScrollView: NSScrollView {
    weak var zoom: ImageZoom?
    private let canvas = ImageCanvas()
    private var image: NSImage?
    private var cgImage: CGImage?
    private var imageSize: CGSize = .zero
    private var fitting = true
    private var reportedZoomIn = false
    private static let steps: [CGFloat] = [0.05, 0.1, 0.25, 1.0 / 3, 0.5, 2.0 / 3, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32]

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        contentView.postsBoundsChangedNotifications = true
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        maxMagnification = 32
        documentView = canvas
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(userZoomed), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: NSImage, size: CGSize) {
        if image !== self.image {
            self.image = image
            cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            canvas.layer?.contents = cgImage
        }
        let size = CGSize(width: max(size.width, 1), height: max(size.height, 1))
        if size != imageSize {
            imageSize = size
            canvas.frame = CGRect(origin: .zero, size: size)
            needsLayout = true
        }
        updateFilter()
    }

    // MARK: Fit and zoom

    /// Magnification that fits the whole image in the view (upscaling small images too).
    private var fitMagnification: CGFloat {
        let avail = contentView.frame.size
        guard imageSize.width > 0, avail.width > 0, avail.height > 0 else { return 1 }
        return min(avail.width / imageSize.width, avail.height / imageSize.height)
    }

    override func layout() {
        super.layout()
        let fit = fitMagnification
        minMagnification = min(fit, 1) * 0.5
        if fitting, abs(magnification - fit) > 0.0001 { magnification = fit }
        sync()
    }

    func fit(animated: Bool) {
        fitting = true
        set(fitMagnification, centeredAt: nil, animated: animated)
    }

    func zoom(to m: CGFloat, at point: NSPoint? = nil, animated: Bool) {
        fitting = false
        set(m, centeredAt: point, animated: animated)
    }

    func step(up: Bool) {
        let m = magnification
        let next = up ? Self.steps.first { $0 > m * 1.01 } : Self.steps.last { $0 < m * 0.99 }
        zoom(to: next ?? (up ? maxMagnification : minMagnification), animated: true)
    }

    /// Double-click: from fit, zoom in on the point (to actual size, or 2× fit if that's not bigger);
    /// otherwise back to fit.
    func toggle(at point: NSPoint?) {
        let fit = fitMagnification
        if fitting || abs(magnification - fit) < 0.01 {
            zoom(to: fit < 0.9 ? 1 : fit * 2, at: point, animated: true)
        } else {
            self.fit(animated: true)
        }
    }

    private func set(_ m: CGFloat, centeredAt point: NSPoint?, animated: Bool) {
        let m = min(max(m, minMagnification), maxMagnification)
        let center = point ?? NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setMagnification(m, centeredAt: center)
            }
        } else {
            setMagnification(m, centeredAt: center)
        }
    }

    @objc private func userZoomed() { fitting = false }

    @objc private func boundsChanged() { sync() }

    private func sync() {
        updateFilter()
        window?.invalidateCursorRects(for: canvas)
        guard let zoom else { return }
        if abs(zoom.magnification - magnification) > 0.0001 { zoom.magnification = magnification }
        if zoom.isFitting != fitting { zoom.isFitting = fitting }
        if !reportedZoomIn, magnification > fitMagnification * 1.05 {
            reportedZoomIn = true
            zoom.onZoomedIn?()
        }
    }

    /// Smooth when shrinking or near 1:1; hard pixels once an image pixel covers 2+ screen pixels.
    private func updateFilter() {
        guard let layer = canvas.layer, let cg = cgImage else { return }
        let scale = window?.backingScaleFactor ?? 2
        let screenPxPerImagePx = magnification * scale * imageSize.width / CGFloat(max(cg.width, 1))
        let filter: CALayerContentsFilter = screenPxPerImagePx >= 2 ? .nearest : .linear
        if layer.magnificationFilter != filter { layer.magnificationFilter = filter }
    }

    // MARK: Input

    override func scrollWheel(with e: NSEvent) {
        guard e.modifierFlags.contains(.command) || e.modifierFlags.contains(.option) else { return super.scrollWheel(with: e) }
        let delta = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.01 : e.scrollingDeltaY * 0.1
        guard delta != 0 else { return }
        zoom(to: magnification * exp(delta), at: canvas.convert(e.locationInWindow, from: nil), animated: false)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // Handled here, before the app menu's text-size shortcuts.
        guard e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.shift) == .command,
              let ch = e.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: e) }
        switch ch {
        case "=", "+": step(up: true)
        case "-", "_": step(up: false)
        case "0": fit(animated: true)
        default: return super.performKeyEquivalent(with: e)
        }
        return true
    }

    fileprivate var canPan: Bool {
        canvas.frame.width > contentView.bounds.width + 0.5 || canvas.frame.height > contentView.bounds.height + 0.5
    }
}

/// Draws the image as layer contents, scaled by the GPU at any zoom.
private final class ImageCanvas: NSView {
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    private var scroll: ZoomScrollView? { enclosingScrollView as? ZoomScrollView }

    override func resetCursorRects() {
        if scroll?.canPan == true { addCursorRect(visibleRect, cursor: .openHand) }
    }

    /// Double-click toggles zoom at the click; drag pans.
    override func mouseDown(with e: NSEvent) {
        guard let scroll else { return }
        if e.clickCount == 2 { scroll.toggle(at: convert(e.locationInWindow, from: nil)); return }
        guard scroll.canPan else { return }
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        var last = e.locationInWindow
        while let ev = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), ev.type == .leftMouseDragged {
            let p = ev.locationInWindow
            let clip = scroll.contentView
            let m = scroll.magnification
            var r = clip.bounds
            r.origin.x -= (p.x - last.x) / m
            r.origin.y += (p.y - last.y) / m
            last = p
            clip.scroll(to: clip.constrainBoundsRect(r).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }
}

/// Keeps a document smaller than the view centred in it.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        let f = doc.frame
        if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
        if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
        return r
    }
}
