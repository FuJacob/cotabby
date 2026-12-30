import XCTest
@testable import Cotabby

final class MenuPanelPlacementTests: XCTestCase {
    private let size = CGSize(width: 300, height: 360)
    private let main = CGRect(x: 0, y: 60, width: 1512, height: 889)

    func test_hangsFromTheIcon_withLeftEdgesAligned() {
        let frame = place(icon: CGRect(x: 900, y: 949, width: 34, height: 33), in: main)
        XCTAssertEqual(frame, CGRect(x: 900, y: 949 - 5 - 360, width: 300, height: 360))
    }

    func test_staysInsideTheRightEdge() {
        XCTAssertEqual(place(icon: CGRect(x: 1470, y: 949, width: 34, height: 33), in: main).maxX, 1512 - 8)
    }

    func test_aSecondScreenToTheLeft_keepsTheMenuOnThatScreen() {
        let left = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
        let frame = place(icon: CGRect(x: -40, y: 1255, width: 34, height: 24), in: left)
        XCTAssertEqual(frame.maxX, -8)
        XCTAssertEqual(frame.maxY, 1250)
        XCTAssertEqual(place(icon: CGRect(x: -1925, y: 1255, width: 34, height: 24), in: left).minX, -1912)
    }

    /// In full screen the visible frame includes the strip the menu bar slides into.
    func test_fullScreen_stillOpensBelowTheIcon() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(place(icon: CGRect(x: 900, y: 949, width: 34, height: 33), in: screen).maxY, 944)
    }

    func test_anIconParkedAboveALowerDisplay_isNotInTheUpperOnesMenuBar() {
        let lower = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let upper = CGRect(x: 0, y: 982, width: 1920, height: 1080)
        func isInMenuBar(y: CGFloat, of screen: CGRect) -> Bool {
            MenuPanelPlacement.isInMenuBar(CGRect(x: 900, y: y, width: 34, height: 24), of: screen, height: 24)
        }
        XCTAssertTrue(isInMenuBar(y: lower.maxY - 24, of: lower))
        XCTAssertTrue(isInMenuBar(y: upper.maxY - 24, of: upper))
        XCTAssertFalse(isInMenuBar(y: lower.maxY, of: upper), "Hidden above the lower display")
        XCTAssertFalse(isInMenuBar(y: lower.maxY, of: lower))
        XCTAssertTrue(isInMenuBar(y: lower.maxY - 4, of: lower), "Partly slid in")
        XCTAssertFalse(isInMenuBar(y: lower.maxY - 4, of: upper))
    }

    private func place(icon: CGRect, in visibleFrame: CGRect) -> CGRect {
        MenuPanelPlacement.frame(size: size, icon: icon, visibleFrame: visibleFrame)
    }
}
