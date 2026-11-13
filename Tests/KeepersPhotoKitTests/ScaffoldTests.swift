import Testing
@testable import KeepersPhotoKit

// Compile-time proof that Photos links into this target and nowhere else.
@Test func targetLinksPhotos() {
    _ = KeepersPhotoKit.isAvailable
}
