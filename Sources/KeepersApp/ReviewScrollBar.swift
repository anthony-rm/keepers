import AppKit
import SwiftUI

/// Mirrors and drives the enclosing AppKit scroll view so a custom scroll bar
/// can move the review stream to any offset. The native overlay knob is
/// proportional to `viewport / content` (about 10 pt for a full library at the
/// largest tile size), which is too small to grab and drag reliably.
final class ReviewScrollController: ObservableObject {
    @Published private(set) var offset: CGFloat = 0
    @Published private(set) var maxOffset: CGFloat = 0
    @Published private(set) var viewportHeight: CGFloat = 0
    @Published private(set) var topInset: CGFloat = 0

    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []

    func attach(_ scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else {
            refresh()
            return
        }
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

    func refresh() {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        viewportHeight = clip.bounds.height
        topInset = scrollView.contentInsets.top
        maxOffset = max(0, document.frame.height - clip.bounds.height)
        offset = min(max(0, clip.bounds.origin.y), maxOffset)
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

final class ReviewScrollBarState: ObservableObject {
    @Published var hovering = false
    @Published var dragging = false
    private var grabOffset: CGFloat?

    func dragChanged(location: CGPoint, startLocation: CGPoint,
                     thumbY: CGFloat, thumbHeight: CGFloat, usable: CGFloat,
                     controller: ReviewScrollController) {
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
    @ObservedObject var controller: ReviewScrollController
    @StateObject private var state = ReviewScrollBarState()

    private let width: CGFloat = 16
    private let thumbWidth: CGFloat = 9

    var body: some View {
        GeometryReader { geometry in
            let track = max(1, geometry.size.height - controller.topInset)
            let content = controller.viewportHeight + controller.maxOffset
            let proportion = content > 0 ? controller.viewportHeight / content : 1
            let thumb = min(track, max(44, track * proportion))
            let usable = max(1, track - thumb)
            let progress = controller.maxOffset > 0
                ? min(1, max(0, controller.offset / controller.maxOffset)) : 0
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
                                          usable: usable, controller: controller)
                    }
                    .onEnded { _ in state.dragEnded() }
            )
            .onHover { state.hovering = $0 }
            .padding(.top, controller.topInset)
        }
        .frame(width: width)
        .opacity(controller.maxOffset > 1 ? 1 : 0)
        .allowsHitTesting(controller.maxOffset > 1)
        .accessibilityHidden(true)
    }
}
