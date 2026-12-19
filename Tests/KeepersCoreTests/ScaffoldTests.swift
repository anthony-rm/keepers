import Testing
@testable import KeepersCore

// Swift Testing, not XCTest: the Command Line Tools bundle ships
// `Testing.framework` but no `XCTest`, so `import XCTest` fails to resolve here.

@Test func packageIsWired() {
    #expect(!KeepersVersion.version.isEmpty)
}
