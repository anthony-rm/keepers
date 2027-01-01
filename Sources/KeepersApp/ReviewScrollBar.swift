import AppKit
import SwiftUI

/// Stable owner for the scroll controller. It publishes nothing, so the
/// review view is never invalidated by scroll movement; only the small bar
/// view observes its own metrics model.
final class ReviewScrollHolder: ObservableObject {
    let controller = ReviewScrollController()
}

/// Mirrors and drives the enclosing AppKit scroll view so a custom scroll bar
/// can move the review stream to any offset. Deliberately not an
/// ObservableObject: publishing scroll offsets from the view that owns the
/// masonry stream would re-evaluate every card on each scroll frame (slow
/// navigation and repeated thumbnail loads).
final class ReviewScrollController {
    private(set) var offset: CGFloat = 0
    private(set) var maxOffset: CGFloat = 0
    private(set) var viewportHeight: CGFloat = 0
    private(set) var topInset: CGFloat = 0
    /// Top of the visible region in scroll-content coordinates (includes the
    /// raw clip origin and the top inset, so it is 0 at rest and grows as the
    /// content scrolls up). Used to derive card frames without SwiftUI
    /// geometry preferences.
    private(set) var documentVisibleTop: CGFloat = 0

    var onChange: (() -> Void)?

    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var listeners: [UUID: () -> Void] = [:]
    private var overscrollSettle: DispatchWorkItem?

    private static let overscrollTolerance: CGFloat = 1
    private static let overscrollSettleDelay: TimeInterval = 0.5

    deinit {
        overscrollSettle?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func attach(_ scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else {
            refresh()
            return
        }
        overscrollSettle?.cancel()
        overscrollSettle = nil
        self.scrollView = scrollView
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                                            object: clip, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        if let document = scrollView.documentView {
            document.postsFrameChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification,
                                                object: document, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
        refresh()
    }

    func addListener(_ handler: @escaping () -> Void) -> UUID {
        let token = UUID()
        listeners[token] = handler
        return token
    }

    func removeListener(_ token: UUID) {
        listeners.removeValue(forKey: token)
    }

    func refresh() {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        trackOverscroll(for: clip, document: document)
        let newViewport = clip.bounds.height
        let newTop = scrollView.contentInsets.top
        let newMax = max(0, document.frame.height - clip.bounds.height)
        let newOffset = min(max(0, clip.bounds.origin.y), newMax)
        let newDocumentTop = clip.bounds.origin.y + newTop
        // Sub-point wobble of the clip origin happens at rest (elastic
        // settling, reveal offset); do not wake listeners for it.
        let topMoved = abs(newDocumentTop - documentVisibleTop) >= 0.5
        let changed = newViewport != viewportHeight || newTop != topInset
            || newMax != maxOffset || newOffset != offset || topMoved
        guard changed else { return }
        let topChanged = topMoved || newTop != topInset
        viewportHeight = newViewport
        topInset = newTop
        maxOffset = newMax
        offset = newOffset
        if topChanged { documentVisibleTop = newDocumentTop }
        onChange?()
        for listener in listeners.values { listener() }
    }

    /// A fast wheel gesture that overshoots and never sends its ended phase
    /// can leave the clip view parked beyond its resting range, with later
    /// wheel events barely moving it. Dragging the bar frees it because that
    /// path scrolls the clip view back into range, so do the same once the
    /// overscroll goes quiet. A normal elastic bounce posts bounds changes
    /// every frame and keeps resetting the timer.
    private func trackOverscroll(for clip: NSClipView, document: NSView) {
        let y = clip.bounds.origin.y
        let range = restingRange(for: clip, document: document)
        let within = y >= range.lowerBound - Self.overscrollTolerance
            && y <= range.upperBound + Self.overscrollTolerance
        overscrollSettle?.cancel()
        overscrollSettle = nil
        guard !within else { return }
        let work = DispatchWorkItem { [weak self] in self?.settleOverscroll() }
        overscrollSettle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overscrollSettleDelay,
                                      execute: work)
    }

    private func restingRange(for clip: NSClipView, document: NSView) -> ClosedRange<CGFloat> {
        let insets = scrollView?.contentInsets ?? NSEdgeInsets()
        let top = -insets.top
        let bottom = max(top, document.frame.height - clip.bounds.height + insets.bottom)
        return top...bottom
    }

    private func settleOverscroll() {
        overscrollSettle = nil
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let range = restingRange(for: clip, document: document)
        let y = clip.bounds.origin.y
        guard y < range.lowerBound - Self.overscrollTolerance
            || y > range.upperBound + Self.overscrollTolerance else { return }
        let target = min(max(y, range.lowerBound), range.upperBound)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
        refresh()
    }

    func scroll(toFraction fraction: CGFloat) {
        guard let scrollView, maxOffset > 0 else { return }
        let clamped = min(1, max(0, fraction))
        let y = clamped * maxOffset
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        refresh()
    }
}

/// Invisible, non-interactive helper that hands the AppKit scroll view to the
/// controller from inside the SwiftUI scroll content.
struct ScrollViewBridge: NSViewRepresentable {
    let controller: ReviewScrollController

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.controller = controller
        nsView.attachIfNeeded()
    }

