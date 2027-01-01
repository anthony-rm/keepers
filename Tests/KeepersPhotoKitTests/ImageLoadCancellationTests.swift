import Foundation
import Testing
@testable import KeepersPhotoKit

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

@Test func cancelRunsTheInstalledHandlerOnce() {
    let cancellation = ImageLoadCancellation()
    let runs = Counter()
    cancellation.installHandler { runs.increment() }
    cancellation.cancel()
    cancellation.cancel()
    #expect(runs.value == 1)
    #expect(cancellation.isCancelled)
}

@Test func installingAfterCancelRunsTheHandlerImmediately() {
    let cancellation = ImageLoadCancellation()
    cancellation.cancel()
    let runs = Counter()
    cancellation.installHandler { runs.increment() }
    #expect(runs.value == 1)
}

@Test func clearedHandlerDoesNotRunOnCancel() {
    let cancellation = ImageLoadCancellation()
    let runs = Counter()
    cancellation.installHandler { runs.increment() }
    cancellation.clearHandler()
    cancellation.cancel()
    #expect(runs.value == 0)
    #expect(cancellation.isCancelled)
}
