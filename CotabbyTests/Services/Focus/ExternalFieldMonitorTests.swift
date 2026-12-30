import Combine
import XCTest
@testable import Cotabby

@MainActor
final class ExternalFieldMonitorTests: XCTestCase {
    func test_keepsTheLastFieldWhileCotabbyHasFocus_andIgnoresTyping() {
        let snapshots = PassthroughSubject<FocusSnapshot, Never>()
        let monitor = TestLifetime.retain(ExternalFieldMonitor(
            snapshots: snapshots.eraseToAnyPublisher(), ownBundleIdentifier: "com.example.Own"
        ))
        var published = 0
        let observation = monitor.$latestField.dropFirst().sink { _ in published += 1 }

        func focus(_ bundleIdentifier: String, text: String = "Hello", isSecure: Bool = false) {
            snapshots.send(CotabbyTestFixtures.focusSnapshot(for: CotabbyTestFixtures.focusedInputSnapshot(
                bundleIdentifier: bundleIdentifier, precedingText: text, isSecure: isSecure
            )))
        }
        focus("com.example.Mail", isSecure: true)
        focus("com.example.Own")
        XCTAssertEqual(monitor.latestField?.bundleIdentifier, "com.example.Mail")
        XCTAssertEqual(monitor.latestField?.field, .password)

        focus("com.example.Notes", text: "a")
        focus("com.example.Notes", text: "ab")
        XCTAssertEqual(monitor.latestField?.bundleIdentifier, "com.example.Notes")
        XCTAssertEqual(published, 2, "Typing must not redraw an open menu")
        observation.cancel()
    }
}