    final class BridgeView: NSView {
        weak var controller: ReviewScrollController?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
        }

        override func layout() {
            super.layout()
            attachIfNeeded()
        }

        func attachIfNeeded() {
            var view: NSView? = superview
            while let current = view {
                if let scrollView = current as? NSScrollView {
                    controller?.attach(scrollView)
                    return
                }
                view = current.superview
            }
        }
    }
}

struct ReviewScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var maxOffset: CGFloat = 0
    var viewportHeight: CGFloat = 0
    var topInset: CGFloat = 0
}

final class ReviewScrollBarModel: ObservableObject {
    let controller: ReviewScrollController
    @Published private(set) var metrics = ReviewScrollMetrics()
    @Published var hovering = false
    @Published var dragging = false
    private var grabOffset: CGFloat?

    init(controller: ReviewScrollController) {
        self.controller = controller
    }

    func start() {
        controller.onChange = { [weak self] in self?.sync() }
        sync()
    }

    func stop() {
        controller.onChange = nil
    }

    private func sync() {
        let updated = ReviewScrollMetrics(offset: controller.offset,
                                          maxOffset: controller.maxOffset,
                                          viewportHeight: controller.viewportHeight,
                                          topInset: controller.topInset)
        if updated != metrics {
            metrics = updated
        }
    }

    func dragChanged(location: CGPoint, startLocation: CGPoint,
                     thumbY: CGFloat, thumbHeight: CGFloat, usable: CGFloat) {
        dragging = true
        if grabOffset == nil {
            let distanceFromThumb = abs(startLocation.y - (thumbY + thumbHeight / 2))
            grabOffset = distanceFromThumb <= thumbHeight / 2
                ? startLocation.y - thumbY
                : thumbHeight / 2
        }
        let top = location.y - (grabOffset ?? thumbHeight / 2)
        controller.scroll(toFraction: top / usable)
    }

    func dragEnded() {
        dragging = false
        grabOffset = nil
    }
}

/// Full-height drag affordance replacing the tiny native overlay knob. The
/// thumb has a 44 pt minimum, the whole right-edge track is grabbable, and
/// dragging maps linearly onto the scroll view's real offset range.
struct ReviewScrollBar: View {
    @StateObject private var state: ReviewScrollBarModel

    private let width: CGFloat = 16
    private let thumbWidth: CGFloat = 9

    init(controller: ReviewScrollController) {
        _state = StateObject(wrappedValue: ReviewScrollBarModel(controller: controller))
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = state.metrics
            let track = max(1, geometry.size.height - metrics.topInset)
            let content = metrics.viewportHeight + metrics.maxOffset
            let proportion = content > 0 ? metrics.viewportHeight / content : 1
            let thumb = min(track, max(44, track * proportion))
            let usable = max(1, track - thumb)
            let progress = metrics.maxOffset > 0
                ? min(1, max(0, metrics.offset / metrics.maxOffset)) : 0
            let thumbY = usable * progress

            ZStack(alignment: .topTrailing) {
                Capsule()
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: thumbWidth, height: track)
                    .padding(.trailing, 3)
                Capsule()
                    .fill(Color.primary.opacity(state.dragging ? 0.55 : (state.hovering ? 0.38 : 0.22)))
                    .frame(width: thumbWidth, height: thumb)
                    .padding(.trailing, 3)
                    .offset(y: thumbY)
            }
            .frame(width: width, height: track, alignment: .topTrailing)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        state.dragChanged(location: value.location,
                                          startLocation: value.startLocation,
                                          thumbY: thumbY, thumbHeight: thumb,
                                          usable: usable)
                    }
                    .onEnded { _ in state.dragEnded() }
            )
            .onHover { state.hovering = $0 }
            .padding(.top, metrics.topInset)
        }
        .frame(width: width)
        .opacity(state.metrics.maxOffset > 1 ? 1 : 0)
        .allowsHitTesting(state.metrics.maxOffset > 1)
        .onAppear { state.start() }
        .onDisappear { state.stop() }
        .accessibilityHidden(true)
    }
}
