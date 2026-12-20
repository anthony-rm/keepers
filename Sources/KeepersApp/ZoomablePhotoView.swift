import AppKit
import SwiftUI

/// A compare-grid photo cell with AppKit-native zoom and pan.
///
/// Fit shows the whole photo. Double-click toggles fit ↔ 100% (one image pixel
/// per screen pixel, re-requesting a sharper fit image on demand); trackpad
/// pinch zooms continuously; dragging pans while zoomed. Single click is
/// delivered after a short delay that a double-click cancels, so marks stay a
/// single click and double-click stays free for zoom. State lives in the NSView
/// (not `@State`: the CLT cannot expand SwiftUI's State macro).
struct ZoomablePhotoView: NSViewRepresentable {
    let identifier: String
    let image: NSImage?
    let displayScale: CGFloat
    var linkEnabled: Bool = true
    /// Optional second photo blended over the first: compare's flicker
    /// (animated cross-fade) or overlay (static half-and-half).
    var blendImage: NSImage? = nil
    var blendStatic: Bool = false
    let onSingleClick: () -> Void

    func makeNSView(context: Context) -> ZoomablePhotoNSView {
        let view = ZoomablePhotoNSView()
        view.photoIdentifier = identifier
        view.displayScale = displayScale
        view.linkEnabled = linkEnabled
        view.onSingleClick = onSingleClick
        view.setImage(image)
        view.setBlendImage(blendImage, static: blendStatic)
        return view
    }

    func updateNSView(_ view: ZoomablePhotoNSView, context: Context) {
        view.displayScale = displayScale
        view.onSingleClick = onSingleClick
        if view.photoIdentifier != identifier {
            view.photoIdentifier = identifier
            view.resetZoom()
        }
        if view.linkEnabled != linkEnabled {
            view.linkEnabled = linkEnabled
            if linkEnabled { view.applyLinkedCenter() }
        }
        view.setImage(image)
        view.setBlendImage(blendImage, static: blendStatic)
    }
}

/// Shared focus for linked compare tiles: the normalized point of the image
/// currently shown at the center of the viewport. When Link is on, dragging
/// one zoomed tile pans the others to the same region.
final class CompareZoomLinkCoordinator {
    static let shared = CompareZoomLinkCoordinator()
    var normalizedCenter = CGPoint(x: 0.5, y: 0.5)
}

extension Notification.Name {
    static let compareZoomFocusChanged = Notification.Name("Keepers.compareZoomFocusChanged")
}

final class ZoomablePhotoNSView: NSView {
    var photoIdentifier: String = ""
    var displayScale: CGFloat = 2
    var linkEnabled: Bool = true
    var onSingleClick: (() -> Void)?

    private enum ZoomMode {
        case fit
        case actual
        case pinched(CGFloat)
    }

