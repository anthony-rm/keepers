import Testing
@testable import KeepersCore

// Swift Testing, not XCTest: the Command Line Tools bundle ships `Testing.framework`
// but no `XCTest`, so `import XCTest` fails to resolve here (evidence.md §7).

@Test func packageIsWired() {
    #expect(!KeepersVersion.version.isEmpty)
}
