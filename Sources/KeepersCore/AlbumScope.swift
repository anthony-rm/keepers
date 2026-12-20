import Foundation

/// One user album or smart album the review can be narrowed to.
/// Only a label and an opaque id: the UI shows a title, never a count.
public struct PhotoAlbum: Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// The seam for album scoping. `KeepersPhotoKit` enumerates the real albums;
/// tests and the demo library supply theirs. Nil lister = no album menu.
public protocol AlbumListing: Sendable {
    /// Non-empty albums, ordered by title.
    func albums() async -> [PhotoAlbum]
    /// Asset local identifiers inside the album; empty when it vanished.
    func assetIdentifiers(in albumID: String) async -> Set<String>
}

/// Default for builds without a Photos layer: no albums, no menu.
public struct UnavailableAlbumLister: AlbumListing {
    public init() {}
    public func albums() async -> [PhotoAlbum] { [] }
    public func assetIdentifiers(in albumID: String) async -> Set<String> { [] }
}