    private var zoomMode: ZoomMode = .fit
    private var panOffset: CGPoint = .zero
    private var image: NSImage?
    private var blendImage: NSImage?
    private var blendStatic = false
    private var blendTimer: Timer?
    private var blendStart: CFTimeInterval = 0
    private var blendAlpha: CGFloat = 0
    private var pendingSingleClick: DispatchWorkItem?
    private var dragStart: CGPoint?
    private var dragStartOffset: CGPoint = .zero
    private var peekActive = false
    private var peekRestoreMode: ZoomMode = .fit
    private var peekRestorePan: CGPoint = .zero
    private var dragMoved = false
    private var pressConsumedByPeek = false

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurePressureAndNotifications()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePressureAndNotifications()
    }

    private func configurePressureAndNotifications() {
        // Force Touch deep press peeks at 100% while held.
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(linkedZoomFocusChanged(_:)),
            name: .compareZoomFocusChanged,
            object: nil
        )
    }

    deinit {
        pendingSingleClick?.cancel()
        blendTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            blendTimer?.invalidate()
            blendTimer = nil
        } else if blendImage != nil {
            if blendStatic {
                blendAlpha = 0.5
                needsDisplay = true
            } else {
                startBlendTimer()
            }
        }
    }

    @objc private func linkedZoomFocusChanged(_ notification: Notification) {
        guard linkEnabled, (notification.object as? ZoomablePhotoNSView) !== self else { return }
        applyLinkedCenter()
    }

    /// Center the shared normalized image point in this tile's viewport.
    func applyLinkedCenter() {
        guard isZoomed, bounds.width > 0 else { return }
        guard let pixel = imagePixelSize else { return }
        let fit = fitSize(for: pixel)
        let factor = currentFactor()
        let drawn = CGSize(width: fit.width * factor, height: fit.height * factor)
        let shared = CompareZoomLinkCoordinator.shared.normalizedCenter
        panOffset = CGPoint(x: (0.5 - shared.x) * drawn.width,
                            y: (0.5 - shared.y) * drawn.height)
        clampPan()
        needsDisplay = true
    }

    /// Tell the other tiles which image region is centered here.
    private func broadcastFocusIfLinked() {
        guard linkEnabled, isZoomed, bounds.width > 0, bounds.height > 0,
              let pixel = imagePixelSize else { return }
        let fit = fitSize(for: pixel)
        let factor = currentFactor()
        let drawn = CGSize(width: fit.width * factor, height: fit.height * factor)
        guard drawn.width > 0, drawn.height > 0 else { return }
        let origin = CGPoint(x: bounds.midX - drawn.width / 2 + panOffset.x,
                             y: bounds.midY - drawn.height / 2 + panOffset.y)
        let nx = min(1, max(0, (bounds.midX - origin.x) / drawn.width))
        let ny = min(1, max(0, (bounds.midY - origin.y) / drawn.height))
        CompareZoomLinkCoordinator.shared.normalizedCenter = CGPoint(x: nx, y: ny)
        NotificationCenter.default.post(name: .compareZoomFocusChanged, object: self)
    }

    func setImage(_ newImage: NSImage?) {
        guard image !== newImage else { return }
        image = newImage
        if isZoomed { clampPan() }
        needsDisplay = true
    }

    /// Flicker overlay: smoothly cross-fade the reference photo over the
    /// focused one; static 50/50 when Reduce Motion is on. Overlay: a fixed
    /// 50/50 blend with no animation.
    func setBlendImage(_ newImage: NSImage?, static isStatic: Bool = false) {
        guard blendImage !== newImage || blendStatic != isStatic else { return }
        blendImage = newImage
        blendStatic = isStatic
        if newImage == nil {
            blendTimer?.invalidate()
            blendTimer = nil
            blendAlpha = 0
        } else if isStatic || reduceMotionEnabled {
            blendTimer?.invalidate()
            blendTimer = nil
            blendStart = CACurrentMediaTime()
            blendAlpha = 0.5
        } else {
            startBlendTimer()
        }
        needsDisplay = true
    }

    private var reduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func startBlendTimer() {
        if reduceMotionEnabled {
            blendTimer?.invalidate()
            blendTimer = nil
            blendStart = CACurrentMediaTime()
            blendAlpha = 0.5
            needsDisplay = true
            return
        }
        guard blendTimer == nil else { return }
        blendStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tickBlend()
        }
        RunLoop.main.add(timer, forMode: .common)
        blendTimer = timer
    }

    private func tickBlend() {
        guard blendImage != nil, !blendStatic else { return }
        if reduceMotionEnabled {
            blendAlpha = 0.5
        } else {
            // One gentle 1.1 s cross-fade cycle: 0 → 1 → 0.
            let elapsed = CACurrentMediaTime() - blendStart
            blendAlpha = CGFloat(0.5 - 0.5 * cos(elapsed * 2 * .pi / 1.1))
        }
        needsDisplay = true
    }

    func resetZoom() {
        zoomMode = .fit
        panOffset = .zero
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if isZoomed { clampPan() }
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if isZoomed { clampPan() }
        needsDisplay = true
    }

    // MARK: - Geometry

    private var imagePixelSize: CGSize? {
        guard let image else { return nil }
        let best = image.representations.max {
            $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh
        }
        if let best, best.pixelsWide > 0, best.pixelsHigh > 0 {
            return CGSize(width: best.pixelsWide, height: best.pixelsHigh)
        }
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        return image.size
    }

    private func fitSize(for pixelSize: CGSize) -> CGSize {
        let boundsAspect = bounds.width / max(1, bounds.height)
        let pixelAspect = pixelSize.width / max(1, pixelSize.height)
        if pixelAspect >= boundsAspect {
            return CGSize(width: bounds.width, height: bounds.width / pixelAspect)
        }
        return CGSize(width: bounds.height * pixelAspect, height: bounds.height)
    }

    private func actualFactor(for pixelSize: CGSize, fitWidth: CGFloat) -> CGFloat {
        let scale = max(1, window?.backingScaleFactor ?? displayScale)
        // 100%: one image pixel maps to one screen pixel.
        let nativePointsWidth = pixelSize.width / scale
        return max(1, nativePointsWidth / max(1, fitWidth))
    }

    private func zoomFactor(forFitWidth fitWidth: CGFloat, pixelSize: CGSize) -> CGFloat {
        switch zoomMode {
        case .fit: return 1
        case .actual: return actualFactor(for: pixelSize, fitWidth: fitWidth)
        case .pinched(let factor): return max(1, factor)
        }
    }

    private var isZoomed: Bool {
        guard let pixel = imagePixelSize, bounds.width > 0 else { return false }
        return zoomFactor(forFitWidth: fitSize(for: pixel).width, pixelSize: pixel) > 1.01
    }

    private func currentFactor() -> CGFloat {
        guard let pixel = imagePixelSize, bounds.width > 0 else { return 1 }
        return zoomFactor(forFitWidth: fitSize(for: pixel).width, pixelSize: pixel)
    }

    private func clampPan() {
        guard let pixel = imagePixelSize, bounds.width > 0 else {
            panOffset = .zero
            return
        }
        let fit = fitSize(for: pixel)
        let factor = zoomFactor(forFitWidth: fit.width, pixelSize: pixel)
        let drawnWidth = fit.width * factor
        let drawnHeight = fit.height * factor
        let maxX = max(0, (drawnWidth - bounds.width) / 2)
        let maxY = max(0, (drawnHeight - bounds.height) / 2)
        panOffset.x = min(maxX, max(-maxX, panOffset.x))
        panOffset.y = min(maxY, max(-maxY, panOffset.y))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let clip = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        NSColor(calibratedWhite: 0, alpha: 0.06).setFill()
        bounds.fill()

        guard let image, let pixel = imagePixelSize, bounds.width > 0, bounds.height > 0 else {
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        let fit = fitSize(for: pixel)
        let factor = zoomFactor(forFitWidth: fit.width, pixelSize: pixel)
        let drawn = CGSize(width: fit.width * factor, height: fit.height * factor)
        let origin = CGPoint(x: bounds.midX - drawn.width / 2 + panOffset.x,
                             y: bounds.midY - drawn.height / 2 + panOffset.y)
        NSGraphicsContext.current?.imageInterpolation = .high
        let drawRect = CGRect(origin: origin, size: drawn)
        image.draw(in: drawRect,
                   from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
        if let blendImage, blendAlpha > 0.001 {
            // Same drawn frame as the focused photo so the cross-fade compares
            // aligned compositions even if the neighbour's aspect differs.
            blendImage.draw(in: drawRect,
                            from: .zero, operation: .sourceOver, fraction: blendAlpha,
                            respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Interaction

    private func toggleZoom() {
        Haptics.selection()
        if isZoomed {
            zoomMode = .fit
            panOffset = .zero
        } else {
            zoomMode = .actual
            panOffset = .zero
            // Ask for a sharper fit image so 100% shows real pixels, not an
            // upscaled tile thumbnail (delivered through the same store).
            ThumbnailCoordinator.shared.request(
                photoIdentifier,
                pixelSize: 1600 * max(1, displayScale),
                fit: .fit
            )
            if linkEnabled {
                applyLinkedCenter()
                broadcastFocusIfLinked()
            }
        }
        clampPan()
        needsDisplay = true
    }

    // MARK: - Trackpad: Force Touch peek, smart zoom, two-finger pan

    override func pressureChange(with event: NSEvent) {
        if event.stage >= 2 {
            guard !peekActive else { return }
            peekActive = true
            pressConsumedByPeek = true
            peekRestoreMode = zoomMode
            peekRestorePan = panOffset
            // A held deep press is a peek, not a click: never mark the photo.
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            zoomMode = .actual
            panOffset = .zero
            ThumbnailCoordinator.shared.request(
                photoIdentifier,
                pixelSize: 1600 * max(1, displayScale),
                fit: .fit
            )
            if linkEnabled {
                applyLinkedCenter()
                broadcastFocusIfLinked()
            }
            clampPan()
            needsDisplay = true
            Haptics.levelChange()
        } else if peekActive && event.stage < 2 {
            endPeek()
        }
    }

    private func endPeek() {
        guard peekActive else { return }
        peekActive = false
        zoomMode = peekRestoreMode
        panOffset = peekRestorePan
        clampPan()
        needsDisplay = true
        Haptics.selection()
        if linkEnabled { broadcastFocusIfLinked() }
    }

    /// Two-finger double-tap (smart zoom): toggle fit ↔ 100%.
    override func smartMagnify(with event: NSEvent) {
        toggleZoom()
    }

    /// Force press is our zoom peek, never a system Quick Look panel.
    override func quickLook(with event: NSEvent) {}

    /// Two-finger drag pans a zoomed tile instead of the compare grid;
    /// when not zoomed the scroll passes through so the grid scrolls normally.
    override func scrollWheel(with event: NSEvent) {
        guard isZoomed, !peekActive else {
            super.scrollWheel(with: event)
            return
        }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
        panOffset.x += event.scrollingDeltaX * scale
        panOffset.y -= event.scrollingDeltaY * scale
        clampPan()
        needsDisplay = true
        broadcastFocusIfLinked()
    }

    override func mouseDown(with event: NSEvent) {
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        if event.clickCount >= 2 {
            toggleZoom()
            return
        }
        dragMoved = false
        pressConsumedByPeek = false
        dragStart = convert(event.locationInWindow, from: nil)
        dragStartOffset = panOffset
    }

    override func mouseDragged(with event: NSEvent) {
        guard isZoomed, let start = dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - start.x
        let dy = point.y - start.y
        if abs(dx) + abs(dy) > 3 {
            dragMoved = true
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
        }
        panOffset = CGPoint(x: dragStartOffset.x + dx, y: dragStartOffset.y + dy)
        clampPan()
        needsDisplay = true
        broadcastFocusIfLinked()
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        let wasPeeking = peekActive
        endPeek()
        if wasPeeking { pressConsumedByPeek = true }
        dragStartOffset = panOffset
        // Single click is delivered on release (after the double-click window)
        // so a held Force Touch press can become a peek without marking.
        guard event.clickCount == 1, !dragMoved, !pressConsumedByPeek else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSingleClick = nil
            self?.onSingleClick?()
        }
        pendingSingleClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    override func magnify(with event: NSEvent) {
        let base = currentFactor()
        let proposed = min(8, max(1, base * (1 + event.magnification)))
        if proposed <= 1.01 {
            let wasZoomed = base > 1.01
            zoomMode = .fit
            panOffset = .zero
            if wasZoomed { Haptics.selection() }
        } else {
            let wasFit = base <= 1.01
            zoomMode = .pinched(proposed)
            if linkEnabled {
                applyLinkedCenter()
            } else {
                clampPan()
            }
            broadcastFocusIfLinked()
            if wasFit { Haptics.selection() }
        }
        needsDisplay = true
    }
}
