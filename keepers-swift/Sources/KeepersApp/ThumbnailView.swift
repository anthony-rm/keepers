import KeepersPhotoKit
import SwiftUI

/// One photo tile's image, macOS 13 buildable.
///
/// Why not the obvious `.task { state = await ... }`: two constraints.
///  1. The app floor is macOS 13 (plan.md, Decision 2); ObservableObject +
///     classic @State are the right tools, but this CLT's SwiftUI macro plugin
///     (`SwiftUIMacros.StateMacro`) is missing from the compiler invocation
///     (see the build script notes), so `@State` bodies that rely on the
///     macro expansion fail to compile here.
///  2. Many tiles may ask for the same thumbnail while a LazyVStack settles;
///     requests need process-wide deduplication.
///
/// The shape that works: a tiny per-app image dictionary owned by the model
/// layer, one shared coordinator that dedups loads, and NotificationCenter to
/// deliver results (the notification is a value delivery mechanism here, not
/// UI wiring — the tile view reads the dictionary it is handed).
struct ThumbnailView: View {
    let identifier: String
    /// identifier → loaded image, owned by `ReviewImagesStore` (injected).
    @ObservedObject var store: ReviewImagesStore

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.15))
            if let image = store.image(for: identifier) {
                Self.render(image)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: 132, height: 132)
        .onAppear { ThumbnailCoordinator.shared.request(identifier) }
    }

    static func render(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: 132, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The app's shared image dictionary — one object, observed by every tile it
/// feeds. A dictionary write only invalidates the tiles that read the changed
/// key (Observation tracks at property level with ObservableObject it is the
/// whole object, so tiles are kept cheap and the store posts only on change).
@MainActor
final class ReviewImagesStore: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]

    func image(for identifier: String) -> NSImage? {
        images[identifier]
    }

    func install(_ image: NSImage, for identifier: String) {
        images[identifier] = image
    }
}

/// Process-wide thumbnail load deduplication. Many tiles can appear asking for
/// the same asset while the LazyVStack settles; this runs each request once.
@MainActor
final class ThumbnailCoordinator {
    static let shared = ThumbnailCoordinator()

    private var inFlight: Set<String> = []
    /// Set by RootView; without it, completed loads are simply not delivered.
    weak var destination: ReviewImagesStore?

    func request(_ identifier: String) {
        guard !inFlight.contains(identifier) else { return }
        inFlight.insert(identifier)
        Task {
            let image = await ThumbnailStore.image(for: identifier)
            if let image {
                destination?.install(image, for: identifier)
            }
            inFlight.remove(identifier)
        }
    }
}
