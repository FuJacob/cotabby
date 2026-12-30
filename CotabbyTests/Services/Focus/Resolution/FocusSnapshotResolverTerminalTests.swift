import CoreGraphics
import XCTest
@testable import Cotabby

/// The resolver's last step, which cuts a terminal's snapshot down to what the user typed. It must leave
/// every other field alone and cost it nothing.
@MainActor
final class FocusSnapshotResolverTerminalTests: XCTestCase {
    @MainActor
    private final class Provider: TerminalCaretProviding {
        var isEnabled = true
        var caret: TerminalCaret?
        private(set) var textAreas: [TerminalTextArea] = []

        func caret(in textArea: TerminalTextArea, text _: TerminalTextReader) -> TerminalCaret? {
            textAreas.append(textArea)
            return caret
        }
    }

    private let provider = TestLifetime.retain(Provider())
    private var accessibilityReads = 0

    private func field(in bundleIdentifier: String) -> FocusedInputSnapshot {
        CotabbyTestFixtures.focusedInputSnapshot(
            bundleIdentifier: bundleIdentifier, role: "AXTextArea", precedingText: "", trailingText: "TOKEN=abc\n$ git sta"
        )
    }

    private func reduce(_ snapshot: FocusedInputSnapshot, isBlocked: Bool = false, frame: CGRect? = .zero) -> FocusedInputSnapshot? {
        let resolver = TestLifetime.retain(FocusSnapshotResolver(terminalCaretProvider: provider))
        return resolver.reducedToTerminalCaretLine(
            snapshot, isBlocked: isBlocked,
            frame: { self.accessibilityReads += 1; return frame },
            elementIdentity: { self.accessibilityReads += 1; return "tab-1" },
            text: TerminalTextReader(
                characterCount: { self.accessibilityReads += 1; return 0 },
                string: { _ in self.accessibilityReads += 1; return nil }
            )
        )
    }

    func test_everyOtherAppAndASettingTurnedOffAreLeftAloneWithoutARead() {
        provider.caret = TerminalCaret(text: "git sta", caretRect: .zero, cellWidth: 8)
        for bundleIdentifier in ["com.apple.TextEdit", "com.google.Chrome", "dev.bybee.herdrm", "com.apple.Terminal"] {
            XCTAssertNil(reduce(field(in: bundleIdentifier)), bundleIdentifier)
        }
        provider.isEnabled = false
        XCTAssertNil(reduce(field(in: "com.mitchellh.ghostty")), "turned off")
        XCTAssertEqual(accessibilityReads, 0)
        XCTAssertTrue(provider.textAreas.isEmpty)
    }

    func test_ghosttyIsCutDownToTheTypedText() throws {
        provider.caret = TerminalCaret(text: "git sta", caretRect: CGRect(x: 72, y: 20, width: 0, height: 18), cellWidth: 8)
        let snapshot = try XCTUnwrap(reduce(field(in: "com.mitchellh.ghostty")))
        XCTAssertEqual(snapshot.precedingText, "git sta")
        XCTAssertEqual(snapshot.trailingText, "")
        XCTAssertEqual(snapshot.caretRect.minX, 72)
        XCTAssertEqual(provider.textAreas.map(\.elementIdentity), ["tab-1"])
    }

    /// The text of a snapshot that is not used for suggestions can still reach a log or a menu.
    func test_ghosttyIsCutDownToNothingWhileTheCaretIsNotKnown() throws {
        let unknown = try XCTUnwrap(reduce(field(in: "com.mitchellh.ghostty")))
        XCTAssertEqual(unknown.precedingText + unknown.trailingText, "")

        provider.caret = TerminalCaret(text: "git sta", caretRect: .zero, cellWidth: 8)
        for snapshot in [reduce(field(in: "com.mitchellh.ghostty"), isBlocked: true), reduce(field(in: "com.mitchellh.ghostty"), frame: nil)] {
            let snapshot = try XCTUnwrap(snapshot)
            XCTAssertEqual(snapshot.precedingText + snapshot.trailingText, "")
        }
        XCTAssertEqual(provider.textAreas.count, 1, "a blocked field is not looked at")
    }
}
